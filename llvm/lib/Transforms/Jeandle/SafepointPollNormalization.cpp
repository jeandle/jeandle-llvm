//===- SafepointPollNormalization.cpp - Nonthrowing polls ---------------===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "llvm/Transforms/Jeandle/SafepointPollNormalization.h"
#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/Analysis/LoopInfo.h"
#include "llvm/IR/Function.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/Jeandle/StringIntrinsics.h"
#include "llvm/IR/Module.h"
#include "llvm/Transforms/Jeandle/SafepointUtils.h"
#include "llvm/Transforms/Utils/Local.h"
#include "llvm/Transforms/Utils/LoopUtils.h"

using namespace llvm;

PreservedAnalyses SafepointPollNormalization::run(Function &F,
                                                  FunctionAnalysisManager &AM) {
  const Function *PollFunction =
      F.getParent()->getFunction("jeandle.safepoint_poll");
  if (!PollFunction)
    return PreservedAnalyses::all();
  SmallVector<CallBase *, 8> Polls;
  SmallPtrSet<Loop *, 4> Batched;
  for (Instruction &I : instructions(F)) {
    auto *CB = dyn_cast<CallBase>(&I);
    if (!CB || isa<CallBrInst>(CB))
      continue;
    if (CB->getCalledFunction() == PollFunction) {
      Polls.push_back(CB);
      continue;
    }
    auto Op = jeandle::decodeStringIntrinsic(*CB);
    if (!Op || Op->isConversion())
      continue;
    auto &LI = AM.getResult<LoopAnalysis>(F);
    for (Loop *L = LI.getLoopFor(CB->getParent()); L; L = L->getParentLoop())
      if (!Batched.insert(L).second)
        break;
  }

  // Keep the source polling policy across unswitching and range-check
  // versioning. A clone may lose the JavaOp or the conditions that bounded
  // its trip count. The marker can only prevent a poll transformation.
  bool Changed = false;
  for (Loop *L : Batched) {
    if (L->getLoopLatch() &&
        !findOptionMDForLoop(L, jeandle::BatchedIntrinsicLoop)) {
      addStringMetadataToLoop(L, jeandle::BatchedIntrinsicLoop, 1);
      Changed = true;
    }
  }
  for (CallBase *Poll : Polls) {
    // Polls can collect and deoptimize, but async exceptions are deferred
    // to the interpreter. Inlining into an invoke must not add EH exits.
    if (auto *Invoke = dyn_cast<InvokeInst>(Poll)) {
      Poll = changeToCall(Invoke);
      Changed = true;
    }
    if (!Poll->hasFnAttr(Attribute::NoUnwind)) {
      Poll->setDoesNotThrow();
      Changed = true;
    }
  }
  return Changed ? PreservedAnalyses::none() : PreservedAnalyses::all();
}
