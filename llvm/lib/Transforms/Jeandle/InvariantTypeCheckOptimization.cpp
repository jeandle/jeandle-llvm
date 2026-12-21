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
#include "llvm/IR/Dominators.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/Jeandle/Metadata.h"
#include "llvm/IR/Jeandle/OopCast.h"
#include "llvm/IR/Module.h"
#include "llvm/Transforms/InstCombine/InstCombine.h"
#include "llvm/Transforms/Jeandle/CheckFacts.h"
#include "llvm/Transforms/Jeandle/CheckOptimization.h"
#include "llvm/Transforms/Scalar/LoopPassManager.h"
#include "llvm/Transforms/Scalar/SimplifyCFG.h"
#include "llvm/Transforms/Utils/BasicBlockUtils.h"
#include "llvm/Transforms/Utils/LCSSA.h"
#include "llvm/Transforms/Utils/LoopSimplify.h"

using namespace llvm;

static CallInst *typePredicate(Instruction &I) {
  auto *CI = dyn_cast<CallInst>(&I);
  if (!CI || CI->hasOperandBundles() || !jeandle::canCloneCheckCall(*CI) ||
      CI->doesNotReturn() || CI->isMustTailCall() || !CI->doesNotThrow() ||
      !CI->hasFnAttr("gc-leaf-function"))
    return nullptr;
  Function *Callee = CI->getCalledFunction();
  if (!Callee || Callee->isVarArg() ||
      CI->getCallingConv() != Callee->getCallingConv())
    return nullptr;
  if (Callee->getName() == "jeandle.load_klass") {
    if (CI->arg_size() != 1 || !CI->getType()->isPointerTy() ||
        CI->getType()->getPointerAddressSpace() != 0 || !CI->hasOneUse() ||
        !isa<ICmpInst>(*CI->user_begin()) ||
        !cast<ICmpInst>(*CI->user_begin())->isEquality())
      return nullptr;
  } else if (Callee->getName() != "jeandle.array_store_check" ||
             CI->arg_size() != 2 || !CI->getType()->isIntegerTy(1))
    return nullptr;
  for (Value *Argument : CI->args())
    if (!Argument->getType()->isPointerTy() ||
        Argument->getType()->getPointerAddressSpace() != 1)
      return nullptr;
  return CI;
}

// Trace a direct aaload, including the decode of a compressed reference.
// Require the actual arraylength receiver as the base: a derived heap
// pointer can also have address space 1, but has no class header.
static Value *arrayLoadSource(Value *Stored, Instruction *Point,
                              DominatorTree &DT) {
  if (auto *Decode = dyn_cast<AddrSpaceCastInst>(Stored)) {
    if (!jeandle::isNarrowOopType(Decode->getSrcTy()) ||
        !jeandle::moduleUsesCompressedOops(*Point->getModule()))
      return nullptr;
    Stored = Decode->getOperand(0);
  }
  auto *Load = dyn_cast<LoadInst>(Stored);
  if (!Load || !Load->isUnordered() ||
      !Load->hasMetadata(LLVMContext::MD_noundef) ||
      !Load->hasMetadata("jeandle.array.access"))
    return nullptr;
  auto *Slot = dyn_cast<GetElementPtrInst>(Load->getPointerOperand());
  if (!Slot || Slot->getNumIndices() != 1 ||
      Slot->getSourceElementType() != Load->getType())
    return nullptr;
  auto *Base = dyn_cast<GetElementPtrInst>(Slot->getPointerOperand());
  if (!Base || !Base->getSourceElementType()->isIntegerTy(8) ||
      !Base->hasAllConstantIndices())
    return nullptr;
  Value *Array = Base->getPointerOperand();
  if (!jeandle::isWideOopType(Array->getType()) || Array->hasNUsesOrMore(64))
    return nullptr;
  for (User *U : Array->users())
    if (auto *Length = dyn_cast<CallInst>(U))
      if (Length->getCalledFunction() &&
          Length->getCalledFunction()->getName() == "jeandle.arraylength" &&
          Length->arg_size() == 1 && Length->getArgOperand(0) == Array &&
          DT.dominates(Length, Point))
        return Array;
  return nullptr;
}

// A preheader guard must not run when the loop can leave before reaching the
// first per-element check.  LoopSafetyInfo proves that the check executes on
// every entered iteration, which does not by itself cover a zero-trip edge
// from the header.  Requiring the check's block to dominate every exiting
// block keeps that edge in the loop version where the check was observed.
static bool checkDominatesLoopExits(const Loop &L, const Instruction &Check,
                                    DominatorTree &DT) {
  SmallVector<BasicBlock *, 4> Exiting;
  L.getExitingBlocks(Exiting);
  for (BasicBlock *BB : Exiting)
    if (!DT.dominates(Check.getParent(), BB))
      return false;
  return true;
}

// Like HotSpot's arraycopy, test S[] <: D[] once. On failure some or all
// elements may still fit, so keep the original check at each aastore.
static bool guardArrayStore(CallInst *Check, Value *Source,
                            Instruction *Point) {
  Module *M = Check->getModule();
  Function *Load = M->getFunction("jeandle.load_klass");
  Function *Test = M->getFunction("jeandle.check_instanceof");
  if (!Load || Load->isVarArg() || Load->arg_size() != 1 ||
      Load->getArg(0)->getType() != Source->getType() ||
      !jeandle::getJavaTypeCheckKind(Test) ||
      Load->getReturnType() != Test->getArg(0)->getType())
    return false;
  for (Function *Op : {Load, Test})
    if (Op->getCallingConv() != Check->getCallingConv() ||
        !Op->doesNotThrow() || !Op->hasFnAttribute("gc-leaf-function") ||
        Op->isConvergent() || Op->cannotDuplicate() || Op->doesNotReturn())
      return false;

  IRBuilder<> B(Point);
  auto *Klass = B.CreateCall(Load, {Check->getArgOperand(1)});
  Klass->setCallingConv(Load->getCallingConv());
  auto *Compatible = B.CreateCall(Test, {Klass, Source}, "arrays.compatible");
  Compatible->setCallingConv(Test->getCallingConv());
  BasicBlock *Head = Check->getParent();
  Instruction *Slow = SplitBlockAndInsertIfElse(Compatible, Check, false);
  B.SetInsertPoint(Check);
  auto *OK = B.CreatePHI(B.getInt1Ty(), 2);
  Check->replaceAllUsesWith(OK);
  Check->moveBefore(Slow->getIterator());
  OK->addIncoming(B.getTrue(), Head);
  OK->addIncoming(Check, Slow->getParent());
  // CheckOptimization revisits the slow loop after strip mining.
  Check->setMetadata("jeandle.array.store.versioned",
                     MDNode::get(B.getContext(), {}));
  return true;
}

PreservedAnalyses
InvariantTypeCheckOptimization::run(Function &F, FunctionAnalysisManager &FAM) {
  if (F.isDeclaration() || F.getInstructionCount() > 10000 ||
      !F.getParent()->getNamedMetadata(
          jeandle::Metadata::JavaMethodCompilation))
    return PreservedAnalyses::all();

  auto &LI = FAM.getResult<LoopAnalysis>(F);
  auto &DT = FAM.getResult<DominatorTreeAnalysis>(F);
  AssumptionCache *AC = nullptr;
  struct Candidate {
    CallInst *Check;
    Instruction *Point;
    Value *Source;
  };
  SmallVector<Candidate, 8> Moves;
  unsigned Loops = 0, Candidates = 0;
  for (Loop *L : LI.getLoopsInPreorder()) {
    if (++Loops > 128)
      break;
    BasicBlock *Preheader = L->getLoopPreheader();
    if (!Preheader)
      continue;
    Instruction *Point = Preheader->getTerminator();
    ICFLoopSafetyInfo Safety;
    bool HaveSafety = false;
    std::optional<bool> CanClone;
    for (BasicBlock *BB : L->blocks()) {
      // Each call is considered only for its innermost loop.
      if (LI.getLoopFor(BB) != L)
        continue;
      for (Instruction &I : *BB) {
        CallInst *CI = typePredicate(I);
        if (!CI)
          continue;
        if (++Candidates > 256)
          break;
        // Exact array casts become load_klass plus a comparison in
        // ConstantFieldFolding. The object need not yet be a known array.
        Value *Object = CI->getArgOperand(CI->arg_size() - 1);
        Value *Stored = CI->arg_size() == 2 ? CI->getArgOperand(0) : nullptr;
        if (!L->isLoopInvariant(Object))
          continue;
        Value *Source = nullptr;
        if (Stored && !L->isLoopInvariant(Stored)) {
          if (CI->hasMetadata("jeandle.array.store.versioned"))
            continue;
          Source = arrayLoadSource(Stored, Point, DT);
          if (!Source || !L->isLoopInvariant(Source))
            continue;
        }
        if (!AC)
          AC = &FAM.getResult<AssumptionAnalysis>(F);
        if ((Source &&
             !jeandle::knownDefinedNonNull(Source, Point, DT, *AC, LI)) ||
            (Stored && !Source &&
             !jeandle::isCheckValueDefined(Stored, AC, Point, &DT)) ||
            !jeandle::knownDefinedNonNull(Object, Point, DT, *AC, LI))
          continue;
        // Loop safety scans the entire nest. Only compute it for a loop
        // with an otherwise movable predicate.
        if (!HaveSafety) {
          Safety.computeLoopSafetyInfo(L);
          HaveSafety = true;
        }
        if (!Safety.isGuaranteedToExecute(*CI, &DT, L))
          continue;
        // Only the per-element case needs a fast and a slow version.
        // An invariant predicate can move even if its loop cannot be copied.
        if (Source) {
          if (!checkDominatesLoopExits(*L, *CI, DT))
            continue;
          if (!CanClone)
            CanClone = jeandle::canCloneCheckLoop(*L);
          if (!*CanClone)
            continue;
        }
        Moves.push_back({CI, Point, Source});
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
  bool Changed = false, ChangedCFG = false;
  for (auto [CI, Point, Source] : Moves) {
    if (Source) {
      ChangedCFG |= guardArrayStore(CI, Source, Point);
      continue;
    }
    Changed = true;
    CI->moveBefore(Point->getIterator());
    if (CI->arg_size() == 1) {
      auto *Cmp = cast<ICmpInst>(*CI->user_begin());
      if (isa<Constant>(Cmp->getOperand(1)))
        Cmp->moveBefore(Point->getIterator());
    }
  }
  if (!Changed && !ChangedCFG)
    return PreservedAnalyses::all();
  PreservedAnalyses PA;
  if (!ChangedCFG)
    PA.preserveSet<CFGAnalyses>();
  FAM.invalidate(F, PA);

  // Only methods with an exposed invariant predicate pay for another loop
  // transform. LLVM owns versioning, exit state, and profitability decisions.
  FunctionPassManager PM;
  PM.addPass(LCSSAPass());
  PM.addPass(createFunctionToLoopPassAdaptor(UnswitchCheckLoop()));
  PM.addPass(InstCombinePass());
  PM.addPass(SimplifyCFGPass());
  // Restore dedicated preheaders on the success edge for length motion.
  PM.addPass(LoopSimplifyPass());
  PM.addPass(LCSSAPass());
  PM.run(F, FAM);
  return PreservedAnalyses::none();
}
