//===- InvariantTypeCheckOptimization.cpp - Java type predicates ------===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "llvm/Transforms/Jeandle/InvariantTypeCheckOptimization.h"
#include "llvm/ADT/SmallVector.h"
#include "llvm/Analysis/AssumptionCache.h"
#include "llvm/Analysis/LoopInfo.h"
#include "llvm/Analysis/MustExecute.h"
#include "llvm/Analysis/ValueTracking.h"
#include "llvm/IR/Dominators.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/Jeandle/Metadata.h"
#include "llvm/IR/Module.h"
#include "llvm/Transforms/InstCombine/InstCombine.h"
#include "llvm/Transforms/Jeandle/CheckFacts.h"
#include "llvm/Transforms/Scalar/LoopPassManager.h"
#include "llvm/Transforms/Scalar/SimpleLoopUnswitch.h"
#include "llvm/Transforms/Scalar/SimplifyCFG.h"
#include "llvm/Transforms/Utils/LCSSA.h"

using namespace llvm;

static CallInst *arrayStorePredicate(Instruction &I) {
  auto *CI = dyn_cast<CallInst>(&I);
  if (!CI || CI->arg_size() != 2 || !CI->getType()->isIntegerTy(1) ||
      CI->hasOperandBundles() || CI->isConvergent() || CI->cannotDuplicate() ||
      CI->isMustTailCall() || !CI->doesNotThrow() ||
      !CI->hasFnAttr("gc-leaf-function"))
    return nullptr;
  Function *Callee = CI->getCalledFunction();
  if (!Callee || Callee->getName() != "jeandle.array_store_check")
    return nullptr;
  for (Value *Argument : CI->args())
    if (!Argument->getType()->isPointerTy() ||
        Argument->getType()->getPointerAddressSpace() != 1)
      return nullptr;
  return CI;
}

PreservedAnalyses
InvariantTypeCheckOptimization::run(Function &F, FunctionAnalysisManager &FAM) {
  if (F.isDeclaration() || F.getInstructionCount() > 10000 ||
      !F.getParent()->getNamedMetadata(
          jeandle::Metadata::JavaMethodCompilation))
    return PreservedAnalyses::all();

  auto &LI = FAM.getResult<LoopAnalysis>(F);
  auto &DT = FAM.getResult<DominatorTreeAnalysis>(F);
  auto &AC = FAM.getResult<AssumptionAnalysis>(F);
  SmallVector<std::pair<CallInst *, Instruction *>, 8> Moves;
  unsigned Loops = 0, Candidates = 0;
  for (Loop *L : LI.getLoopsInPreorder()) {
    if (++Loops > 128)
      break;
    BasicBlock *Preheader = L->getLoopPreheader();
    if (!Preheader)
      continue;
    Instruction *Point = Preheader->getTerminator();
    ICFLoopSafetyInfo Safety;
    Safety.computeLoopSafetyInfo(L);
    for (BasicBlock *BB : L->blocks()) {
      // Each call is considered only for its innermost loop.
      if (LI.getLoopFor(BB) != L)
        continue;
      for (Instruction &I : *BB) {
        CallInst *CI = arrayStorePredicate(I);
        if (!CI)
          continue;
        if (++Candidates > 256)
          break;
        Value *Stored = CI->getArgOperand(0), *Array = CI->getArgOperand(1);
        if (!L->isLoopInvariant(Stored) || !L->isLoopInvariant(Array) ||
            !isGuaranteedNotToBeUndefOrPoison(Stored, &AC, Point, &DT) ||
            !jeandle::knownDefinedNonNull(Array, Point, DT, AC, LI) ||
            !Safety.isGuaranteedToExecute(*CI, &DT, L))
          continue;
        Moves.emplace_back(CI, Point);
      }
      if (Candidates > 256)
        break;
    }
    if (Candidates > 256)
      break;
  }
  if (Moves.empty())
    return PreservedAnalyses::all();

  // Class identity and subtype membership are fixed for these live objects.
  // The predicate may update the secondary-super cache, so retain the call's
  // real memory effects. Its cache update is not Java-visible state. Moving a
  // guaranteed execution with defined operands and a nonnull array cannot
  // introduce a Java fault, a safepoint, or work on a zero-trip entry. Keep
  // exception/deopt decisions at their original points for bounds precedence.
  for (auto [CI, Point] : Moves)
    CI->moveBefore(Point->getIterator());
  PreservedAnalyses CFG;
  CFG.preserveSet<CFGAnalyses>();
  FAM.invalidate(F, CFG);

  // Only methods with an exposed invariant predicate pay for another loop
  // transform. LLVM owns versioning, exit state, and profitability decisions.
  FunctionPassManager PM;
  PM.addPass(LCSSAPass());
  PM.addPass(createFunctionToLoopPassAdaptor(SimpleLoopUnswitchPass(true)));
  PM.addPass(InstCombinePass());
  PM.addPass(SimplifyCFGPass());
  PM.run(F, FAM);
  return PreservedAnalyses::none();
}
