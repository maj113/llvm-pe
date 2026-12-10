//===- ConcurrentContext.h - LLVMContext lock for parallel codegen --------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
///
/// \file
/// llvm-pe: while machine code generation runs on several threads
/// (llvm/CodeGen/ParallelMachineCodeGen.h), the context's uniquing tables
/// (constants, types, metadata, attributes), value handles, value names and
/// instruction metadata are changed under one recursive lock. Outside that
/// phase the guard only tests a flag.
///
//===----------------------------------------------------------------------===//

#ifndef LLVM_LIB_IR_CONCURRENTCONTEXT_H
#define LLVM_LIB_IR_CONCURRENTCONTEXT_H

#include <atomic>
#include <cstdint>
#include <mutex>

namespace llvm {

class LLVMContext;

struct ConcurrentContextState {
  std::recursive_mutex Lock;
  bool Concurrent = false;
  /// Counts concurrent phases: per-thread caches of a phase start empty.
  unsigned Epoch = 0;
  /// Changes of names and instruction metadata while concurrent: their
  /// readers do not take the lock, so these must not happen.
  std::atomic<uint64_t> UnguardedReaderWrites{0};
};

ConcurrentContextState &getConcurrentContextState(LLVMContext &C);

/// The number of contexts that are concurrent now: objects without a context,
/// such as a module's DataLayout, lock their caches while it is not zero.
extern std::atomic<unsigned> ConcurrentContextCount;

class ConcurrentContextGuard {
  std::recursive_mutex *Lock = nullptr;

public:
  explicit ConcurrentContextGuard(ConcurrentContextState &S) {
    if (S.Concurrent) {
      Lock = &S.Lock;
      Lock->lock();
    }
  }
  ConcurrentContextGuard(const ConcurrentContextGuard &) = delete;
  ConcurrentContextGuard &operator=(const ConcurrentContextGuard &) = delete;
  ~ConcurrentContextGuard() {
    if (Lock)
      Lock->unlock();
  }
};

/// A guard around a change whose readers do not lock: counts it.
class ConcurrentWriterGuard : public ConcurrentContextGuard {
public:
  explicit ConcurrentWriterGuard(ConcurrentContextState &S)
      : ConcurrentContextGuard(S) {
    if (S.Concurrent)
      ++S.UnguardedReaderWrites;
  }
};

} // end namespace llvm

#endif // LLVM_LIB_IR_CONCURRENTCONTEXT_H
