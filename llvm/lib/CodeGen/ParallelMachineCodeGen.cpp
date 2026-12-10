//===- ParallelMachineCodeGen.cpp - Machine passes on several threads -----===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// llvm-pe: see ParallelMachineCodeGen.h. The serial pipeline runs, per
// function in bottom-up call graph order, the IR passes after the call graph
// order starts, instruction selection and every machine pass up to the IPRA
// collector and the passes before the machine outliner. Here the main pipeline
// only records that order (the record pass), and the run pass compiles the
// functions on worker threads, each with its own copy of those passes:
//
// - MachineFunctions are created up front in that order: their numbers are
//   the serial ones.
// - A function reads another function's code generation results (its IPRA
//   register mask, X86's vex-only attribute) through isCompiledBefore, which
//   hides the results of functions that the serial order compiles later and
//   waits for those that it compiles earlier.
// - A function starts once the functions it is predicted to read are compiled:
//   its callees and the functions that a library call can reach, as far as the
//   serial order compiles them first. A read that the prediction missed
//   compiles the function it reads on the reading thread when no thread has
//   started it, else waits for it. Waits only go to earlier functions, so the
//   lowest waiting function always progresses: no deadlock.
// - The LLVMContext, the MCContext and the MachineModuleInfo serialize their
//   shared tables while the workers run (setConcurrent).
// - The target machine's subtargets are created up front; workers only read
//   its cache.
//
//===----------------------------------------------------------------------===//

#include "llvm/CodeGen/ParallelMachineCodeGen.h"
#include "llvm/ADT/DenseMap.h"
#include "llvm/ADT/STLExtras.h"
#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/ADT/SmallVector.h"
#include "llvm/Analysis/TargetLibraryInfo.h"
#include "llvm/CodeGen/MachineModuleInfo.h"
#include "llvm/CodeGen/RegisterUsageInfo.h"
#include "llvm/CodeGen/TargetRegisterInfo.h"
#include "llvm/CodeGen/TargetSubtargetInfo.h"
#include "llvm/IR/Function.h"
#include "llvm/IR/GlobalAlias.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/LLVMContext.h"
#include "llvm/IR/LegacyPassManager.h"
#include "llvm/IR/Module.h"
#include "llvm/IR/RuntimeLibcalls.h"
#include "llvm/MC/MCContext.h"
#include "llvm/Pass.h"
#include "llvm/Support/CommandLine.h"
#include "llvm/Support/FileSystem.h"
#include "llvm/Support/Format.h"
#include "llvm/Support/raw_ostream.h"
#include "llvm/Support/thread.h"
#include "llvm/Target/TargetMachine.h"
#include <algorithm>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <functional>
#include <mutex>

using namespace llvm;

static cl::opt<unsigned> MachineCodeGenThreads(
    "machine-codegen-threads", cl::Hidden,
    cl::desc("llvm-pe: run the machine passes up to the machine outliner on "
             "this many threads, with the serial output (0: the target "
             "options' count)"));

static cl::opt<std::string> MachineCodeGenProfile(
    "machine-codegen-profile", cl::Hidden,
    cl::desc("llvm-pe: write each function's time in the machine passes up to "
             "the outliner, in serial order, and the earlier functions whose "
             "results it read, to this file (runs one thread)"));

static cl::opt<bool> MachineCodeGenStats(
    "machine-codegen-stats", cl::Hidden,
    cl::desc("llvm-pe: print the parallel machine code generation's times"));

unsigned pcg::requestedThreads(const TargetOptions &Options) {
  if (MachineCodeGenThreads.getNumOccurrences())
    return MachineCodeGenThreads;
  return Options.MachineCodeGenThreads;
}

bool pcg::profileRequested() { return !MachineCodeGenProfile.empty(); }

namespace {

using Clock = std::chrono::steady_clock;

static double seconds(Clock::duration D) {
  return std::chrono::duration<double>(D).count();
}

enum FunctionState : uint8_t { Pending, Running, Compiled };

/// The state of one run of the parallel part.
struct Phase {
  unsigned N = 0;
  DenseMap<const Function *, unsigned> Index;
  std::unique_ptr<std::atomic<uint8_t>[]> State;
  /// The functions predicted to read each function, and how many of its
  /// predicted reads each function still waits for.
  std::vector<SmallVector<unsigned, 2>> Users;
  std::unique_ptr<std::atomic<unsigned>[]> Missing;
  /// Functions whose predicted reads are compiled, lowest index first.
  std::mutex ReadyMutex;
  std::condition_variable ReadyCV;
  std::vector<unsigned> Ready;
  std::atomic<unsigned> Completed{0};
  /// Threads waiting in isCompiledBefore.
  std::mutex WaitMutex;
  std::condition_variable WaitCV;
  std::atomic<unsigned> Waiters{0};
  std::atomic<uint64_t> Waits{0};
  std::atomic<uint64_t> WaitNs{0};
  std::atomic<uint64_t> Nested{0};
  /// Compiles a function on this thread.
  std::function<void(unsigned)> Compile;
  /// Attributes that each function's compilation added, by index; written by
  /// that function's thread before it is Compiled.
  std::vector<SmallVector<std::string, 1>> Attrs;
  /// Functions created on first use that each function used, in order;
  /// written by that function's thread.
  std::vector<SmallVector<Function *, 2>> Helpers;
  /// With the profile: the earlier functions each function read, and when it
  /// first read one (seconds after its start; -1: never).
  std::vector<SmallVector<unsigned, 4>> Reads;
  std::vector<double> FirstRead;
  bool Profile = false;

  void pushReady(unsigned I) {
    {
      std::lock_guard<std::mutex> Lock(ReadyMutex);
      Ready.push_back(I);
      std::push_heap(Ready.begin(), Ready.end(), std::greater<unsigned>());
    }
    ReadyCV.notify_one();
  }

  /// Marks \p I compiled and releases the functions that wait for it.
  void finish(unsigned I) {
    // Sequentially consistent: a waiter increments Waiters and then reads the
    // state; this store and the read of Waiters must not pass each other.
    State[I].store(Compiled, std::memory_order_seq_cst);
    for (unsigned U : Users[I])
      if (Missing[U].fetch_sub(1) == 1)
        pushReady(U);
    if (Completed.fetch_add(1) + 1 == N) {
      { std::lock_guard<std::mutex> Lock(ReadyMutex); }
      ReadyCV.notify_all();
    }
    if (Waiters.load()) {
      { std::lock_guard<std::mutex> Lock(WaitMutex); }
      WaitCV.notify_all();
    }
  }

  /// The next function to compile, or ~0u when all are compiled.
  unsigned next() {
    std::unique_lock<std::mutex> Lock(ReadyMutex);
    ReadyCV.wait(Lock, [&] { return !Ready.empty() || Completed.load() == N; });
    if (Ready.empty())
      return ~0u;
    std::pop_heap(Ready.begin(), Ready.end(), std::greater<unsigned>());
    unsigned I = Ready.back();
    Ready.pop_back();
    return I;
  }
};

Phase *Active = nullptr;
bool Concurrent = false;
/// The function this thread compiles, when it started, the worker the thread
/// is, and how deep it compiles functions that another function read.
thread_local unsigned CurIdx = ~0u;
thread_local Clock::time_point CurStart;
thread_local unsigned CurWorker = 0;
thread_local unsigned CurDepth = 0;

class RecordOrderPass : public FunctionPass {
  std::shared_ptr<pcg::Pipeline> P;

public:
  static char ID;
  explicit RecordOrderPass(std::shared_ptr<pcg::Pipeline> P)
      : FunctionPass(ID), P(std::move(P)) {}

  StringRef getPassName() const override {
    return "Record the machine code generation order";
  }

  void getAnalysisUsage(AnalysisUsage &AU) const override {
    AU.setPreservesAll();
  }

  bool runOnFunction(Function &F) override {
    P->Order.push_back(&F);
    return false;
  }
};

class RunPass : public ModulePass {
  std::shared_ptr<pcg::Pipeline> P;

public:
  static char ID;
  explicit RunPass(std::shared_ptr<pcg::Pipeline> P)
      : ModulePass(ID), P(std::move(P)) {}

  StringRef getPassName() const override {
    return "Parallel machine code generation";
  }

  void getAnalysisUsage(AnalysisUsage &AU) const override {
    AU.addRequired<MachineModuleInfoWrapperPass>();
    AU.addPreserved<MachineModuleInfoWrapperPass>();
    AU.addRequired<PhysicalRegisterUsageInfoWrapperLegacy>();
    AU.addPreserved<PhysicalRegisterUsageInfoWrapperLegacy>();
  }

  bool runOnModule(Module &M) override;
};

} // end anonymous namespace

char RecordOrderPass::ID = 0;
char RunPass::ID = 0;

FunctionPass *pcg::createRecordOrderPass(std::shared_ptr<Pipeline> P) {
  return new RecordOrderPass(std::move(P));
}

ModulePass *pcg::createRunPass(std::shared_ptr<Pipeline> P) {
  return new RunPass(std::move(P));
}

bool pcg::isConcurrent() { return Concurrent; }

bool pcg::isCompiledBefore(const Function &Callee) {
  Phase *Ph = Active;
  unsigned Cur = CurIdx;
  if (!Ph || Cur == ~0u)
    return true;
  auto It = Ph->Index.find(&Callee);
  // Not compiled in this phase (a declaration): nothing to wait for.
  if (It == Ph->Index.end())
    return true;
  unsigned I = It->second;
  if (I >= Cur)
    return false;
  if (Ph->State[I].load(std::memory_order_acquire) != Compiled) {
    uint8_t Expected = Pending;
    if (Ph->State[I].compare_exchange_strong(Expected, Running)) {
      // Not predicted and not started: compile it here.
      ++Ph->Nested;
      Ph->Compile(I);
    } else {
      Clock::time_point T0 = Clock::now();
      ++Ph->Waiters;
      {
        std::unique_lock<std::mutex> Lock(Ph->WaitMutex);
        Ph->WaitCV.wait(Lock, [&] {
          return Ph->State[I].load(std::memory_order_acquire) == Compiled;
        });
      }
      --Ph->Waiters;
      ++Ph->Waits;
      Ph->WaitNs += std::chrono::duration_cast<std::chrono::nanoseconds>(
                        Clock::now() - T0)
                        .count();
    }
  }
  if (Ph->Profile) {
    if (Ph->FirstRead[Cur] < 0)
      Ph->FirstRead[Cur] = seconds(Clock::now() - CurStart);
    if (!llvm::is_contained(Ph->Reads[Cur], I))
      Ph->Reads[Cur].push_back(I);
  }
  return true;
}

void pcg::addCodeGenFnAttr(Function &F, StringRef Kind) {
  Phase *Ph = Active;
  if (Ph && CurIdx != ~0u) {
    auto It = Ph->Index.find(&F);
    if (It != Ph->Index.end()) {
      assert(It->second == CurIdx && "attribute of another function");
      Ph->Attrs[It->second].push_back(Kind.str());
      return;
    }
  }
  F.addFnAttr(Kind);
}

bool pcg::hasCodeGenFnAttr(const Function &F, StringRef Kind) {
  Phase *Ph = Active;
  if (Ph && CurIdx != ~0u) {
    if (!isCompiledBefore(F))
      return false;
    auto It = Ph->Index.find(&F);
    if (It != Ph->Index.end() &&
        llvm::is_contained(Ph->Attrs[It->second], Kind))
      return true;
  }
  return F.hasFnAttribute(Kind);
}

void pcg::noteCreatedOnUse(Function &Helper) {
  Phase *Ph = Active;
  if (Ph && CurIdx != ~0u)
    Ph->Helpers[CurIdx].push_back(&Helper);
}

/// Why the module cannot run on several threads, or null. These features
/// change the IR or module-level code generation state inside the parallel
/// part.
static const char *serialReason(const Module &M) {
  for (const Function &F : M) {
    if (F.isDeclaration())
      continue;
    if (F.hasGC())
      return "garbage collected function";
    if (F.hasFnAttribute(Attribute::SafeStack) ||
        F.hasFnAttribute(Attribute::StackProtect) ||
        F.hasFnAttribute(Attribute::StackProtectStrong) ||
        F.hasFnAttribute(Attribute::StackProtectReq))
      return "stack protection";
    for (const BasicBlock &BB : F)
      if (isa<CallBrInst>(BB.getTerminator()))
        return "callbr";
  }
  return nullptr;
}

/// Whether instruction selection may call \p Name as a library or support
/// routine (a symbol callee, which IPRA resolves to the module's function).
static bool isLibraryCallName(StringRef Name) {
  return !RTLIB::RuntimeLibcallsInfo::lookupLibcallImplName(Name).empty() ||
         Name == "__chkstk" || Name == "___chkstk_ms" || Name == "__chkstk_ms" ||
         Name == "_alloca" || Name == "__alloca";
}

/// The functions the predicted reads of each function point to, as users:
/// its callees (through aliases too) and every library routine the module
/// defines, as far as the serial order compiles them first.
static unsigned predictReads(const Module &M, Phase &Ph,
                             ArrayRef<Function *> Order) {
  auto IndexOf = [&](const Value *V) -> unsigned {
    if (auto *GA = dyn_cast<GlobalAlias>(V))
      V = GA->getAliaseeObject();
    auto It = Ph.Index.find(dyn_cast_or_null<Function>(V));
    return It == Ph.Index.end() ? ~0u : It->second;
  };
  SmallVector<unsigned, 16> Library;
  for (const Function &F : M)
    if (!F.isDeclaration() && isLibraryCallName(F.getName()))
      if (unsigned I = IndexOf(&F); I != ~0u)
        Library.push_back(I);
  for (const GlobalAlias &GA : M.aliases())
    if (isLibraryCallName(GA.getName()))
      if (unsigned I = IndexOf(&GA); I != ~0u)
        Library.push_back(I);
  llvm::sort(Library);
  Library.erase(std::unique(Library.begin(), Library.end()), Library.end());

  unsigned Edges = 0;
  SmallVector<unsigned, 16> Reads;
  for (unsigned I = 0, E = Order.size(); I != E; ++I) {
    Reads.clear();
    for (const BasicBlock &BB : *Order[I])
      for (const Instruction &Inst : BB)
        if (const auto *CB = dyn_cast<CallBase>(&Inst))
          if (unsigned J = IndexOf(CB->getCalledOperand()->stripPointerCasts());
              J < I)
            Reads.push_back(J);
    for (unsigned J : Library)
      if (J < I)
        Reads.push_back(J);
    llvm::sort(Reads);
    Reads.erase(std::unique(Reads.begin(), Reads.end()), Reads.end());
    Ph.Missing[I].store(Reads.size(), std::memory_order_relaxed);
    for (unsigned J : Reads)
      Ph.Users[J].push_back(I);
    Edges += Reads.size();
  }
  return Edges;
}

bool RunPass::runOnModule(Module &M) {
  Clock::time_point Start = Clock::now();
  MachineModuleInfo &MMI = getAnalysis<MachineModuleInfoWrapperPass>().getMMI();
  PhysicalRegisterUsageInfo &PRUI =
      getAnalysis<PhysicalRegisterUsageInfoWrapperLegacy>().getPRUI();
  const TargetMachine &TM = MMI.getTarget();
  std::vector<Function *> &Order = P->Order;
  unsigned N = Order.size();

  Phase Ph;
  Ph.N = N;
  Ph.Profile = pcg::profileRequested();
  const char *Reason = serialReason(M);
  unsigned Threads = Ph.Profile || Reason ? 1 : std::max(1u, P->Threads);
  Threads = std::min(Threads, std::max(N, 1u));

  Ph.Index.reserve(N);
  for (unsigned I = 0; I != N; ++I)
    Ph.Index[Order[I]] = I;
  Ph.State.reset(new std::atomic<uint8_t>[N]);
  Ph.Missing.reset(new std::atomic<unsigned>[N]);
  for (unsigned I = 0; I != N; ++I)
    Ph.State[I].store(Pending, std::memory_order_relaxed);
  Ph.Users.resize(N);
  Ph.Attrs.resize(N);
  Ph.Helpers.resize(N);
  if (Ph.Profile) {
    Ph.Reads.resize(N);
    Ph.FirstRead.assign(N, -1.0);
  }
  unsigned Predicted = predictReads(M, Ph, Order);
  for (unsigned I = 0; I != N; ++I)
    if (!Ph.Missing[I].load(std::memory_order_relaxed))
      Ph.Ready.push_back(I);
  std::make_heap(Ph.Ready.begin(), Ph.Ready.end(), std::greater<unsigned>());

  // The serial pipeline creates each MachineFunction when its first machine
  // pass runs, in this order.
  for (Function *F : Order)
    if (!F->hasAvailableExternallyLinkage())
      MMI.getOrCreateMachineFunction(*F);
  // Fill the lazily computed caches of objects that every thread reads: the
  // target machine's subtargets, their registers' alias lists, the formal
  // arguments and library function kinds of every function (callees too).
  SmallPtrSet<const TargetSubtargetInfo *, 4> Subtargets;
  TargetLibraryInfoImpl TLII(TM.getTargetTriple());
  for (Function &F : M) {
    Subtargets.insert(TM.getSubtargetImpl(F));
    (void)F.arg_begin();
    (void)TLII.getLibFunc(F);
  }
  for (const TargetSubtargetInfo *ST : Subtargets)
    ST->getRegisterInfo()->precomputeAliasCaches();
  TM.getMCRegisterInfo().precomputeAliasCaches();

  // Each thread's pipelines: one per depth of compiling a function that
  // another one read.
  std::vector<SmallVector<std::unique_ptr<legacy::FunctionPassManager>, 1>>
      Workers(Threads);
  std::mutex FactoryMutex;
  auto PipelineAt = [&](unsigned W,
                        unsigned Depth) -> legacy::FunctionPassManager & {
    auto &Stack = Workers[W];
    if (Depth >= Stack.size()) {
      std::lock_guard<std::mutex> Lock(FactoryMutex);
      while (Stack.size() <= Depth) {
        Stack.push_back(P->Factory(M, MMI, PRUI));
        Stack.back()->doInitialization();
      }
    }
    return *Stack[Depth];
  };
  for (unsigned W = 0; W != Threads; ++W)
    PipelineAt(W, 0);
  Clock::time_point Ready = Clock::now();

  std::vector<double> Times(N);
  Ph.Compile = [&](unsigned I) {
    unsigned SavedIdx = CurIdx, SavedDepth = CurDepth;
    Clock::time_point SavedStart = CurStart;
    CurDepth = SavedIdx == ~0u ? 0 : SavedDepth + 1;
    legacy::FunctionPassManager &FPM = PipelineAt(CurWorker, CurDepth);
    CurIdx = I;
    CurStart = Clock::now();
    FPM.run(*Order[I]);
    Times[I] = seconds(Clock::now() - CurStart);
    CurIdx = SavedIdx;
    CurDepth = SavedDepth;
    CurStart = SavedStart;
    Ph.finish(I);
  };
  auto Work = [&](unsigned W) {
    CurWorker = W;
    for (unsigned I; (I = Ph.next()) != ~0u;) {
      uint8_t Expected = Pending;
      if (Ph.State[I].compare_exchange_strong(Expected, Running))
        Ph.Compile(I);
    }
  };

  Concurrent = Threads > 1;
  if (Concurrent) {
    M.getContext().setConcurrent(true);
    MMI.setConcurrent(true);
    MMI.getContext().setConcurrent(true);
  }
  Active = &Ph;
  if (Threads == 1) {
    Work(0);
  } else {
    std::vector<llvm::thread> Pool;
    for (unsigned W = 1; W != Threads; ++W)
      Pool.emplace_back(std::optional<unsigned>(16u << 20), Work, W);
    Work(0);
    for (llvm::thread &T : Pool)
      T.join();
  }
  Active = nullptr;
  if (Concurrent) {
    M.getContext().setConcurrent(false);
    MMI.setConcurrent(false);
    MMI.getContext().setConcurrent(false);
    Concurrent = false;
  }
  Clock::time_point Compiled = Clock::now();

  unsigned Pipelines = 0;
  for (auto &Stack : Workers)
    for (std::unique_ptr<legacy::FunctionPassManager> &FPM : Stack) {
      FPM->doFinalization();
      ++Pipelines;
    }
  Workers.clear();
  for (unsigned I = 0; I != N; ++I)
    for (const std::string &Kind : Ph.Attrs[I])
      Order[I]->addFnAttr(Kind);
  // The helpers were appended to the module as threads created them; the
  // serial pipeline appends each at its first use.
  SmallPtrSet<Function *, 32> Placed;
  for (unsigned I = 0; I != N; ++I)
    for (Function *H : Ph.Helpers[I])
      if (Placed.insert(H).second) {
        H->removeFromParent();
        M.getFunctionList().push_back(H);
      }
  Clock::time_point End = Clock::now();

  if (Ph.Profile) {
    std::error_code EC;
    raw_fd_ostream OS(MachineCodeGenProfile, EC, sys::fs::OF_Text);
    if (!EC) {
      OS << "# functions " << N << " compile_s " << seconds(Compiled - Ready)
         << " total_s " << seconds(End - Start) << "\n";
      for (unsigned I = 0; I != N; ++I) {
        OS << "F " << I << ' ' << format("%.1f", Times[I] * 1e6) << ' '
           << format("%.1f", Ph.FirstRead[I] * 1e6) << ' '
           << Order[I]->getName() << '\n';
        for (unsigned R : Ph.Reads[I])
          OS << "R " << I << ' ' << R << '\n';
      }
    }
  }
  if (MachineCodeGenStats) {
    double Busy = 0;
    for (double T : Times)
      Busy += T;
    errs() << "machine-codegen: " << N << " functions, " << Threads
           << " threads" << (Reason ? " (serial: " : "")
           << (Reason ? Reason : "") << (Reason ? ")" : "")
           << format(", %u predicted reads, prepare %.3f s, compile %.3f s "
                     "(busy %.3f s, %llu waits %.3f s, %llu compiled on "
                     "reading, %u pipelines), finish %.3f s; MC context calls "
                     "%llu, unlocked-reader IR writes %llu\n",
                     Predicted, seconds(Ready - Start),
                     seconds(Compiled - Ready), Busy,
                     (unsigned long long)Ph.Waits.load(),
                     Ph.WaitNs.load() * 1e-9,
                     (unsigned long long)Ph.Nested.load(), Pipelines,
                     seconds(End - Compiled),
                     (unsigned long long)MMI.getContext().getConcurrentUses(),
                     (unsigned long long)
                         M.getContext().getConcurrentUnguardedWrites());
  }
  return true;
}
