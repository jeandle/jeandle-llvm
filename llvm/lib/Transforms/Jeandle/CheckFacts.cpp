//===- CheckFacts.cpp - Control-local Java check evidence
//------------------===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "llvm/Transforms/Jeandle/CheckFacts.h"
#include "llvm/ADT/DenseMap.h"
#include "llvm/ADT/PostOrderIterator.h"
#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/Analysis/AssumptionCache.h"
#include "llvm/Analysis/CFG.h"
#include "llvm/Analysis/LoopInfo.h"
#include "llvm/Analysis/OptimizationRemarkEmitter.h"
#include "llvm/Analysis/ScalarEvolution.h"
#include "llvm/Analysis/ScalarEvolutionExpressions.h"
#include "llvm/Analysis/SimplifyQuery.h"
#include "llvm/Analysis/ValueTracking.h"
#include "llvm/IR/ConstantRange.h"
#include "llvm/IR/Dominators.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/Jeandle/JavaType.h"
#include "llvm/IR/Module.h"
#include "llvm/IR/Operator.h"
#include "llvm/IR/PatternMatch.h"
#include "llvm/Support/Debug.h"
#include "llvm/Transforms/Jeandle/CheckOptimization.h"

#define DEBUG_TYPE "jeandle-check-facts"

using namespace llvm;
using namespace llvm::jeandle;
using namespace llvm::PatternMatch;

const char *llvm::jeandle::checkProofReasonName(CheckProofReason Reason) {
  switch (Reason) {
  case CheckProofReason::Proven:
    return "proven";
  case CheckProofReason::Budget:
    return "budget";
  case CheckProofReason::Unsupported:
    return "unsupported";
  case CheckProofReason::Undefined:
    return "undefined";
  case CheckProofReason::Nullable:
    return "nullable";
  case CheckProofReason::Ungrounded:
    return "ungrounded-cycle";
  case CheckProofReason::HistoricalReceiver:
    return "historical-receiver";
  case CheckProofReason::IrreducibleCFG:
    return "irreducible-cfg";
  case CheckProofReason::NativeWidthWrap:
    return "native-width-wrap";
  case CheckProofReason::MissingRelation:
    return "missing-relation";
  }
  llvm_unreachable("unknown check proof reason");
}

Value *llvm::jeandle::checkArrayIdentity(Value *V, Instruction *Point,
                                         DominatorTree &DT,
                                         AssumptionCache &AC) {
  for (unsigned Depth = 0; Depth != 16; ++Depth) {
    Value *Input = nullptr;
    if (auto *FI = dyn_cast<FreezeInst>(V)) {
      if (isGuaranteedNotToBeUndefOrPoison(FI->getOperand(0), &AC, Point, &DT))
        Input = FI->getOperand(0);
    } else {
      Input = getJavaIdentityInput(V);
    }
    if (!Input || Input == V || Input->getType() != V->getType())
      break;
    V = Input;
  }
  return V;
}

// A null-coalescing select is null exactly when both operands are null.
// Look for an edge excluding that case, including short-circuit boolean IR.
static bool isNonNullCoalescingSelect(SelectInst &SI, Instruction *Point,
                                      DominatorTree &DT, AssumptionCache &AC) {
  Value *X;
  auto IsNull = [](auto Operand) {
    return m_c_SpecificICmp(ICmpInst::ICMP_EQ, Operand, m_Zero());
  };
  auto NonNull = [](auto Operand) {
    return m_c_SpecificICmp(ICmpInst::ICMP_NE, Operand, m_Zero());
  };
  bool SelectOnNull = match(SI.getCondition(), IsNull(m_Value(X)));
  if (!SelectOnNull && !match(SI.getCondition(), NonNull(m_Value(X))))
    return false;
  Value *Y = SelectOnNull ? SI.getTrueValue() : SI.getFalseValue();
  if (X != (SelectOnNull ? SI.getFalseValue() : SI.getTrueValue()) ||
      !isGuaranteedNotToBeUndefOrPoison(SI.getCondition(), &AC, Point, &DT) ||
      !isGuaranteedNotToBeUndefOrPoison(X, &AC, Point, &DT) ||
      !isGuaranteedNotToBeUndefOrPoison(Y, &AC, Point, &DT))
    return false;

  auto *Node = DT.getNode(Point->getParent());
  for (unsigned Depth = 0; Node && Depth < 16;
       ++Depth, Node = Node->getIDom()) {
    auto *Br = dyn_cast<BranchInst>(Node->getBlock()->getTerminator());
    if (!Br || !Br->isConditional())
      continue;
    unsigned Good;
    if (match(Br->getCondition(),
              m_c_LogicalAnd(IsNull(m_Specific(X)), IsNull(m_Specific(Y)))))
      Good = 1;
    else if (match(Br->getCondition(), m_c_LogicalOr(NonNull(m_Specific(X)),
                                                     NonNull(m_Specific(Y)))))
      Good = 0;
    else
      continue;
    if (DT.dominates(BasicBlockEdge(Br->getParent(), Br->getSuccessor(Good)),
                     Point->getParent()))
      return true;
  }
  return false;
}

CheckProof llvm::jeandle::knownDefinedNonNull(Value *V, Instruction *Point,
                                              DominatorTree &DT,
                                              AssumptionCache &AC,
                                              LoopInfo &LI) {
  auto Result = [&](CheckProofReason R) { return CheckProof{R, Point, 0, V}; };
  if (!V->getType()->isPointerTy() ||
      !DT.isReachableFromEntry(Point->getParent()))
    return Result(CheckProofReason::Unsupported);
  SmallVector<Value *, 16> Pending{V}, Sources, Conditions;
  bool HasPhi = false;
  SmallPtrSet<Value *, 32> Seen, Grounded;
  DenseMap<Value *, SmallVector<Value *, 2>> Users;
  SmallPtrSet<Loop *, 4> CarrierLoops;
  unsigned Budget = 512;
  SimplifyQuery Q(Point->getModule()->getDataLayout(), &DT, &AC, Point);
  // Test a guard on the merged value itself before examining its inputs.
  // At this point the guard describes the current dynamic SSA value.
  if (isa<SelectInst, PHINode>(V) &&
      isGuaranteedNotToBeUndefOrPoison(V, &AC, Point, &DT) &&
      isKnownNonZero(V, Q))
    return Result(CheckProofReason::Proven);
  if (auto *SI = dyn_cast<SelectInst>(V))
    if (isNonNullCoalescingSelect(*SI, Point, DT, AC))
      return Result(CheckProofReason::Proven);
  while (!Pending.empty()) {
    Value *Current = Pending.pop_back_val();
    if (!Seen.insert(Current).second)
      continue;
    if (!Budget-- || Seen.size() > 64)
      return Result(CheckProofReason::Budget);
    SmallVector<Value *, 4> Inputs;
    if (auto *PN = dyn_cast<PHINode>(Current)) {
      HasPhi = true;
      if (Loop *L = LI.getLoopFor(PN->getParent())) {
        while (L->getParentLoop())
          L = L->getParentLoop();
        CarrierLoops.insert(L);
      }
      append_range(Inputs, PN->incoming_values());
    } else if (auto *SI = dyn_cast<SelectInst>(Current)) {
      if (!isGuaranteedNotToBeUndefOrPoison(SI->getCondition(), &AC, Point,
                                            &DT))
        return Result(CheckProofReason::Undefined);
      Conditions.push_back(SI->getCondition());
      Inputs.push_back(SI->getTrueValue());
      Inputs.push_back(SI->getFalseValue());
    } else {
      if (!isGuaranteedNotToBeUndefOrPoison(Current, &AC, Point, &DT))
        return Result(CheckProofReason::Undefined);
      if (!isKnownNonZero(Current, Q))
        return Result(CheckProofReason::Nullable);
      Sources.push_back(Current);
    }
    for (Value *Input : Inputs) {
      if (!Budget--)
        return Result(CheckProofReason::Budget);
      Users[Input].push_back(Current);
      Pending.push_back(Input);
    }
  }
  if (HasPhi) {
    for (BasicBlock &BB : *Point->getFunction()) {
      if (Budget < 1 + succ_size(&BB))
        return Result(CheckProofReason::Budget);
      Budget -= 1 + succ_size(&BB);
    }
    ReversePostOrderTraversal<const Function *> RPOT(Point->getFunction());
    if (containsIrreducibleCFG<const BasicBlock *>(RPOT, LI))
      return Result(CheckProofReason::IrreducibleCFG);
  }
  for (Value *Condition : Conditions)
    if (!isGuaranteedNotToBeUndefOrPoison(Condition))
      for (Loop *L : CarrierLoops)
        if (!L->isLoopInvariant(Condition))
          return Result(CheckProofReason::HistoricalReceiver);
  for (Value *Source : Sources) {
    // Context-free contracts apply to every dynamic instance. A guard at the
    // query point can describe an older carried receiver only if invariant.
    SimplifyQuery GlobalQ(Point->getModule()->getDataLayout());
    if (isGuaranteedNotToBeUndefOrPoison(Source) &&
        isKnownNonZero(Source, GlobalQ))
      continue;
    for (Loop *L : CarrierLoops)
      if (!L->isLoopInvariant(Source))
        return Result(CheckProofReason::HistoricalReceiver);
  }
  Pending = Sources;
  while (!Pending.empty()) {
    Value *Current = Pending.pop_back_val();
    if (!Grounded.insert(Current).second)
      continue;
    append_range(Pending, Users[Current]);
  }
  // Ground every component, including an otherwise disconnected cyclic arm.
  if (Grounded.size() != Seen.size())
    return Result(CheckProofReason::Ungrounded);
  return Result(CheckProofReason::Proven);
}

namespace {
struct Relation {
  ICmpInst::Predicate Pred;
  Value *LHS;
  Value *RHS;
};

// A nonnegative variable stride preserves a signed induction interval if even
// the greatest possible last update fits in the native width.
static bool isBoundedInduction(Value *Index, Value *Length, Instruction *Check,
                               ScalarEvolution &SE, DominatorTree &DT,
                               AssumptionCache &AC) {
  auto *Phi = dyn_cast<PHINode>(Index);
  if (!Phi || Phi->getNumIncomingValues() != 2)
    return false;
  const auto *AR = dyn_cast<SCEVAddRecExpr>(SE.getSCEV(Phi));
  if (!AR || !AR->isAffine() || Phi->getParent() != AR->getLoop()->getHeader())
    return false;
  const Loop *L = AR->getLoop();
  BasicBlock *PH = L->getLoopPredecessor(), *Latch = L->getLoopLatch();
  if (!PH || !Latch || !L->contains(Check) || !L->isLoopInvariant(Length))
    return false;
  auto *Add = dyn_cast<BinaryOperator>(Phi->getIncomingValueForBlock(Latch));
  auto *Br = dyn_cast<BranchInst>(Latch->getTerminator());
  auto *Cmp = L->getLatchCmpInst();
  if (!Add || Add->getOpcode() != Instruction::Add || !Cmp)
    return false;
  Value *Step =
      Add->getOperand(0) == Phi ? Add->getOperand(1) : Add->getOperand(0);
  if (isa<Constant>(Step) || !L->isLoopInvariant(Step) ||
      (Add->getOperand(0) != Phi && Add->getOperand(1) != Phi))
    return false;
  bool ExitOnTrue = Br->getSuccessor(1) == Phi->getParent();
  if (Br->getSuccessor(ExitOnTrue ? 1 : 0) != Phi->getParent() ||
      L->contains(Br->getSuccessor(ExitOnTrue ? 0 : 1)))
    return false;
  auto Pred = ExitOnTrue ? Cmp->getInversePredicate() : Cmp->getPredicate();
  Value *Limit = Cmp->getOperand(1);
  if (Cmp->getOperand(0) != Add) {
    if (Limit != Add)
      return false;
    Limit = Cmp->getOperand(0);
    Pred = ICmpInst::getSwappedPredicate(Pred);
  }
  if (Pred != ICmpInst::ICMP_SLT || !L->isLoopInvariant(Limit))
    return false;

  Value *Start = Phi->getIncomingValueForBlock(PH);
  Instruction *Point = PH->getTerminator();
  for (Value *V : {Start, Step, Limit, Length})
    if (!DT.dominates(V, Point) ||
        !isGuaranteedNotToBeUndefOrPoison(V, &AC, Point, &DT))
      return false;

  auto Guards = ScalarEvolution::LoopGuards::collect(L, SE);
  auto AtEntry = [&](Value *V) {
    return SE.applyLoopGuards(SE.getSCEV(V), Guards);
  };
  auto *StartS = AtEntry(Start), *StepS = AtEntry(Step),
       *LimitS = AtEntry(Limit);
  if (SE.getSignedRangeMin(StepS).isNegative() ||
      SE.getSignedRangeMin(StartS).isNegative() ||
      !SE.isKnownPredicate(ICmpInst::ICMP_SLT, StartS, LimitS) ||
      !SE.isKnownPredicate(ICmpInst::ICMP_SLE, SE.getSCEV(Limit),
                           SE.getSCEV(Length)))
    return false;
  APInt Last = SE.getSignedRangeMax(LimitS) - 1;
  return Last.sle(APInt::getSignedMaxValue(Last.getBitWidth()) -
                  SE.getSignedRangeMax(StepS));
}

// A positive divisor makes the sign of a nonzero signed remainder equal to
// the sign of the dividend. The Java floor-mod correction adds the divisor
// precisely for negative remainders, including for MIN_VALUE dividends.
static bool isCorrectedRemainder(Value *Index, Value *Divisor) {
  Value *Rem, *Cond;
  bool AddOnTrue;
  auto Remainder = m_SRem(m_Value(), m_Specific(Divisor));
  if (match(Index,
            m_c_Add(m_CombineAnd(m_Value(Rem), Remainder),
                    m_Select(m_Value(Cond), m_Specific(Divisor), m_Zero()))))
    AddOnTrue = true;
  else if (match(Index, m_c_Add(m_CombineAnd(m_Value(Rem), Remainder),
                                m_Select(m_Value(Cond), m_Zero(),
                                         m_Specific(Divisor)))))
    AddOnTrue = false;
  else {
    auto *Sel = dyn_cast<SelectInst>(Index);
    if (!Sel)
      return false;
    Rem = Sel->getFalseValue();
    AddOnTrue = match(Rem, Remainder);
    if (!AddOnTrue)
      Rem = Sel->getTrueValue();
    if (!match(Rem, Remainder) ||
        !match(AddOnTrue ? Sel->getTrueValue() : Sel->getFalseValue(),
               m_c_Add(m_Specific(Rem), m_Specific(Divisor))))
      return false;
    Cond = Sel->getCondition();
  }
  auto TestsSign = [AddOnTrue](Value *Test, Value *Subject) {
    auto *Cmp = dyn_cast<ICmpInst>(Test);
    bool Negative;
    const APInt *K;
    return Cmp && Cmp->getOperand(0) == Subject &&
           match(Cmp->getOperand(1), m_APInt(K)) &&
           isSignBitCheck(Cmp->getPredicate(), *K, Negative) &&
           Negative == AddOnTrue;
  };
  if (TestsSign(Cond, Rem))
    return true;
  Value *Sign;
  auto ZeroTest =
      m_c_SpecificICmp(AddOnTrue ? ICmpInst::ICMP_NE : ICmpInst::ICMP_EQ,
                       m_Specific(Rem), m_Zero());
  return (AddOnTrue ? match(Cond, m_c_LogicalAnd(ZeroTest, m_Value(Sign)))
                    : match(Cond, m_c_LogicalOr(ZeroTest, m_Value(Sign)))) &&
         TestsSign(Sign, cast<BinaryOperator>(Rem)->getOperand(0));
}

class RangeProof {
  Instruction *Point;
  DominatorTree &DT;
  AssumptionCache &AC;
  ScalarEvolution *SE;
  unsigned Budget = 512;
  bool BudgetExhausted = false;
  SmallVector<Relation, 16> Relations;
  DenseMap<Value *, ConstantRange> Ranges;
  SmallPtrSet<Value *, 16> Active;
  DenseMap<Value *, ConstantRange> ControlRanges;
  SmallPtrSet<Value *, 16> ControlActive;

  bool spend() {
    if (!Budget) {
      BudgetExhausted = true;
      Reason = CheckProofReason::Budget;
      return false;
    }
    --Budget;
    return true;
  }

  void condition(Value *V, bool True, unsigned Depth = 0) {
    if (!spend() || Depth == 8)
      return;
    if (auto *Cmp = dyn_cast<ICmpInst>(V)) {
      if (Cmp->getOperand(0)->getType()->isIntegerTy())
        Relations.push_back(
            {True ? Cmp->getPredicate() : Cmp->getInversePredicate(),
             Cmp->getOperand(0), Cmp->getOperand(1)});
    } else if (auto *BO = dyn_cast<BinaryOperator>(V)) {
      if ((True && BO->getOpcode() == Instruction::And) ||
          (!True && BO->getOpcode() == Instruction::Or)) {
        condition(BO->getOperand(0), True, Depth + 1);
        condition(BO->getOperand(1), True, Depth + 1);
      }
    }
  }

  bool noUnsignedWrap(BinaryOperator *BO, unsigned Depth) {
    if (!spend())
      return false;
    unsigned Width = BO->getType()->getIntegerBitWidth();
    APInt A =
        range(BO->getOperand(0), Depth + 1).getUnsignedMax().zext(Width * 2);
    APInt B =
        range(BO->getOperand(1), Depth + 1).getUnsignedMax().zext(Width * 2);
    APInt Max = BO->getOpcode() == Instruction::Mul ? A * B : A + B;
    if (Max.getActiveBits() <= Width)
      return true;
    Reason = CheckProofReason::NativeWidthWrap;
    return false;
  }

  // Derive this controller's domain from its native modular update and
  // actual exit, independently of any flags on the update. SCEV supplies
  // loop identity only; its flag-dependent range is not used here.
  struct UnitLoopDomain {
    ConstantInt *Start;
    Value *Limit;
  };

  std::optional<UnitLoopDomain> unitLoopDomain(PHINode *PN) {
    if (!SE || !spend() || PN->getNumIncomingValues() != 2)
      return std::nullopt;
    auto *AR = dyn_cast<SCEVAddRecExpr>(SE->getSCEV(PN));
    if (!AR)
      return std::nullopt;
    const Loop *L = AR->getLoop();
    BasicBlock *Preheader = L->getLoopPredecessor();
    BasicBlock *Latch = L->getLoopLatch();
    if (PN->getParent() != L->getHeader() || !Preheader || !Latch)
      return std::nullopt;
    auto *Start =
        dyn_cast_or_null<ConstantInt>(PN->getIncomingValueForBlock(Preheader));
    auto *Next =
        dyn_cast_or_null<BinaryOperator>(PN->getIncomingValueForBlock(Latch));
    if (!Start || !Next || Next->getOpcode() != Instruction::Add)
      return std::nullopt;
    Value *Step = Next->getOperand(1);
    if (Next->getOperand(0) != PN) {
      if (Step != PN)
        return std::nullopt;
      Step = Next->getOperand(0);
    }
    auto *One = dyn_cast<ConstantInt>(Step);
    auto *BI = dyn_cast<BranchInst>(Latch->getTerminator());
    auto *Cmp = BI && BI->isConditional()
                    ? dyn_cast<ICmpInst>(BI->getCondition())
                    : nullptr;
    if (!One || !One->isOne() || !Cmp || !Cmp->isEquality())
      return std::nullopt;
    unsigned Continue = Cmp->getPredicate() == ICmpInst::ICMP_NE ? 0 : 1;
    if (BI->getSuccessor(Continue) != L->getHeader() ||
        L->contains(BI->getSuccessor(1 - Continue)))
      return std::nullopt;
    Value *Limit = Cmp->getOperand(1);
    if (Cmp->getOperand(0) != Next) {
      if (Limit != Next)
        return std::nullopt;
      Limit = Cmp->getOperand(0);
    }
    if (!L->isLoopInvariant(Limit) ||
        !isGuaranteedNotToBeUndefOrPoison(Limit, &AC, Point, &DT))
      return std::nullopt;
    return UnitLoopDomain{Start, Limit};
  }

  // These intervals deliberately ignore SCEV ranges, ValueTracking of
  // expressions, and arithmetic flags. They are used to establish that a
  // flagged operation cannot produce poison, so using its own flag-derived
  // recurrence range would make that proof circular.
  ConstantRange controlRange(Value *V, unsigned Depth = 0) {
    unsigned Width = V->getType()->getIntegerBitWidth();
    if (auto *C = dyn_cast<ConstantInt>(V))
      return ConstantRange(C->getValue());
    if (!spend() || Depth == 12)
      return ConstantRange::getFull(Width);
    if (auto It = ControlRanges.find(V); It != ControlRanges.end())
      return It->second;
    ConstantRange R = ConstantRange::getFull(Width);
    if (isa<Argument, CallBase, LoadInst>(V))
      R = computeConstantRange(V, false, false);
    // A relation is visited from both endpoints. The declared domain of
    // either endpoint remains available when its relations are already active.
    if (!ControlActive.insert(V).second)
      return R;
    for (const Relation &Rel : Relations) {
      if (!spend())
        break;
      auto Pred = Rel.Pred;
      Value *Other = Rel.RHS;
      if (Rel.RHS == V) {
        Other = Rel.LHS;
        Pred = ICmpInst::getSwappedPredicate(Pred);
      } else if (Rel.LHS != V) {
        continue;
      }
      if (!isGuaranteedNotToBeUndefOrPoison(Other, &AC, Point, &DT))
        continue;
      R = R.intersectWith(ConstantRange::makeAllowedICmpRegion(
          Pred, controlRange(Other, Depth + 1)));
    }
    if (auto *BO = dyn_cast<BinaryOperator>(V)) {
      auto A = controlRange(BO->getOperand(0), Depth + 1);
      auto B = controlRange(BO->getOperand(1), Depth + 1);
      R = R.intersectWith(A.binaryOp(BO->getOpcode(), B));
    } else if (auto *Cast = dyn_cast<CastInst>(V)) {
      if (Cast->getOperand(0)->getType()->isIntegerTy())
        R = R.intersectWith(controlRange(Cast->getOperand(0), Depth + 1)
                                .castOp(Cast->getOpcode(), Width));
    } else if (auto *PN = dyn_cast<PHINode>(V)) {
      if (auto Domain = unitLoopDomain(PN)) {
        ConstantRange Limits = controlRange(Domain->Limit, Depth + 1);
        // A constant start below every possible limit reaches that limit
        // before unsigned wrap. Early exits only shorten this domain.
        const APInt &Start = Domain->Start->getValue();
        if (!Limits.isEmptySet() && Start.ult(Limits.getUnsignedMin()))
          R = R.intersectWith(ConstantRange(Start, Limits.getUnsignedMax()));
      }
    }
    ControlActive.erase(V);
    ControlRanges.try_emplace(V, R);
    return R;
  }

  bool flagsCannotPoison(Instruction *I) {
    if (!I->hasPoisonGeneratingFlags())
      return true;
    if (isa<ZExtInst>(I))
      return controlRange(I->getOperand(0)).isAllNonNegative();
    if (auto *Trunc = dyn_cast<TruncInst>(I)) {
      ConstantRange R = controlRange(Trunc->getOperand(0));
      unsigned Width = Trunc->getType()->getIntegerBitWidth();
      return !R.isEmptySet() &&
             (!Trunc->hasNoUnsignedWrap() ||
              R.getUnsignedMax().getActiveBits() <= Width) &&
             (!Trunc->hasNoSignedWrap() ||
              (R.getSignedMin().isSignedIntN(Width) &&
               R.getSignedMax().isSignedIntN(Width)));
    }
    auto *BO = dyn_cast<BinaryOperator>(I);
    if (!BO || (BO->getOpcode() != Instruction::Add &&
                BO->getOpcode() != Instruction::Sub &&
                BO->getOpcode() != Instruction::Mul))
      return false;
    ConstantRange A = controlRange(BO->getOperand(0));
    ConstantRange B = controlRange(BO->getOperand(1));
    if (A.isEmptySet() || B.isEmptySet())
      return false;
    if (BO->hasNoUnsignedWrap()) {
      ConstantRange::OverflowResult Overflow;
      if (BO->getOpcode() == Instruction::Add)
        Overflow = A.unsignedAddMayOverflow(B);
      else if (BO->getOpcode() == Instruction::Sub)
        Overflow = A.unsignedSubMayOverflow(B);
      else
        Overflow = A.unsignedMulMayOverflow(B);
      if (Overflow != ConstantRange::OverflowResult::NeverOverflows)
        return false;
    }
    if (BO->hasNoSignedWrap()) {
      unsigned Width = I->getType()->getIntegerBitWidth();
      APInt AMin = A.getSignedMin().sext(Width * 2);
      APInt AMax = A.getSignedMax().sext(Width * 2);
      APInt BMin = B.getSignedMin().sext(Width * 2);
      APInt BMax = B.getSignedMax().sext(Width * 2);
      APInt Min = AMin + BMin, Max = AMax + BMax;
      if (BO->getOpcode() == Instruction::Sub) {
        Min = AMin - BMax;
        Max = AMax - BMin;
      } else if (BO->getOpcode() == Instruction::Mul) {
        APInt Products[] = {AMin * BMin, AMin * BMax, AMax * BMin, AMax * BMax};
        auto Less = [](const APInt &X, const APInt &Y) { return X.slt(Y); };
        Min = *llvm::min_element(Products, Less);
        Max = *llvm::max_element(Products, Less);
      }
      if (Min.slt(APInt::getSignedMinValue(Width).sext(Width * 2)) ||
          Max.sgt(APInt::getSignedMaxValue(Width).sext(Width * 2)))
        return false;
    }
    return true;
  }

  // Strip only casts preserving the unsigned mathematical value, while each
  // surrounding arithmetic operation keeps its own native-width proof.
  Value *unsignedValue(Value *V) {
    for (unsigned Depth = 0; Depth != 8 && spend(); ++Depth) {
      auto *Cast = dyn_cast<CastInst>(V);
      if (!Cast || !Cast->getOperand(0)->getType()->isIntegerTy())
        break;
      Value *Input = Cast->getOperand(0);
      bool Exact = Cast->getOpcode() == Instruction::ZExt;
      if (Cast->getOpcode() == Instruction::SExt)
        Exact = range(Input).isAllNonNegative();
      else if (Cast->getOpcode() == Instruction::Trunc)
        Exact = range(Input).getUnsignedMax().getActiveBits() <=
                V->getType()->getIntegerBitWidth();
      if (!Exact)
        break;
      V = Input;
    }
    return V;
  }

public:
  CheckProofReason Reason = CheckProofReason::MissingRelation;
  bool budgetExhausted() const { return BudgetExhausted; }
  RangeProof(Instruction *Point, DominatorTree &DT, AssumptionCache &AC,
             ScalarEvolution *SE)
      : Point(Point), DT(DT), AC(AC), SE(SE) {
    auto *Node = DT.getNode(Point->getParent());
    for (unsigned Depth = 0; Node && Depth != 64 && spend();
         ++Depth, Node = Node->getIDom()) {
      auto *BI = dyn_cast<BranchInst>(Node->getBlock()->getTerminator());
      if (!BI || !BI->isConditional())
        continue;
      for (unsigned I = 0; I != 2; ++I)
        if (DT.dominates(BasicBlockEdge(BI->getParent(), BI->getSuccessor(I)),
                         Point->getParent()))
          condition(BI->getCondition(), I == 0);
    }
  }

  ConstantRange range(Value *V, unsigned Depth = 0) {
    unsigned Width = V->getType()->getIntegerBitWidth();
    // Constants are already exact. Following relational users from a
    // constant creates avoidable cycles and loses useful interval precision.
    if (auto *C = dyn_cast<ConstantInt>(V))
      return ConstantRange(C->getValue());
    if (!spend() || Depth == 12 || !Active.insert(V).second)
      return ConstantRange::getFull(Width);
    auto Finish = [&](ConstantRange R) {
      Active.erase(V);
      return R;
    };
    if (auto It = Ranges.find(V); It != Ranges.end())
      return Finish(It->second);
    ConstantRange R = computeConstantRange(V, false, true, &AC, Point, &DT);
    if (SE && SE->isSCEVable(V->getType()))
      R = R.intersectWith(SE->getUnsignedRange(SE->getSCEV(V)));
    for (const Relation &Rel : Relations) {
      if (!spend())
        break;
      auto Pred = Rel.Pred;
      Value *Other = Rel.RHS;
      if (Rel.RHS == V) {
        Other = Rel.LHS;
        Pred = ICmpInst::getSwappedPredicate(Pred);
      } else if (Rel.LHS != V) {
        continue;
      }
      R = R.intersectWith(
          ConstantRange::makeAllowedICmpRegion(Pred, range(Other, Depth + 1)));
    }
    if (auto *BO = dyn_cast<BinaryOperator>(V)) {
      auto A = range(BO->getOperand(0), Depth + 1);
      auto B = range(BO->getOperand(1), Depth + 1);
      R = R.intersectWith(A.binaryOp(BO->getOpcode(), B));
    } else if (auto *Cast = dyn_cast<CastInst>(V)) {
      if (Cast->getOperand(0)->getType()->isIntegerTy())
        R = R.intersectWith(range(Cast->getOperand(0), Depth + 1)
                                .castOp(Cast->getOpcode(), Width));
    }
    // SCEV can lose the interval after profile-driven peeling. Reuse the
    // independently certified native controller domain for its arithmetic.
    if (isa<PHINode>(V))
      R = R.intersectWith(controlRange(V, Depth + 1));
    Ranges.try_emplace(V, R);
    return Finish(R);
  }

  bool defined(Value *V) {
    SmallVector<Value *, 16> Pending{V}, Sources;
    DenseMap<Value *, SmallVector<Value *, 2>> Users;
    SmallPtrSet<Value *, 32> Seen, Grounded;
    while (!Pending.empty()) {
      Value *Current = Pending.pop_back_val();
      if (!Seen.insert(Current).second)
        continue;
      if (!spend() || Seen.size() > 64)
        return false;
      if (isGuaranteedNotToBeUndefOrPoison(Current, &AC, Point, &DT)) {
        Sources.push_back(Current);
        continue;
      }
      auto *I = dyn_cast<Instruction>(Current);
      if (!I || !flagsCannotPoison(I))
        return false;
      bool Supported =
          isa<PHINode, SelectInst>(I) ||
          (isa<ICmpInst>(I) && I->getOperand(0)->getType()->isIntegerTy());
      switch (I->getOpcode()) {
      case Instruction::Add:
      case Instruction::Sub:
      case Instruction::Mul:
      case Instruction::And:
      case Instruction::Or:
      case Instruction::Xor:
      case Instruction::Trunc:
      case Instruction::SExt:
      case Instruction::ZExt:
        Supported = true;
        break;
      case Instruction::LShr:
        if (auto *Amount = dyn_cast<ConstantInt>(I->getOperand(1)))
          Supported =
              Amount->getValue().ult(I->getType()->getIntegerBitWidth());
        break;
      case Instruction::URem:
        Supported =
            !range(I->getOperand(1))
                 .contains(APInt(I->getType()->getIntegerBitWidth(), 0));
        break;
      case Instruction::SRem:
        // A positive divisor excludes both division by zero and MIN / -1.
        Supported = range(I->getOperand(1)).isAllNonNegative() &&
                    !range(I->getOperand(1)).getUnsignedMin().isZero();
        break;
      default:
        break;
      }
      if (!Supported)
        return false;
      for (Value *Input : I->operands()) {
        if (!spend())
          return false;
        Users[Input].push_back(Current);
        Pending.push_back(Input);
      }
    }
    Pending = Sources;
    while (!Pending.empty()) {
      Value *Current = Pending.pop_back_val();
      if (!Grounded.insert(Current).second)
        continue;
      append_range(Pending, Users[Current]);
    }
    return Grounded.size() == Seen.size();
  }

  bool nonnegative(Value *V, unsigned Depth = 0) {
    if (!spend() || Depth == 8)
      return false;
    if (range(V).isAllNonNegative())
      return true;
    // A signed upper endpoint inherits a grounded lower endpoint's sign.
    // Cyclic relations alone cannot establish a nonnegative value.
    for (const Relation &R : Relations) {
      if (!spend())
        return false;
      auto P = R.Pred;
      Value *X = R.LHS, *Y = R.RHS;
      if (P == ICmpInst::ICMP_SGT || P == ICmpInst::ICMP_SGE) {
        std::swap(X, Y);
        P = ICmpInst::getSwappedPredicate(P);
      }
      if ((P == ICmpInst::ICMP_SLT || P == ICmpInst::ICMP_SLE) && Y == V &&
          X != V && nonnegative(X, Depth + 1))
        return true;
    }
    return false;
  }

  bool orderedOnIncomingEdges(PHINode *A, PHINode *B, ICmpInst::Predicate P) {
    BasicBlock *Join = A->getParent();
    if (Join != B->getParent() || A->getType() != B->getType() ||
        A->getNumIncomingValues() > 8)
      return false;
    const DataLayout &DL = Join->getDataLayout();
    for (unsigned I = 0; I < A->getNumIncomingValues(); ++I) {
      if (!spend())
        return false;
      BasicBlock *Pred = A->getIncomingBlock(I);
      Value *X = A->getIncomingValue(I), *Y = B->getIncomingValueForBlock(Pred);
      auto *Term = Pred->getTerminator();
      if (isImpliedByDomCondition(P, X, Y, Term, DL).value_or(false))
        continue;
      // A conditional predecessor can establish the relation on the edge
      // itself. An unconditional jump or two edges to Join imply nothing.
      auto *Br = dyn_cast<BranchInst>(Term);
      if (!Br || !Br->isConditional() ||
          Br->getSuccessor(0) == Br->getSuccessor(1) ||
          !isImpliedCondition(Br->getCondition(), P, X, Y, DL,
                              Br->getSuccessor(0) == Join)
               .value_or(false))
        return false;
    }
    return true;
  }

  bool less(Value *A, Value *B, bool Strict, unsigned Depth = 0) {
    if (!spend() || Depth == 8)
      return false;
    A = unsignedValue(A);
    B = unsignedValue(B);
    if (A == B)
      return !Strict;
    ConstantRange AR = range(A), BR = range(B);
    LLVM_DEBUG(dbgs() << "range comparison depth " << Depth << " " << *A
                      << " in " << AR << (Strict ? " < " : " <= ") << *B
                      << " in " << BR << "\n");
    if (AR.isEmptySet() || BR.isEmptySet())
      return false;
    unsigned Width = std::max(AR.getBitWidth(), BR.getBitWidth());
    APInt AMax = AR.getUnsignedMax().zextOrTrunc(Width);
    APInt BMin = BR.getUnsignedMin().zextOrTrunc(Width);
    if (Strict ? AMax.ult(BMin) : AMax.ule(BMin))
      return true;
    if (BR.isAllPositive() && isCorrectedRemainder(A, B))
      return true;
    if (auto *APhi = dyn_cast<PHINode>(A))
      if (auto *BPhi = dyn_cast<PHINode>(B))
        if (orderedOnIncomingEdges(
                APhi, BPhi, Strict ? ICmpInst::ICMP_ULT : ICmpInst::ICMP_ULE))
          return true;
    // B - 1 - I is a valid reverse index exactly when I <u B.
    Value *I;
    if ((match(A, m_c_Add(m_Specific(B), m_Not(m_Value(I)))) ||
         match(A, m_Sub(m_Add(m_Specific(B), m_AllOnes()), m_Value(I))) ||
         match(A, m_Sub(m_Sub(m_Specific(B), m_One()), m_Value(I)))) &&
        less(I, B, true, Depth + 1))
      return true;

    // floor(U * B / 2^K) < B when B > 0 and U < 2^K. Unsigned
    // modular multiplication and truncation can only reduce that quotient.
    Value *Quotient = A;
    if (auto *T = dyn_cast<TruncInst>(Quotient))
      Quotient = T->getOperand(0);
    Value *X, *Y;
    const APInt *K;
    if (!BMin.isZero() &&
        match(Quotient, m_LShr(m_Mul(m_Value(X), m_Value(Y)), m_APInt(K))) &&
        K->ult(Quotient->getType()->getIntegerBitWidth())) {
      for (auto [Factor, Limit] : {std::pair{X, Y}, std::pair{Y, X}})
        if (unsignedValue(Limit) == B &&
            range(Factor).getUnsignedMax().getActiveBits() <= K->getZExtValue())
          return true;
    }
    if (auto *PN = dyn_cast<PHINode>(A))
      if (auto Domain = unitLoopDomain(PN))
        if (unsignedValue(Domain->Limit) == B) {
          ConstantRange Limits = controlRange(Domain->Limit);
          if (!Limits.isEmptySet() &&
              Domain->Start->getValue().ult(Limits.getUnsignedMin()))
            return true;
        }
    if (SE && A->getType() == B->getType() &&
        (isa<PHINode>(A) || isa<PHINode>(B)) &&
        SE->isKnownPredicateAt(Strict ? ICmpInst::ICMP_ULT : ICmpInst::ICMP_ULE,
                               SE->getSCEV(A), SE->getSCEV(B), Point))
      return true;
    for (const Relation &R : Relations) {
      if (!spend())
        return false;
      auto P = R.Pred;
      Value *X = R.LHS, *Y = R.RHS;
      if (P == ICmpInst::ICMP_UGT || P == ICmpInst::ICMP_UGE ||
          P == ICmpInst::ICMP_SGT || P == ICmpInst::ICMP_SGE) {
        std::swap(X, Y);
        P = ICmpInst::getSwappedPredicate(P);
      }
      if (unsignedValue(Y) != B)
        continue;
      bool Ordered = P == ICmpInst::ICMP_ULT || P == ICmpInst::ICMP_ULE;
      if (P == ICmpInst::ICMP_SLT || P == ICmpInst::ICMP_SLE)
        Ordered = nonnegative(X);
      if (!Ordered)
        continue;
      X = unsignedValue(X);
      Y = unsignedValue(Y);
      bool EdgeStrict = P == ICmpInst::ICMP_ULT || P == ICmpInst::ICMP_SLT;
      if (Y == B && X == A && (!Strict || EdgeStrict))
        return true;
      if (Y == B && X != B && X != A &&
          less(A, X, Strict && !EdgeStrict, Depth + 1))
        return true;
    }
    if (auto *ACast = dyn_cast<CastInst>(A)) {
      auto *BCast = dyn_cast<CastInst>(B);
      if (BCast && ACast->getOpcode() == BCast->getOpcode() &&
          ACast->getSrcTy() == BCast->getSrcTy()) {
        Value *AX = ACast->getOperand(0), *BX = BCast->getOperand(0);
        bool Ordered = ACast->getOpcode() == Instruction::ZExt;
        if (ACast->getOpcode() == Instruction::SExt)
          Ordered =
              range(AX).isAllNonNegative() && range(BX).isAllNonNegative();
        if (ACast->getOpcode() == Instruction::Trunc) {
          unsigned Width = A->getType()->getIntegerBitWidth();
          Ordered = range(AX).getUnsignedMax().getActiveBits() <= Width &&
                    range(BX).getUnsignedMax().getActiveBits() <= Width;
        }
        if (Ordered && less(AX, BX, Strict, Depth + 1))
          return true;
      }
    }
    auto *AB = dyn_cast<BinaryOperator>(A);
    auto *BB = dyn_cast<BinaryOperator>(B);
    auto HalfInput = [](Value *V) -> Value * {
      auto *Shift = dyn_cast<BinaryOperator>(V);
      if (!Shift || Shift->getOpcode() != Instruction::LShr)
        return nullptr;
      auto *Amount = dyn_cast<ConstantInt>(Shift->getOperand(1));
      return Amount && Amount->equalsInt(1) ? Shift->getOperand(0) : nullptr;
    };
    if (auto *Sum = dyn_cast_or_null<BinaryOperator>(HalfInput(A)))
      if (Sum->getOpcode() == Instruction::Add &&
          less(Sum->getOperand(0), B, Strict, Depth + 1) &&
          less(Sum->getOperand(1), B, Strict, Depth + 1))
        // Halving a modular unsigned sum is bounded by its larger operand,
        // including when addition wraps. No nowrap flags are required.
        return true;
    if (AB && AB->getOpcode() == Instruction::Add)
      for (unsigned I = 0; I != 2; ++I) {
        Value *Start = AB->getOperand(I);
        auto *Delta =
            dyn_cast_or_null<BinaryOperator>(HalfInput(AB->getOperand(1 - I)));
        if (Delta && Delta->getOpcode() == Instruction::Sub &&
            Delta->getOperand(1) == Start &&
            less(Start, Delta->getOperand(0), false, Depth + 1) &&
            less(Delta->getOperand(0), B, Strict, Depth + 1))
          // The ordered subtraction cannot wrap, and adding half its
          // distance to the start cannot exceed the endpoint.
          return true;
      }
    if (AB && (AB->getOpcode() == Instruction::URem ||
               AB->getOpcode() == Instruction::SRem)) {
      Value *D = AB->getOperand(1);
      bool Valid =
          !range(D).contains(APInt(D->getType()->getIntegerBitWidth(), 0));
      if (AB->getOpcode() == Instruction::SRem)
        Valid &= range(AB->getOperand(0)).isAllNonNegative() &&
                 range(D).isAllNonNegative();
      if (Valid && less(D, B, false, Depth + 1))
        return true;
    }
    if (AB && AB->getOpcode() == Instruction::And)
      for (Value *Operand : AB->operands())
        if (less(Operand, B, Strict, Depth + 1))
          return true;
    if (!AB || !BB || AB->getOpcode() != BB->getOpcode() ||
        (AB->getOpcode() != Instruction::Mul &&
         AB->getOpcode() != Instruction::Add) ||
        !noUnsignedWrap(AB, Depth) || !noUnsignedWrap(BB, Depth))
      return false;
    Value *A0 = AB->getOperand(0), *A1 = AB->getOperand(1);
    Value *B0 = BB->getOperand(0), *B1 = BB->getOperand(1);
    if (!less(A0, B0, false, Depth + 1) || !less(A1, B1, false, Depth + 1))
      return false;
    if (!Strict)
      return true;
    // For products the factor on the other side of the strict comparison
    // must be positive. This includes zero as the lower square endpoint.
    auto Positive = [&](Value *V) {
      return !range(V).getUnsignedMin().isZero() ||
             less(ConstantInt::get(V->getType(), 0), V, true, Depth + 1);
    };
    return (less(A0, B0, true, Depth + 1) &&
            (AB->getOpcode() == Instruction::Add || Positive(A1))) ||
           (less(A1, B1, true, Depth + 1) &&
            (AB->getOpcode() == Instruction::Add || Positive(B0)));
  }
};
} // namespace

CheckProof llvm::jeandle::proveUnsignedLessThan(Value *Index, Value *Length,
                                                Instruction *Point,
                                                DominatorTree &DT,
                                                AssumptionCache &AC,
                                                ScalarEvolution *SE) {
  unsigned Width = Index->getType()->getIntegerBitWidth();
  if ((Width != 32 && Width != 64) || Index->getType() != Length->getType() ||
      !DT.isReachableFromEntry(Point->getParent()))
    return {CheckProofReason::Unsupported, Point, Width, Index, Length};
  if (SE && isBoundedInduction(Index, Length, Point, *SE, DT, AC))
    return {CheckProofReason::Proven, Point, Width, Index, Length};
  RangeProof Proof(Point, DT, AC, SE);
  if (!Proof.defined(Index) || !Proof.defined(Length))
    return {Proof.budgetExhausted() ? CheckProofReason::Budget
                                    : CheckProofReason::Undefined,
            Point, Width, Index, Length};
  bool Proven = Proof.less(Index, Length, true);
  if (Proof.budgetExhausted())
    return {CheckProofReason::Budget, Point, Width, Index, Length};
  return {Proven ? CheckProofReason::Proven : Proof.Reason, Point, Width, Index,
          Length};
}

bool llvm::jeandle::foldResidualCheckFacts(Function &F,
                                           FunctionAnalysisManager &FAM) {
  if (F.getInstructionCount() > 10000)
    return false;
  SmallVector<std::pair<ICmpInst *, bool>, 8> Folded;
  struct Candidate {
    ICmpInst *Cmp;
    Value *Index, *Length;
    bool Result;
  };
  SmallVector<Candidate, 16> Candidates;
  for (BasicBlock &BB : F)
    for (Instruction &I : BB) {
      auto *Cmp = dyn_cast<ICmpInst>(&I);
      if (!Cmp || Cmp->use_empty() ||
          !Cmp->getOperand(0)->getType()->isIntegerTy())
        continue;
      Value *Index = Cmp->getOperand(0), *Length = Cmp->getOperand(1);
      bool Result;
      switch (Cmp->getPredicate()) {
      case ICmpInst::ICMP_ULT:
      case ICmpInst::ICMP_UGE:
        Result = Cmp->getPredicate() == ICmpInst::ICMP_ULT;
        break;
      case ICmpInst::ICMP_UGT:
      case ICmpInst::ICMP_ULE:
        std::swap(Index, Length);
        Result = Cmp->getPredicate() == ICmpInst::ICMP_UGT;
        break;
      case ICmpInst::ICMP_EQ:
      case ICmpInst::ICMP_NE: {
        // A peeled access at index zero can simplify to length != 0.
        auto IsZero = [](Value *V) {
          auto *C = dyn_cast<ConstantInt>(V);
          return C && C->isZero();
        };
        if (IsZero(Length))
          std::swap(Index, Length);
        else if (!IsZero(Index))
          continue;
        Result = Cmp->getPredicate() == ICmpInst::ICMP_NE;
        break;
      }
      default:
        continue;
      }
      Candidates.push_back({Cmp, Index, Length, Result});
    }
  constexpr unsigned MaxQueries = 128;
  if (Candidates.size() > MaxQueries) {
    // Reserve the proof budget for comparisons feeding actual Java checks,
    // including boolean trees formed by guard widening.
    SmallPtrSet<Value *, 32> Conditions;
    collectJavaCheckConditions(F, Conditions);
    std::stable_partition(
        Candidates.begin(), Candidates.end(),
        [&](const Candidate &C) { return Conditions.contains(C.Cmp); });
    Candidates.truncate(MaxQueries);
  }
  if (Candidates.empty())
    return false;
  auto &DT = FAM.getResult<DominatorTreeAnalysis>(F);
  auto &AC = FAM.getResult<AssumptionAnalysis>(F);
  auto &SE = FAM.getResult<ScalarEvolutionAnalysis>(F);
  auto &ORE = FAM.getResult<OptimizationRemarkEmitterAnalysis>(F);
  for (auto [Cmp, Index, Length, Result] : Candidates) {
    CheckProof Proof = proveUnsignedLessThan(Index, Length, Cmp, DT, AC, &SE);
    if (Proof) {
      Folded.emplace_back(Cmp, Result);
      ORE.emit([&]() {
        return OptimizationRemark("jeandle-check-facts", "StaticRange", Cmp)
               << "proved unsigned range at native width "
               << ore::NV("Width", Proof.NativeWidth);
      });
    } else {
      ORE.emit([&]() {
        return OptimizationRemarkMissed("jeandle-check-facts", "UnknownRange",
                                        Cmp)
               << "retained range check: "
               << ore::NV("Reason", checkProofReasonName(Proof.Reason));
      });
    }
  }
  for (auto [Cmp, Result] : Folded)
    Cmp->replaceAllUsesWith(ConstantInt::get(Cmp->getType(), Result));
  return !Folded.empty();
}
