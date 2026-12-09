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
#include "llvm/IR/IntrinsicInst.h"
#include "llvm/IR/Jeandle/JeandleUtils.h"
#include "llvm/IR/PatternMatch.h"
#include "llvm/Transforms/Jeandle/CheckFacts.h"
#include "llvm/Transforms/Jeandle/CheckOptimization.h"

using namespace llvm;
using namespace llvm::PatternMatch;

namespace {
struct ElementAccess {
  Instruction *MemoryOp;
  Value *Index;
  ConstantInt *BaseOffset;
};

// Account for every access to the allocation. Calls that could publish the
// array or write through an alias invalidate the all-elements proof.
bool collectAccesses(CallBase &Array, SmallVectorImpl<ElementAccess> &Loads,
                     SmallVectorImpl<ElementAccess> &Stores) {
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
      auto *Index = dyn_cast<CastInst>(Slot->getOperand(1));
      if (!Index || !isa<SExtInst, ZExtInst>(Index) ||
          !Index->getSrcTy()->isIntegerTy(32))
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
          if (Stores.size() >= 16 ||
              SU.getOperandNo() != SI->getPointerOperandIndex() ||
              SI->getValueOperand()->getType() != Slot->getSourceElementType())
            return false;
          Stores.push_back(Access);
        } else {
          return false;
        }
      }
    }
  }
  return !Stores.empty() && !Loads.empty();
}

bool storesNonNull(StoreInst &Store, DominatorTree &DT, AssumptionCache &AC) {
  Value *V = Store.getValueOperand();
  // Encoding preserves both nullness and definedness of a Java reference.
  if (auto *Encode = dyn_cast<AddrSpaceCastInst>(V))
    if (jeandle::isNarrowOopType(V->getType()) &&
        jeandle::isWideOopType(Encode->getSrcTy()))
      V = Encode->getOperand(0);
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

// The fill writes indices [0, Length) on the paths that complete the loop.
bool afterScalarFill(ElementAccess &Write, Loop &L, Value *Length,
                     BasicBlock *Read, DominatorTree &DT) {
  if (Write.Index != L.getCanonicalInductionVariable())
    return false;
  BasicBlock *Latch = L.getLoopLatch();
  ICmpInst *Cmp = L.getLatchCmpInst();
  if (!Cmp || !Cmp->isEquality() ||
      !DT.dominates(Write.MemoryOp->getParent(), Latch))
    return false;
  Value *Next = cast<PHINode>(Write.Index)->getIncomingValueForBlock(Latch);
  if (!match(Cmp, m_c_ICmp(m_Specific(Next), m_Specific(Length))))
    return false;
  unsigned Done = Cmp->getPredicate() == ICmpInst::ICMP_EQ ? 0 : 1;
  auto *Br = cast<BranchInst>(Latch->getTerminator());
  if (Br->getSuccessor(1 - Done) != L.getHeader() ||
      L.contains(Br->getSuccessor(Done)))
    return false;
  BasicBlockEdge Complete(Latch, Br->getSuccessor(Done));
  return afterFill(L, Complete, Length, Read, DT);
}

// At the header, [0, I) is initialized: I starts at zero, and both writes
// dominate the latch. I is even, so I + 1 is representable and I + 1 < Length
// guarantees that the increment by two cannot overflow. On the exit there
// can be at most one remaining element.
bool afterPairFill(ElementAccess &First, Loop &L, Value *Length,
                   ArrayRef<ElementAccess> Stores, BasicBlock *Read,
                   DominatorTree &DT) {
  auto *IV = dyn_cast<PHINode>(First.Index);
  BasicBlock *Latch = L.getLoopLatch();
  BasicBlock *Entry = L.getLoopPredecessor();
  BasicBlock *Header = L.getHeader();
  if (!IV || IV->getParent() != Header || !Latch || !Entry ||
      IV->getNumIncomingValues() != 2 ||
      !match(IV->getIncomingValueForBlock(Entry), m_Zero()) ||
      !match(IV->getIncomingValueForBlock(Latch),
             m_c_Add(m_Specific(IV), m_SpecificInt(2))) ||
      !DT.dominates(First.MemoryOp->getParent(), Latch))
    return false;

  auto *Guard = dyn_cast<BranchInst>(Header->getTerminator());
  Value *Second;
  if (!Guard || !Guard->isConditional() ||
      !match(Guard->getCondition(),
             m_SpecificICmp(ICmpInst::ICMP_SLT, m_Value(Second),
                            m_Specific(Length))) ||
      !match(Second, m_AddLike(m_Specific(IV), m_One())) ||
      !L.contains(Guard->getSuccessor(0)))
    return false;
  BasicBlock *Tail = Guard->getSuccessor(1);
  if (L.contains(Tail) || !DT.dominates(BasicBlockEdge(Header, Tail), Read) ||
      !llvm::any_of(Stores, [&](const ElementAccess &S) {
        return S.Index == Second && L.contains(S.MemoryOp) &&
               DT.dominates(S.MemoryOp->getParent(), Latch);
      }))
    return false;

  auto *TailGuard = dyn_cast<BranchInst>(Tail->getTerminator());
  if (!TailGuard || !TailGuard->isConditional() ||
      !match(TailGuard->getCondition(),
             m_SpecificICmp(ICmpInst::ICMP_SLT, m_Specific(IV),
                            m_Specific(Length))))
    return false;
  BasicBlock *Join = TailGuard->getSuccessor(1);
  if (TailGuard->getSuccessor(0) == Join || pred_size(Join) != 2 ||
      !DT.dominates(Join, Read))
    return false;
  for (BasicBlock *Pred : predecessors(Join)) {
    if (Pred == Tail)
      continue;
    return llvm::any_of(Stores, [&](const ElementAccess &S) {
      return S.Index == IV &&
             DT.dominates(BasicBlockEdge(Tail, TailGuard->getSuccessor(0)),
                          S.MemoryOp->getParent()) &&
             DT.dominates(S.MemoryOp->getParent(), Pred);
    });
  }
  return false;
}

bool markLoads(CallBase &Array, Value *Length, LoopInfo &LI, DominatorTree &DT,
               AssumptionCache &AC) {
  if (!Length->getType()->isIntegerTy(32) || LI.getLoopFor(Array.getParent()) ||
      (!isGuaranteedNotToBeUndefOrPoison(Length) &&
       !jeandle::pea::isJeandleArrayLength(dyn_cast<CallBase>(Length))))
    return false;
  SmallVector<ElementAccess, 4> Loads, Stores;
  if (!collectAccesses(Array, Loads, Stores))
    return false;
  ConstantInt *Base = Stores.front().BaseOffset;
  Type *ElementTy =
      cast<StoreInst>(Stores.front().MemoryOp)->getValueOperand()->getType();
  // Additional writes preserve the invariant if they assign whole elements
  // from the same array layout and can only write defined, non-null values.
  for (const ElementAccess &S : Stores) {
    auto &SI = *cast<StoreInst>(S.MemoryOp);
    if (S.BaseOffset != Base || SI.getValueOperand()->getType() != ElementTy ||
        !storesNonNull(SI, DT, AC))
      return false;
  }

  bool Changed = false;
  for (const ElementAccess &Read : Loads) {
    Instruction *Load = Read.MemoryOp;
    BasicBlock *BB = Load->getParent();
    if (Load->getMetadata(LLVMContext::MD_nonnull) ||
        Load->getType() != ElementTy || Read.BaseOffset != Base ||
        !isImpliedByDomCondition(ICmpInst::ICMP_ULT, Read.Index, Length, Load,
                                 Load->getModule()->getDataLayout())
             .value_or(false))
      continue;
    if (!llvm::any_of(Stores, [&](ElementAccess &S) {
          Loop *L = LI.getLoopFor(S.MemoryOp->getParent());
          return L && (afterScalarFill(S, *L, Length, BB, DT) ||
                       afterPairFill(S, *L, Length, Stores, BB, DT));
        }))
      continue;
    // A guard can prove the range of a compound Java index but its arithmetic
    // must also be defined. CheckFacts uses dominating bounds to discharge
    // no-wrap flags when ValueTracking alone cannot establish definedness.
    if (!isGuaranteedNotToBeUndefOrPoison(Read.Index, &AC, Load, &DT) &&
        !jeandle::proveUnsignedLessThan(Read.Index, Length, Load, DT, AC))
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
  if (!NewArray)
    return false;
  SmallVector<CallBase *, 4> Arrays;
  for (User *U : NewArray->users()) {
    auto *CB = dyn_cast<CallBase>(U);
    if (CB && CB->getFunction() == &F &&
        jeandle::pea::isJeandleNewArrayCall(CB)) {
      Arrays.push_back(CB);
      if (Arrays.size() == 16)
        break;
    }
  }
  if (Arrays.empty() || F.getInstructionCount() > 10000)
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
