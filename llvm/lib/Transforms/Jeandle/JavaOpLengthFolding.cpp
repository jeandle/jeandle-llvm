//===- JavaOpLengthFolding.cpp - Fold arraylength of new_array ------------===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// Folds jeandle.arraylength(X) to the new_array length argument when X
// provably refers to new_array allocations sharing a length, or merges
// fresh arrays whose individual length operands can be merged in SSA.
//
// Why this is semantics-preserving: on the normal-return path the array
// header's length field holds exactly the `%length` argument passed to
// jeandle.new_array (the TLAB fast path stores it directly, the slow path
// allocates with the same argument). A negative length takes the slow path
// and throws NegativeArraySizeException, so the invoke never reaches its
// normal destination and the arraylength call is unreachable. If the length
// argument were poison, the new_array call itself is already UB.
//
// Why this pass exists: the frontend emits jeandle.arraylength both for the
// arraylength bytecode and for every array bounds check. It is the ONLY
// reader of the array length field before JavaOperationLower(1). PEA folds
// arraylength of virtual objects internally (foldArrayLength), but that is
// too late for loop unrolling: the unroller needs a constant trip count
// BEFORE PEA runs. Folding here lets LoopRotate/IndVarSimplify/LoopUnroll
// turn `for (i < array.length) array[i] = 0` into straight-line
// constant-offset stores that PEA can virtualize, and constant-folds the
// per-element bounds checks in the unrolled body.
//
// The property projection handles shared and loop-carried merges. A
// whole-object wrapper is transparent for a common length only.
//
//===----------------------------------------------------------------------===//

#include "llvm/Transforms/Jeandle/JavaOpLengthFolding.h"

#include "llvm/ADT/DenseMap.h"
#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/ADT/SmallVector.h"
#include "llvm/Analysis/AssumptionCache.h"
#include "llvm/Analysis/Jeandle/PartialEscapeUtils.h"
#include "llvm/Analysis/ValueTracking.h"
#include "llvm/IR/Dominators.h"
#include "llvm/IR/Function.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/InstrTypes.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/Jeandle/JeandleUtils.h"
#include "llvm/IR/Jeandle/Metadata.h"
#include "llvm/IR/Module.h"
#include "llvm/IR/ValueHandle.h"
#include "llvm/Transforms/Jeandle/JeandleTransformUtils.h"
#include "llvm/Transforms/Utils/Local.h"

#define DEBUG_TYPE "jeandle-java-op-length-folding"

using namespace llvm;

namespace {

static Value *resolveArrayLength(Value *Receiver, Type *Ty,
                                 const DataLayout &DL,
                                 SmallVectorImpl<Value *> &Allocations) {
  auto Strip = [&](Value *V) -> Value * {
    int64_t Offset = 0;
    bool NonConstant = false;
    Value *Base =
        jeandle::pea::stripPointerCastsAndOffsets(V, DL, &Offset, &NonConstant);
    return NonConstant || Offset ? nullptr : Base;
  };
  auto GetLength = [&](CallBase *Alloc) -> Value * {
    Value *Len = jeandle::pea::getJeandleNewArrayLength(Alloc);
    if (!Len || Len->getType() != Ty)
      return nullptr;
    Allocations.push_back(Alloc);
    return Len;
  };
  Value *Base = Strip(Receiver);
  if (!Base)
    return nullptr;
  if (auto *Alloc = dyn_cast<CallBase>(Base))
    return GetLength(Alloc);
  return projectAllocationProperty(Receiver, Ty, GetLength, Strip);
}

// Dead pointer wrappers can keep an otherwise unused allocation alive after
// folding. Bound the walk, and leave live merges (including deopt uses) alone.
static void removeDeadWrappers(CallBase &Allocation) {
  SmallVector<WeakTrackingVH, 16> Worklist{&Allocation};
  SmallPtrSet<Value *, 32> Seen;
  Seen.insert(&Allocation);
  for (unsigned I = 0; I < Worklist.size() && Worklist.size() < 64; ++I) {
    Value *V = Worklist[I];
    for (User *U : V->users()) {
      auto *Inst = dyn_cast<Instruction>(U);
      if (Inst && Inst->getType()->isPointerTy() &&
          (isa<CastInst>(Inst) || isa<GetElementPtrInst>(Inst) ||
           isa<FreezeInst>(Inst) || isa<PHINode>(Inst) ||
           isa<SelectInst>(Inst)) &&
          Seen.insert(Inst).second) {
        Worklist.push_back(Inst);
        if (Worklist.size() == 64)
          break;
      }
    }
  }
  for (const WeakTrackingVH &H : reverse(Worklist)) {
    auto *I = dyn_cast_or_null<Instruction>(H);
    if (I && I != &Allocation && isInstructionTriviallyDead(I))
      I->eraseFromParent();
  }
}

// TODO: Eliminate dynamic temporary arrays retained only by deopt state after
// size/length folding, using valid rematerialization or reexecution. Preserve
// negative-length exceptions and evaluation order.
static bool canRemoveUnusedArray(CallBase &CB) {
  if (!CB.use_empty() || !jeandle::pea::isJeandleNewArrayCall(&CB) ||
      (!isa<CallInst>(CB) && !isa<InvokeInst>(CB)) ||
      !CB.getType()->isPointerTy() ||
      CB.getType()->getPointerAddressSpace() != 1 ||
      !CB.getArgOperand(0)->getType()->isPointerTy())
    return false;
  for (unsigned I = 1; I != 5; ++I)
    if (!CB.getArgOperand(I)->getType()->isIntegerTy(32))
      return false;
  auto *Uninitialized = dyn_cast<ConstantInt>(CB.getArgOperand(5));
  auto *Deferred = dyn_cast<ConstantInt>(CB.getArgOperand(6));
  if (!Uninitialized || !Uninitialized->getType()->isIntegerTy(1) ||
      !Deferred || !Deferred->getType()->isIntegerTy(1) || !Deferred->isZero())
    return false;
  auto Element = jeandle::elementTypeForArrayKlass(
      jeandle::pea::extractAllocationKlass(&CB));
  return Element != jeandle::JBasicType::Count &&
         (Uninitialized->isZero() || Element != jeandle::JBasicType::Object);
}

// Keep the original call, BCI, bundles and exception edge for negative lengths.
// The new edge bypasses only an allocation whose object has no remaining uses.
static void bypassUnusedArray(CallBase &CB, bool NonNegative) {
  if (NonNegative) {
    if (auto *II = dyn_cast<InvokeInst>(&CB)) {
      II->getUnwindDest()->removePredecessor(II->getParent());
      BranchInst::Create(II->getNormalDest(), II->getIterator());
    }
    CB.eraseFromParent();
    return;
  }

  BasicBlock *Before = CB.getParent();
  BasicBlock *Slow =
      Before->splitBasicBlock(CB.getIterator(), "arraylength.negative_length");
  BasicBlock *Normal;
  if (auto *II = dyn_cast<InvokeInst>(&CB)) {
    Normal = II->getNormalDest();
    for (PHINode &PN : Normal->phis())
      PN.addIncoming(PN.getIncomingValueForBlock(Slow), Before);
  } else {
    Normal = Slow->splitBasicBlock(std::next(CB.getIterator()),
                                   "arraylength.continue");
  }
  IRBuilder<> B(Before->getTerminator());
  Value *Negative = B.CreateICmpSLT(CB.getArgOperand(1), B.getInt32(0),
                                    "arraylength.is_negative");
  B.CreateCondBr(Negative, Slow, Normal);
  Before->getTerminator()->eraseFromParent();
}

} // end anonymous namespace

PreservedAnalyses JavaOpLengthFolding::run(Function &F,
                                           FunctionAnalysisManager &FAM) {
  // Gate on jeandle.java_method_compilation, mirroring PartialEscapeIterative.
  Module *M = F.getParent();
  if (!M || !M->getNamedMetadata(jeandle::Metadata::JavaMethodCompilation))
    return PreservedAnalyses::all();

  DominatorTree &DT = FAM.getResult<DominatorTreeAnalysis>(F);
  const DataLayout &DL = M->getDataLayout();

  // Collect folds first, apply after the walk. WeakTrackingVH handles
  // chains like %l1 = arraylength(new(7)); %a1 = new_array(%l1);
  // %l2 = arraylength(%a1): %l2's recorded length IS the %l1 call, which a
  // sibling fold RAUWs (to 7) and erases — the handle follows the RAUW.
  struct Fold {
    WeakTrackingVH CB;
    WeakTrackingVH Len;
  };
  SmallVector<Fold, 8> Folds;
  // Every successful cache insertion commits one fold and registers all its
  // allocation candidates. A hit only has to add the new use of the length.
  DenseMap<Value *, Value *> Lengths;
  SmallVector<WeakTrackingVH, 8> Candidates;
  SmallPtrSet<Value *, 16> CandidateSet;
  for (BasicBlock &BB : F) {
    // Dominance is vacuous in unreachable blocks. A query there may even
    // supply the length of its own receiver.
    if (!DT.isReachableFromEntry(&BB))
      continue;
    for (Instruction &I : BB) {
      auto *CB = dyn_cast<CallBase>(&I);
      if (!CB || !isFoldableArrayLength(*CB))
        continue;

      // Validate the use before projecting. Each length is an allocation
      // operand, and a new PHI/select is placed at its receiver merge, so
      // the projection is available wherever the receiver is available.
      Value *Receiver = CB->getArgOperand(0);
      if (!DT.dominates(Receiver, CB))
        continue;
      auto [It, Inserted] = Lengths.try_emplace(Receiver, nullptr);
      if (Inserted) {
        SmallVector<Value *, 4> Allocations;
        It->second =
            resolveArrayLength(Receiver, CB->getType(), DL, Allocations);
        if (It->second)
          for (Value *Allocation : Allocations)
            if (CandidateSet.insert(Allocation).second)
              Candidates.push_back(Allocation);
      }
      if (Value *Len = It->second) {
        assert(Len->getType() == CB->getType() && DT.dominates(Len, CB) &&
               "length must be available at every reachable receiver use");
        Folds.push_back({CB, Len});
      }
    }
  }

  if (Folds.empty())
    return PreservedAnalyses::all();

  bool ChangedCFG = false;
  for (auto &[CBH, LenH] : Folds) {
    auto *CB = cast_or_null<CallBase>(CBH);
    Value *Len = LenH;
    if (!CB || !Len || Len->getType() != CB->getType())
      continue;
    if (auto *II = dyn_cast<InvokeInst>(CB)) {
      // Invoke form (not emitted by the frontend today, but earlier passes
      // or a future frontend may produce it): turn it into an unconditional
      // branch to the normal dest, mirroring PEA's eraseAllocation. The
      // arraylength result's uses are all on the normal edge and are
      // covered by the dominance check above.
      BasicBlock *Normal = II->getNormalDest();
      BasicBlock *Unwind = II->getUnwindDest();
      II->replaceAllUsesWith(Len);
      BranchInst::Create(Normal, II->getIterator());
      Unwind->removePredecessor(II->getParent());
      II->eraseFromParent();
      ChangedCFG = true;
    } else {
      CB->replaceAllUsesWith(Len);
      CB->eraseFromParent();
    }
  }

  // Finish all analysis queries before changing the allocation CFG. Length
  // invokes above may already have removed edges, so refresh dominance first.
  if (ChangedCFG)
    DT.recalculate(F);
  AssumptionCache &AC = FAM.getResult<AssumptionAnalysis>(F);
  SmallVector<std::pair<WeakTrackingVH, bool>, 8> Unused;
  for (const WeakTrackingVH &H : Candidates) {
    auto *CB = dyn_cast_or_null<CallBase>(H);
    if (!CB)
      continue;
    removeDeadWrappers(*CB);
    if (!canRemoveUnusedArray(*CB))
      continue;
    Value *Length = CB->getArgOperand(1);
    if (auto *C = dyn_cast<ConstantInt>(Length))
      if (C->isNegative())
        continue;
    Unused.push_back(
        {CB, isKnownNonNegative(Length, SimplifyQuery(DL, &DT, &AC, CB))});
  }
  for (auto &[H, NonNegative] : Unused) {
    if (auto *CB = dyn_cast_or_null<CallBase>(H)) {
      bypassUnusedArray(*CB, NonNegative);
      ChangedCFG = true;
    }
  }

  if (ChangedCFG)
    return PreservedAnalyses::none();
  PreservedAnalyses PA;
  PA.preserveSet<CFGAnalyses>(); // calls erased in place, CFG untouched
  return PA;
}
