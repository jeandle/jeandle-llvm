//===- InitializedArrayLoads.cpp - Non-null elements of local Java arrays -===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "llvm/ADT/PostOrderIterator.h"
#include "llvm/Analysis/AssumptionCache.h"
#include "llvm/Analysis/CFG.h"
#include "llvm/Analysis/Jeandle/PartialEscapeUtils.h"
#include "llvm/Analysis/LoopInfo.h"
#include "llvm/Analysis/SimplifyQuery.h"
#include "llvm/Analysis/ValueTracking.h"
#include "llvm/IR/Dominators.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/IntrinsicInst.h"
#include "llvm/IR/Jeandle/JeandleUtils.h"
#include "llvm/IR/PatternMatch.h"
#include "llvm/Transforms/Jeandle/CheckOptimization.h"

using namespace llvm;
using namespace llvm::PatternMatch;

namespace {
struct ElementAccess {
  Instruction *MemoryOp;
  Value *Index;
  ConstantInt *BaseOffset;
};

// Follow every use of the allocation and its two array address GEPs. One
// syntactic store must account for every write, and the array must stay local.
bool collectAccesses(CallBase &Array, SmallVectorImpl<ElementAccess> &Loads,
                     ElementAccess &Store) {
  unsigned Budget = 256;
  for (Use &U : Array.uses()) {
    if (!Budget--)
      return false;
    if (auto *CB = dyn_cast<CallBase>(U.getUser())) {
      if (CB->isOperandBundleOfType(LLVMContext::OB_deopt, U.getOperandNo()) &&
          (CB->getIntrinsicID() == Intrinsic::experimental_deoptimize ||
           jeandle::pea::isJeandleCallNamed(CB, "jeandle.safepoint_poll")))
        continue;
      if (jeandle::pea::isJeandleArrayStoreCheck(CB) && CB->arg_size() == 2 &&
          CB->isArgOperand(&U) && CB->getArgOperandNo(&U) == 1)
        continue;
      return false;
    }
    auto *Base = dyn_cast<GetElementPtrInst>(U.getUser());
    if (!Base || !Base->getSourceElementType()->isIntegerTy(8) ||
        Base->getNumIndices() != 1)
      return false;
    auto *Offset = dyn_cast<ConstantInt>(Base->getOperand(1));
    if (!Offset)
      return false;
    for (User *BU : Base->users()) {
      auto *Slot = dyn_cast<GetElementPtrInst>(BU);
      if (!Budget-- || !Slot || Slot->getNumIndices() != 1 ||
          !jeandle::isJavaOopType(Slot->getSourceElementType()))
        return false;
      auto *Index = dyn_cast<ZExtInst>(Slot->getOperand(1));
      if (!Index || !Index->getSrcTy()->isIntegerTy(32))
        return false;
      for (Use &SU : Slot->uses()) {
        auto *I = dyn_cast<Instruction>(SU.getUser());
        if (!Budget-- || !I || !I->getMetadata("jeandle.array.access"))
          return false;
        ElementAccess Access{I, Index->getOperand(0), Offset};
        if (auto *LI = dyn_cast<LoadInst>(I)) {
          if (LI->getType() != Slot->getSourceElementType())
            return false;
          Loads.push_back(Access);
        } else if (auto *SI = dyn_cast<StoreInst>(I)) {
          if (Store.MemoryOp ||
              SU.getOperandNo() != SI->getPointerOperandIndex() ||
              SI->getValueOperand()->getType() != Slot->getSourceElementType())
            return false;
          Store = Access;
        } else {
          return false;
        }
      }
    }
  }
  return Store.MemoryOp && !Loads.empty();
}

bool storesNonNull(StoreInst &Store, DominatorTree &DT, AssumptionCache &AC) {
  Value *V = Store.getValueOperand();
  if (!isGuaranteedNotToBeUndefOrPoison(V, &AC, &Store, &DT))
    return false;
  SimplifyQuery Q(Store.getModule()->getDataLayout(), &DT, &AC, &Store);
  if (isKnownNonZero(V, Q))
    return true;
  // A null check on the decoded oop also establishes that its encoding is
  // nonzero. The array store writes that same encoding.
  if (jeandle::isNarrowOopType(V->getType()) && V->hasUseList() &&
      !V->hasNUsesOrMore(32))
    for (User *U : V->users())
      if (auto *Decode = dyn_cast<AddrSpaceCastInst>(U))
        if (jeandle::isWideOopType(Decode->getType()) &&
            DT.dominates(Decode, &Store) && isKnownNonZero(Decode, Q))
          return true;
  return false;
}

// Every entry into Join must either have completed the fill or have length
// zero. An in-bounds read below Join excludes the latter path.
bool afterFill(Loop &L, BasicBlockEdge Complete, Value *Length,
               BasicBlock *Read, DominatorTree &DT) {
  if (DT.dominates(Complete, Read))
    return true;
  BasicBlock *Preheader = L.getLoopPreheader();
  BasicBlock *Guard = Preheader ? Preheader->getSinglePredecessor() : nullptr;
  auto *Br = Guard ? dyn_cast<BranchInst>(Guard->getTerminator()) : nullptr;
  if (!Br || !Br->isConditional())
    return false;
  unsigned Empty;
  if (match(Br->getCondition(),
            m_c_SpecificICmp(ICmpInst::ICMP_EQ, m_Specific(Length), m_Zero())))
    Empty = 0;
  else if (match(Br->getCondition(),
                 m_c_SpecificICmp(ICmpInst::ICMP_NE, m_Specific(Length),
                                  m_Zero())))
    Empty = 1;
  else
    return false;
  BasicBlock *Join = Br->getSuccessor(Empty);
  if (Br->getSuccessor(1 - Empty) != Preheader || Join == Preheader ||
      pred_size(Join) != 2 || !DT.dominates(Join, Read))
    return false;
  for (BasicBlock *Pred : predecessors(Join))
    if (Pred != Guard && !DT.dominates(Complete, BasicBlockEdge(Pred, Join)))
      return false;
  return true;
}

bool markLoads(CallBase &Array, Value *Length, LoopInfo &LI, DominatorTree &DT,
               AssumptionCache &AC) {
  if (!Length->getType()->isIntegerTy(32) || LI.getLoopFor(Array.getParent()) ||
      (!isGuaranteedNotToBeUndefOrPoison(Length) &&
       !jeandle::pea::isJeandleArrayLength(dyn_cast<CallBase>(Length))))
    return false;
  SmallVector<ElementAccess, 4> Loads;
  ElementAccess Write{};
  if (!collectAccesses(Array, Loads, Write))
    return false;
  auto &Store = *cast<StoreInst>(Write.MemoryOp);
  Loop *L = LI.getLoopFor(Store.getParent());
  if (!L || Write.Index != L->getCanonicalInductionVariable() ||
      !storesNonNull(Store, DT, AC))
    return false;
  BasicBlock *Latch = L->getLoopLatch();
  ICmpInst *Cmp = L->getLatchCmpInst();
  if (!Cmp || !Cmp->isEquality() || !DT.dominates(Store.getParent(), Latch))
    return false;
  Value *Next = cast<PHINode>(Write.Index)->getIncomingValueForBlock(Latch);
  if (!match(Cmp, m_c_ICmp(m_Specific(Next), m_Specific(Length))))
    return false;
  unsigned Done = Cmp->getPredicate() == ICmpInst::ICMP_EQ ? 0 : 1;
  auto *Br = cast<BranchInst>(Latch->getTerminator());
  if (Br->getSuccessor(1 - Done) != L->getHeader() ||
      L->contains(Br->getSuccessor(Done)))
    return false;
  BasicBlockEdge Complete(Latch, Br->getSuccessor(Done));
  bool Changed = false;
  for (ElementAccess &Read : Loads) {
    Instruction *Load = Read.MemoryOp;
    if (Load->getMetadata(LLVMContext::MD_nonnull) ||
        Load->getType() != Store.getValueOperand()->getType() ||
        Read.BaseOffset != Write.BaseOffset ||
        !isGuaranteedNotToBeUndefOrPoison(Read.Index, &AC, Load, &DT) ||
        !isImpliedByDomCondition(ICmpInst::ICMP_ULT, Read.Index, Length, Load,
                                 Load->getModule()->getDataLayout())
             .value_or(false) ||
        !afterFill(*L, Complete, Length, Load->getParent(), DT))
      continue;
    Load->setMetadata(LLVMContext::MD_nonnull,
                      MDNode::get(Load->getContext(), {}));
    Changed = true;
  }
  return Changed;
}
} // namespace

bool llvm::markFullyInitializedArrayLoads(Function &F,
                                          FunctionAnalysisManager &FAM) {
  Function *NewArray = F.getParent()->getFunction("jeandle.new_array");
  if (!NewArray || NewArray->use_empty() || F.getInstructionCount() > 10000)
    return false;
  SmallVector<CallBase *, 4> Arrays;
  for (Instruction &I : instructions(F))
    if (auto *CB = dyn_cast<CallBase>(&I))
      if (jeandle::pea::isJeandleNewArrayCall(CB)) {
        Arrays.push_back(CB);
        if (Arrays.size() == 16)
          break;
      }
  if (Arrays.empty())
    return false;
  auto &LI = FAM.getResult<LoopAnalysis>(F);
  if (LI.empty())
    return false;
  ReversePostOrderTraversal<const Function *> RPOT(&F);
  if (containsIrreducibleCFG<const BasicBlock *>(RPOT, LI))
    return false;
  auto &DT = FAM.getResult<DominatorTreeAnalysis>(F);
  auto &AC = FAM.getResult<AssumptionAnalysis>(F);
  bool Changed = false;
  for (CallBase *Array : Arrays)
    Changed |= markLoads(*Array, jeandle::pea::getJeandleNewArrayLength(Array),
                         LI, DT, AC);
  return Changed;
}
