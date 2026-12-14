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
#include "llvm/ADT/SmallVector.h"
#include "llvm/IR/Function.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/Module.h"
#include "llvm/Transforms/Utils/Local.h"

using namespace llvm;

PreservedAnalyses SafepointPollNormalization::run(Function &F,
                                                  FunctionAnalysisManager &AM) {
  const Function *PollFunction =
      F.getParent()->getFunction("jeandle.safepoint_poll");
  if (!PollFunction)
    return PreservedAnalyses::all();
  SmallVector<CallBase *, 8> Polls;
  for (Instruction &I : instructions(F)) {
    auto *CB = dyn_cast<CallBase>(&I);
    if (CB && !isa<CallBrInst>(CB) && CB->getCalledFunction() == PollFunction)
      Polls.push_back(CB);
  }

  bool Changed = false;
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
