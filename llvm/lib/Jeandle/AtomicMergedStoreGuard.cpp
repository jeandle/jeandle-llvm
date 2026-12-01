//===- AtomicMergedStoreGuard.cpp - Guard atomic merged stores -------------===//
//
// Copyright (c) 2026, The Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "llvm/Jeandle/AtomicMergedStoreGuard.h"

#include "llvm/IR/InstIterator.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/PatternMatch.h"

using namespace llvm;
using namespace llvm::PatternMatch;

namespace {

bool isMergedAtomicStore(StoreInst &SI) {
  if (!SI.isAtomic() || SI.isVolatile())
    return false;

  auto *IntTy = dyn_cast<IntegerType>(SI.getValueOperand()->getType());
  if (!IntTy)
    return false;

  const unsigned HalfBits = IntTy->getBitWidth() / 2;
  Value *Low;
  Value *High;
  return match(
      SI.getValueOperand(),
      m_c_Or(m_OneUse(m_ZExt(m_Value(Low))),
             m_OneUse(m_Shl(m_OneUse(m_ZExt(m_Value(High))),
                            m_SpecificInt(HalfBits)))));
}

} // namespace

PreservedAnalyses AtomicMergedStoreGuardPass::run(Function &F,
                                                   FunctionAnalysisManager &) {
  bool Changed = false;
  for (Instruction &I : instructions(F)) {
    auto *SI = dyn_cast<StoreInst>(&I);
    if (!SI || !isMergedAtomicStore(*SI))
      continue;

    // Volatile is a conservative guard for an already-atomic store. The
    // generic merged-store splitter respects volatile, while the store's
    // atomic ordering and alignment remain unchanged.
    SI->setVolatile(true);
    Changed = true;
  }

  return Changed ? PreservedAnalyses::none() : PreservedAnalyses::all();
}
