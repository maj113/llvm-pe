//===- ParallelMachineCodeGen.h - Machine passes on several threads -*- C++ -*-===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
/// \file
/// llvm-pe: runs the machine passes of one module, from the IR passes that the
/// call graph order covers through the last pass before the machine outliner,
/// on several threads at function granularity. The output is the serial
/// pipeline's: functions start in the order in which the serial pipeline
/// compiles them, every MachineFunction gets its serial number, and a function
/// sees the code generation results of another function (its IPRA register
/// mask, attributes that code generation adds) exactly when the serial
/// pipeline compiles that function first, after waiting for it. Everything
/// from the outliner on (and so all emission) stays serial.
//===----------------------------------------------------------------------===//

#ifndef LLVM_CODEGEN_PARALLELMACHINECODEGEN_H
#define LLVM_CODEGEN_PARALLELMACHINECODEGEN_H

#include "llvm/ADT/StringRef.h"
#include "llvm/Support/Compiler.h"
#include <functional>
#include <memory>
#include <vector>

namespace llvm {

class Function;
class FunctionPass;
class MachineModuleInfo;
class Module;
class ModulePass;
class PhysicalRegisterUsageInfo;
class TargetOptions;

namespace legacy {
class FunctionPassManager;
} // end namespace legacy

namespace pcg {

/// Builds one thread's copy of the parallel part of the pipeline: its own pass
/// instances, sharing the module's MachineModuleInfo and IPRA register masks.
using WorkerFactory = std::function<std::unique_ptr<legacy::FunctionPassManager>(
    Module &, MachineModuleInfo &, PhysicalRegisterUsageInfo &)>;

/// The parallel part of one code generation pipeline.
struct Pipeline {
  unsigned Threads = 1;
  WorkerFactory Factory;
  /// The functions in the order in which the serial pipeline compiles them
  /// (bottom-up call graph order with IPRA), filled by the record pass.
  std::vector<Function *> Order;
};

/// The thread count asked for: -machine-codegen-threads, else
/// TargetOptions::MachineCodeGenThreads. Below 2: the serial pipeline.
LLVM_ABI unsigned requestedThreads(const TargetOptions &Options);

/// Whether -machine-codegen-profile asks for the per-function profile, which
/// runs the parallel pipeline on one thread.
LLVM_ABI bool profileRequested();

/// The pass that takes the place of the parallel part in the serial pipeline's
/// call graph order and records that order.
LLVM_ABI FunctionPass *createRecordOrderPass(std::shared_ptr<Pipeline> P);

/// The module pass that runs the parallel part on all recorded functions.
LLVM_ABI ModulePass *createRunPass(std::shared_ptr<Pipeline> P);

/// Whether machine passes run on several threads now.
LLVM_ABI bool isConcurrent();

/// Whether the code generation results of \p Callee are visible to the
/// function that this thread compiles: true when the serial pipeline compiles
/// \p Callee first (after waiting until it is compiled), false when it
/// compiles \p Callee later or \p Callee is the function itself. Outside the
/// parallel part: true.
LLVM_ABI bool isCompiledBefore(const Function &Callee);

/// Adds the string attribute \p Kind to \p F, the function being compiled.
/// In the parallel part the attribute is kept aside and added when all
/// functions are compiled; hasCodeGenFnAttr sees it at once.
LLVM_ABI void addCodeGenFnAttr(Function &F, StringRef Kind);

/// Whether \p F has the attribute \p Kind that code generation adds, as the
/// function that this thread compiles would see it in the serial pipeline.
LLVM_ABI bool hasCodeGenFnAttr(const Function &F, StringRef Kind);

/// Notes that the function this thread compiles uses \p Helper, a function
/// that code generation creates on its first use (AArch64's homogeneous
/// prolog/epilog helpers). After the parallel part the helpers move to the end
/// of the module in the order in which the serial pipeline creates them, the
/// order of their first uses.
LLVM_ABI void noteCreatedOnUse(Function &Helper);

} // end namespace pcg
} // end namespace llvm

#endif // LLVM_CODEGEN_PARALLELMACHINECODEGEN_H
