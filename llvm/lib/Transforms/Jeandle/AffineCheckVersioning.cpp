//===- AffineCheckVersioning.cpp - Affine checks --------------------------===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "llvm/Transforms/Jeandle/AffineCheckVersioning.h"
#include "LoopInduction.h"
#include "llvm/ADT/DenseSet.h"
#include "llvm/ADT/ScopeExit.h"
#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/Analysis/AssumptionCache.h"
#include "llvm/Analysis/BlockFrequencyInfo.h"
#include "llvm/Analysis/InstructionSimplify.h"
#include "llvm/Analysis/LoopInfo.h"
#include "llvm/Analysis/OptimizationRemarkEmitter.h"
#include "llvm/Analysis/ScalarEvolution.h"
#include "llvm/Analysis/ScalarEvolutionExpressions.h"
#include "llvm/Analysis/SimplifyQuery.h"
#include "llvm/Analysis/TargetTransformInfo.h"
#include "llvm/Analysis/ValueTracking.h"
#include "llvm/IR/CFG.h"
#include "llvm/IR/ConstantRange.h"
#include "llvm/IR/Dominators.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/IntrinsicInst.h"
#include "llvm/IR/Jeandle/JavaType.h"
#include "llvm/IR/Jeandle/Metadata.h"
#include "llvm/IR/Jeandle/VMCallback.h"
#include "llvm/IR/Module.h"
#include "llvm/IR/PatternMatch.h"
#include "llvm/IR/ProfDataUtils.h"
#include "llvm/IR/ValueHandle.h"
#include "llvm/Support/CommandLine.h"
#include "llvm/Support/KnownBits.h"
#include "llvm/Transforms/Jeandle/CheckFacts.h"
#include "llvm/Transforms/Jeandle/CheckOptimization.h"
#include "llvm/Transforms/Jeandle/JeandleTransformUtils.h"
#include "llvm/Transforms/Jeandle/SafepointUtils.h"
#include "llvm/Transforms/Utils/BasicBlockUtils.h"
#include "llvm/Transforms/Utils/Cloning.h"
#include "llvm/Transforms/Utils/Local.h"
#include "llvm/Transforms/Utils/LoopConstrainer.h"
#include "llvm/Transforms/Utils/LoopUtils.h"
#include "llvm/Transforms/Utils/ScalarEvolutionExpander.h"

#include <limits>

using namespace llvm;
using namespace llvm::PatternMatch;

static cl::opt<bool> EnableAffineVersioning(
    "jeandle-affine-check-versioning", cl::init(true), cl::Hidden,
    cl::desc("Version affine array checks left by standard loop transforms"));

static cl::opt<bool> WidenCheckedIndices(
    "jeandle-affine-widen-indices", cl::init(true), cl::Hidden,
    cl::desc("Widen final affine indices under the loop entry guard"));

static cl::opt<unsigned> MinVersionedTripCount(
    "jeandle-affine-min-trip-count", cl::init(10), cl::Hidden,
    cl::desc("Minimum estimated trip count for forming an affine prefix"));

namespace {

constexpr const char *VersionedMD = "llvm.loop.jeandle.check.versioned";
constexpr StringLiteral CloneCostMD = "jeandle.affine.clone.cost";
constexpr unsigned FunctionCloneBudget = 400;

struct RangeCheck {
  ICmpInst *Condition;
  Value *Index;
  const SCEV *Start;
  const SCEV *Step;
  Value *Length;
  bool SuccessOnTrue;
  int64_t Scale;
};

struct CheckCondition {
  BranchInst *Branch;
  SmallVector<Instruction *, 8> Nodes;
};

// A natural exit can bound the accessed indices without computing an
// exact number of iterations. A nonzero batch size is an additional cap.
struct AccessBounds {
  jeandle::InductionExit Control;
  unsigned BatchSize;
};

struct VersionPlan {
  Loop *L;
  PHINode *IV;
  Value *Init;
  Value *Limit;
  APInt Step;
  ICmpInst::Predicate Predicate;
  bool UsesTripCount;
  unsigned CloneCost;
  unsigned StateOperands;
  SmallVector<RangeCheck, 4> Checks;
  SmallVector<CheckCondition, 4> Conditions;
  SmallVector<BasicBlock *, 8> Exits;
  std::optional<AccessBounds> Access;

  void useTripCount(unsigned Trips) {
    assert(Trips && "expected a positive trip bound");
    Type *CountTy = Type::getInt32Ty(IV->getContext());
    Init = ConstantInt::get(CountTy, 0);
    Limit = ConstantInt::get(CountTy, Trips);
    Step = APInt(32, 1);
    Predicate = ICmpInst::ICMP_ULT;
    UsesTripCount = true;
    Access.reset();
  }

  unsigned conditionCost() const {
    unsigned Size = 0;
    for (const CheckCondition &C : Conditions)
      Size += C.Nodes.size();
    return Size;
  }

  unsigned cloneIRCost() const {
    // CloneCost includes the body and live-out PHIs. Reserve branches for
    // dedicated exits and both preheaders, plus rebuilt fast conditions.
    return CloneCost - StateOperands + 2 * Exits.size() + 2 + conditionCost();
  }
};

struct ExpandedRange {
  const RangeCheck *Check;
  Value *First;
  Value *Step;
};

bool isInclusive(ICmpInst::Predicate Pred) {
  return Pred == ICmpInst::ICMP_SLE || Pred == ICmpInst::ICMP_SGE ||
         Pred == ICmpInst::ICMP_ULE || Pred == ICmpInst::ICMP_UGE;
}

// All inputs have at most 64 bits. A trip count has at most 65 bits, and
// (trips - 1) * index step + first fits in a signed 128-bit mathematical
// domain. Use independent preheader facts to select a cheaper exact domain;
// ranges inferred from the checked loop must not justify its entry guard.
struct MathRange {
  APInt Min;
  APInt Max;

  static MathRange get(Value *V, bool Signed, const SimplifyQuery &Q) {
    ConstantRange R = computeConstantRangeIncludingKnownBits(V, Signed, Q);
    if (!Signed)
      return {R.getUnsignedMin().zext(128), R.getUnsignedMax().zext(128)};
    // KnownBits cannot express correlations between unknown sign bits, such
    // as the upper bits of a sign extension. Include sign-bit replication.
    unsigned Significant =
        ComputeMaxSignificantBits(V, Q.DL, Q.AC, Q.CxtI, Q.DT);
    return {APIntOps::smax(R.getSignedMin().sext(128),
                           APInt::getSignedMinValue(Significant).sext(128)),
            APIntOps::smin(R.getSignedMax().sext(128),
                           APInt::getSignedMaxValue(Significant).sext(128))};
  }

  MathRange operator+(const MathRange &Other) const {
    return {Min + Other.Min, Max + Other.Max};
  }

  MathRange operator*(const MathRange &Other) const {
    APInt Products[] = {Min * Other.Min, Min * Other.Max, Max * Other.Min,
                        Max * Other.Max};
    auto Less = [](const APInt &A, const APInt &B) { return A.slt(B); };
    return {*llvm::min_element(Products, Less),
            *llvm::max_element(Products, Less)};
  }
};

struct StartOffset {
  Value *Base;
  APInt Offset;
};

// Compare starts in the signed mathematical domain, rather than subtracting
// narrow SCEVs: a modular constant difference alone does not prove ordering.
StartOffset getStartOffset(Value *First, const SimplifyQuery &Q) {
  if (auto *C = dyn_cast<ConstantInt>(First))
    return {nullptr, C->getValue().sext(128)};
  auto *Add = dyn_cast<BinaryOperator>(First);
  if (Add && Add->getOpcode() == Instruction::Add) {
    Value *Base = Add->getOperand(0);
    auto *C = dyn_cast<ConstantInt>(Add->getOperand(1));
    if (!C) {
      C = dyn_cast<ConstantInt>(Base);
      Base = Add->getOperand(1);
    }
    if (C) {
      APInt Offset = C->getValue().sext(128);
      MathRange Sum = MathRange::get(Base, true, Q) + MathRange{Offset, Offset};
      unsigned Bits = First->getType()->getIntegerBitWidth();
      if (Sum.Min.sge(APInt::getSignedMinValue(Bits).sext(128)) &&
          Sum.Max.sle(APInt::getSignedMaxValue(Bits).sext(128)))
        return {Base, Offset};
    }
  }
  return {First, APInt(128, 0)};
}

struct GuardRange {
  const ExpandedRange *Min;
  const ExpandedRange *Max;
  StartOffset Low;
  APInt High;
};

SmallVector<GuardRange, 4> groupRanges(ArrayRef<ExpandedRange> Ranges,
                                       const SimplifyQuery &Q) {
  SmallVector<GuardRange, 4> Groups;
  for (const ExpandedRange &R : Ranges) {
    StartOffset Start = getStartOffset(R.First, Q);
    auto It = llvm::find_if(Groups, [&](const GuardRange &G) {
      return R.Check->Step == G.Min->Check->Step &&
             R.Check->Length == G.Min->Check->Length &&
             R.First->getType() == G.Min->First->getType() &&
             Start.Base == G.Low.Base;
    });
    if (It == Groups.end()) {
      Groups.push_back({&R, &R, Start, Start.Offset});
      continue;
    }
    if (Start.Offset.slt(It->Low.Offset)) {
      It->Min = &R;
      It->Low.Offset = Start.Offset;
    }
    if (Start.Offset.sgt(It->High)) {
      It->Max = &R;
      It->High = Start.Offset;
    }
  }
  return Groups;
}

unsigned getGuardWidth(const VersionPlan &Plan, ArrayRef<ExpandedRange> Ranges,
                       const SimplifyQuery &Q, bool &CheckMin, bool &CheckMax) {
  unsigned Bits = Plan.Step.getBitWidth();
  auto Include = [&](const APInt &V) {
    Bits = std::max(Bits, V.getSignificantBits());
  };
  auto IncludeRange = [&](const MathRange &R) {
    Include(R.Min);
    Include(R.Max);
  };
  bool Signed = !ICmpInst::isUnsigned(Plan.Predicate);
  MathRange Init = MathRange::get(Plan.Init, Signed, Q);
  MathRange Limit = MathRange::get(Plan.Limit, Signed, Q);
  // LFTR often leaves an unsigned latch below a signed positive entry
  // test. The preheader edge bounds the limit even if KnownBits does not.
  if (!Signed && Limit.Max.getActiveBits() == Plan.Step.getBitWidth() &&
      isImpliedByDomCondition(ICmpInst::ICMP_SGE, Plan.Limit,
                              ConstantInt::get(Plan.Limit->getType(), 0),
                              Q.CxtI, Q.DL) == true)
    Limit.Max = APInt::getSignedMaxValue(Plan.Step.getBitWidth()).zext(128);
  IncludeRange(Init);
  IncludeRange(Limit);
  APInt Step = Plan.Step.sext(128);
  bool Increasing = !Step.isNegative();
  APInt AbsStep = Increasing ? Step : -Step;
  Include(Step);
  Include(AbsStep);
  MathRange Distance =
      Increasing ? MathRange{Limit.Min - Init.Max, Limit.Max - Init.Min}
                 : MathRange{Init.Min - Limit.Max, Init.Max - Limit.Min};
  IncludeRange(Distance);
  APInt Zero(128, 0), One(128, 1);
  APInt NumeratorMax = APIntOps::smax(Distance.Max, Zero);
  if (Plan.Predicate != ICmpInst::ICMP_NE && !isInclusive(Plan.Predicate))
    NumeratorMax += AbsStep - One;
  Include(NumeratorMax);
  APInt TripsMax = NumeratorMax.udiv(AbsStep);
  if (isInclusive(Plan.Predicate))
    ++TripsMax;
  bool IsNE = Plan.Predicate == ICmpInst::ICMP_NE;
  if (!IsNE)
    TripsMax = APIntOps::umax(TripsMax, One);
  Include(TripsMax);
  // Even a false guard is evaluated eagerly. Include the zero-trip NE case,
  // whose last-iteration value is -1, in the arithmetic proof.
  MathRange Trips{IsNE ? Zero : One, TripsMax};
  MathRange Advance = Trips * MathRange{Step, Step};
  MathRange Next = Init + Advance;
  IncludeRange(Advance);
  IncludeRange(Next);
  unsigned IVBits = Plan.Step.getBitWidth();
  APInt Min = Signed ? APInt::getSignedMinValue(IVBits).sext(128) : Zero;
  APInt Max = Signed ? APInt::getSignedMaxValue(IVBits).sext(128)
                     : APInt::getMaxValue(IVBits).zext(128);
  CheckMin = Next.Min.slt(Min);
  CheckMax = Next.Max.sgt(Max);
  if (CheckMin)
    Include(Min);
  if (CheckMax)
    Include(Max);
  MathRange LastIteration{Trips.Min - One, Trips.Max - One};
  IncludeRange(LastIteration);
  for (const ExpandedRange &R : Ranges) {
    for (Value *V : {R.First, R.Step, R.Check->Length})
      Bits = std::max(Bits, V->getType()->getIntegerBitWidth());
    MathRange First = MathRange::get(R.First, true, Q);
    MathRange IndexStep = MathRange::get(R.Step, true, Q);
    MathRange Product = LastIteration * IndexStep;
    IncludeRange(First);
    IncludeRange(IndexStep);
    IncludeRange(Product);
    IncludeRange(First + Product);
  }
  return Bits <= 32 ? 32 : Bits <= 64 ? 64 : 128;
}

// Expansion must not turn a conditional or undefined input into an eager
// guard operand. Restrict the start to bounded, pure modular arithmetic on
// values already defined at the preheader.
bool isDefinedAt(Value *V, Instruction *At, AssumptionCache &AC,
                 DominatorTree &DT, unsigned *Budget = nullptr) {
  if (jeandle::isCheckValueDefined(V, &AC, At, &DT, Budget))
    return true;
  // ValueTracking conservatively rejects nneg extensions as poison producers.
  // A dominating Java loop-entry test can establish their non-negative input.
  auto *Ext = dyn_cast<ZExtInst>(V);
  if (!Ext || !Ext->hasNonNeg() ||
      !jeandle::isCheckValueDefined(Ext->getOperand(0), &AC, At, &DT, Budget))
    return false;
  SimplifyQuery Q(At->getModule()->getDataLayout(), &DT, &AC, Ext);
  return isKnownNonNegative(Ext->getOperand(0), Q) ||
         isImpliedByDomCondition(ICmpInst::ICMP_SGE, Ext->getOperand(0),
                                 ConstantInt::get(Ext->getSrcTy(), 0), Ext,
                                 At->getModule()->getDataLayout()) == true;
}

// Charge operands before traversing them, including repeated incoming edges.
// ValueTracking has its own recursion bound; preflight the operand graph before
// querying it so a wide PHI cannot bypass this traversal's work/memory limit.
bool takeGraphOperands(unsigned Count, unsigned &Budget) {
  if (Count > Budget) {
    Budget = 0;
    return false;
  }
  Budget -= Count;
  return true;
}

bool hasBoundedValueGraph(Value *V, unsigned &Budget) {
  SmallVector<Value *, 16> Work{V};
  SmallPtrSet<Value *, 32> Seen;
  while (!Work.empty()) {
    Value *Current = Work.pop_back_val();
    if (!Seen.insert(Current).second)
      continue;
    if (Seen.size() > 64)
      return false;
    auto *I = dyn_cast<Instruction>(Current);
    if (!I || isa<FreezeInst>(I))
      continue;
    if (auto *Load = dyn_cast<LoadInst>(I))
      if (Load->hasMetadata(LLVMContext::MD_noundef))
        continue;
    if (auto *Call = dyn_cast<CallBase>(I))
      if (Call->hasRetAttr(Attribute::NoUndef))
        continue;
    if (!takeGraphOperands(I->getNumOperands(), Budget))
      return false;
    append_range(Work, I->operand_values());
  }
  return true;
}

// Look back through the comparison and one more operation. The proof below
// already checks the operands of V. Calling impliesPoison here would start
// fresh recursive definedness queries on V and its operands for each edge.
bool consumesPoison(Value *V, Value *Cond, unsigned &Budget,
                    unsigned Depth = 0) {
  if (V == Cond)
    return true;
  auto *I = dyn_cast<Instruction>(Cond);
  if (!I || Depth == 2 || !takeGraphOperands(I->getNumOperands(), Budget))
    return false;
  return llvm::any_of(I->operands(), [&](const Use &Op) {
    return propagatesPoison(Op) &&
           consumesPoison(V, Op.get(), Budget, Depth + 1);
  });
}

// A strict signed continuation test excludes INT_MAX on the edge that
// computes the next batch's lower bound. Check the edge at the add and
// still require its operand to be defined. In i1 the bit pattern 1 is -1.
bool isGuardedIncrement(Instruction *I) {
  Value *X;
  if (I->getType()->isIntegerTy(1) ||
      !match(I, m_c_NSWAdd(m_Value(X), m_One())) || I->hasNoUnsignedWrap())
    return false;
  unsigned Bits = X->getType()->getIntegerBitWidth();
  auto *Max = ConstantInt::get(X->getContext(), APInt::getSignedMaxValue(Bits));
  return isImpliedByDomCondition(ICmpInst::ICMP_SLT, X, Max, I,
                                 I->getModule()->getDataLayout()) == true;
}

// Prove the closed graph of integer operations by induction over PHIs. Entry
// values must be defined. A flagged increment needs a proof that it cannot
// wrap or that a preceding branch already consumed it. This proves an
// existing value without speculating its computation in the guard.
bool isDefinedInvariantAt(Value *V, Instruction *At, AssumptionCache &AC,
                          DominatorTree &DT, unsigned &Budget) {
  if (!hasBoundedValueGraph(V, Budget))
    return false;
  // Unlike the unique-node graph above, recursive queries pay per path.
  unsigned QueryBudget = 512;
  using Node = std::pair<Value *, unsigned>;
  // A prior branch may have consumed a flagged value, for example the
  // first IV increment in a peeled batch. Poison would already have made
  // that branch undefined; its operands must still be proven defined below.
  bool NonPoisonAtEntry = false;
  auto *NodeAt = DT.getNode(At->getParent());
  for (unsigned Depth = 0; NodeAt && NodeAt->getIDom() && Depth < 8; ++Depth) {
    NodeAt = NodeAt->getIDom();
    auto *Br = dyn_cast<BranchInst>(NodeAt->getBlock()->getTerminator());
    if (Br && Br->isConditional() && Budget) {
      --Budget;
      if (consumesPoison(V, Br->getCondition(), QueryBudget)) {
        NonPoisonAtEntry = true;
        break;
      }
    }
  }
  SmallVector<Node, 16> Work{{V, NonPoisonAtEntry}};
  SmallDenseSet<Node, 32> Seen;
  while (!Work.empty()) {
    auto [Current, NonPoisonEdge] = Work.pop_back_val();
    if (!Seen.insert({Current, NonPoisonEdge}).second)
      continue;
    if (Seen.size() > 64)
      return false;
    auto *I = dyn_cast<Instruction>(Current);
    Instruction *Context = Current == V || !I ? At : I;
    if (isDefinedAt(Current, Context, AC, DT, &QueryBudget))
      continue;
    // Integer PHIs, arithmetic and casts cannot create undef from defined
    // operands. Keep all poison-generating annotations unless an edge proves
    // their result is non-poison; do not infer that fact from SCEV's flags.
    if (!QueryBudget || !I || !I->getType()->isIntegerTy() ||
        !isa<PHINode, BinaryOperator, CastInst, MinMaxIntrinsic>(I) ||
        (canCreateUndefOrPoison(cast<Operator>(I)) && !NonPoisonEdge &&
         !isGuardedIncrement(I)))
      return false;
    if (auto *Phi = dyn_cast<PHINode>(I)) {
      for (unsigned N = 0; N != Phi->getNumIncomingValues(); ++N) {
        Value *Incoming = Phi->getIncomingValue(N);
        auto *Br =
            dyn_cast<BranchInst>(Phi->getIncomingBlock(N)->getTerminator());
        bool NonPoison =
            Br && Br->isConditional() &&
            consumesPoison(Incoming, Br->getCondition(), QueryBudget);
        Work.emplace_back(Incoming, NonPoison);
      }
    } else if (auto *MinMax = dyn_cast<MinMaxIntrinsic>(I)) {
      Work.emplace_back(MinMax->getLHS(), false);
      Work.emplace_back(MinMax->getRHS(), false);
    } else {
      for (Value *Op : I->operand_values())
        Work.emplace_back(Op, false);
    }
  }
  return true;
}

bool isDefinedStart(const SCEV *S, Loop *L, Instruction *At,
                    AssumptionCache &AC, DominatorTree &DT) {
  SmallVector<const SCEV *, 8> Work{S};
  SmallPtrSet<const SCEV *, 16> Seen;
  unsigned Budget = 256;
  while (!Work.empty()) {
    S = Work.pop_back_val();
    if (!Seen.insert(S).second)
      continue;
    if (Seen.size() > 64)
      return false;
    if (isa<SCEVConstant>(S))
      continue;
    if (auto *U = dyn_cast<SCEVUnknown>(S)) {
      Value *V = U->getValue();
      if (!L->isLoopInvariant(V) ||
          !isDefinedInvariantAt(V, At, AC, DT, Budget))
        return false;
    } else if (auto *C = dyn_cast<SCEVCastExpr>(S)) {
      Work.push_back(C->getOperand());
    } else if (isa<SCEVAddExpr, SCEVMulExpr>(S)) {
      auto *Expr = cast<SCEVNAryExpr>(S);
      if (!takeGraphOperands(Expr->getNumOperands(), Budget))
        return false;
      append_range(Work, Expr->operands());
    } else {
      return false;
    }
  }
  return true;
}

// Keep enclosing-loop recurrences tied to an existing SSA value. Expanding
// their mathematical recurrence can otherwise change modular arithmetic or
// evaluate a computation that is not defined at the inner loop's entry.
class DefinedStartRewriter : public SCEVRewriteVisitor<DefinedStartRewriter> {
  DenseMap<const SCEV *, Value *> Available;
  SmallPtrSet<const SCEV *, 16> Seen;
  Loop *L;
  bool Valid = true;
  unsigned RewriteBudget = 256;

public:
  DefinedStartRewriter(Value *Index, Loop *L, Instruction *At,
                       ScalarEvolution &SE, AssumptionCache &AC,
                       DominatorTree &DT)
      : SCEVRewriteVisitor(SE), L(L) {
    if (!L->getParentLoop())
      return;
    SmallVector<Value *, 16> Work{Index};
    SmallPtrSet<Value *, 32> Visited;
    unsigned Budget = 256;
    while (!Work.empty()) {
      Value *V = Work.pop_back_val();
      if (!Visited.insert(V).second)
        continue;
      if (Visited.size() > 64) {
        Valid = false;
        return;
      }
      if (!V->getType()->isIntegerTy())
        continue;
      auto *I = dyn_cast<Instruction>(V);
      if (I && !takeGraphOperands(I->getNumOperands(), Budget)) {
        Valid = false;
        return;
      }
      if (L->isLoopInvariant(V) && (!I || DT.dominates(I, At)) &&
          isDefinedInvariantAt(V, At, AC, DT, Budget)) {
        const SCEV *Expr = SE.getSCEV(V);
        // Unknowns already name an existing SSA value. isDefinedStart
        // checks it directly, including cyclic batch bounds.
        if (isa<SCEVUnknown>(Expr))
          continue;
        Available.try_emplace(Expr, V);
      }
      if (I)
        for (Value *Op : I->operands())
          Work.push_back(Op);
    }
  }

  const SCEV *visit(const SCEV *S) {
    if (!Valid)
      return S;
    // Reuse the already evaluated, defined outer value even if its SCEV is
    // a sum of a recurrence and an offset after peeling.
    if (!isa<SCEVConstant, SCEVUnknown>(S))
      if (auto It = Available.find(S); It != Available.end())
        return SE.getUnknown(It->second);
    if (Seen.insert(S).second) {
      unsigned Operands = isa<SCEVCastExpr>(S) ? 1 : 0;
      if (auto *Expr = dyn_cast<SCEVNAryExpr>(S))
        Operands = Expr->getNumOperands();
      if (Seen.size() > 64 || !takeGraphOperands(Operands, RewriteBudget)) {
        Valid = false;
        return S;
      }
    }
    // Limit recursive rewriting to the same pure expressions accepted by
    // isDefinedStart. In particular, do not speculate divisions or min/max.
    if (!isa<SCEVConstant, SCEVUnknown, SCEVCastExpr, SCEVAddExpr, SCEVMulExpr,
             SCEVAddRecExpr>(S)) {
      Valid = false;
      return S;
    }
    return SCEVRewriteVisitor::visit(S);
  }

  const SCEV *visitAddRecExpr(const SCEVAddRecExpr *AR) {
    auto It = Available.find(AR);
    if (AR->getLoop() == L || !AR->getLoop()->contains(L) ||
        !SE.isLoopInvariant(AR, L) || It == Available.end()) {
      Valid = false;
      return AR;
    }
    return SE.getUnknown(It->second);
  }

  bool isValid() const { return Valid; }
};

Value *getLength(Value *V, Loop *L, DominatorTree &DT, AssumptionCache &AC,
                 Instruction *At) {
  // Widened compares can keep their extension inside the loop even when the
  // Java length itself is invariant. A nonnegative source has the same value
  // under either extension, including nneg zext.
  if (auto *Ext = dyn_cast<CastInst>(V))
    if (Ext->getOpcode() == Instruction::ZExt ||
        Ext->getOpcode() == Instruction::SExt)
      V = Ext->getOperand(0);
  if (!V->getType()->isIntegerTy() || V->getType()->getIntegerBitWidth() > 64 ||
      !L->isLoopInvariant(V) || !isDefinedAt(V, At, AC, DT))
    return nullptr;
  if (auto *I = dyn_cast<Instruction>(V))
    if (!DT.dominates(I, At))
      return nullptr;
  SimplifyQuery Q(At->getModule()->getDataLayout(), &DT, &AC, At);
  if (!isKnownNonNegative(V, Q))
    return nullptr;
  // Java array lengths fit in a nonnegative int. This also keeps the
  // mathematical index endpoints within the signed range of their IR type.
  if (V->getType()->getIntegerBitWidth() > 32 &&
      computeKnownBits(V, Q).countMaxActiveBits() > 31)
    return nullptr;
  return V;
}

void emitMissed(OptimizationRemarkEmitter &ORE, Loop *L, const char *Name,
                StringRef Message) {
  ORE.emit([&]() {
    return OptimizationRemarkMissed("jeandle-affine-check-versioning", Name,
                                    L->getHeader()->getTerminator())
           << Message;
  });
}

// In a nonempty [0, end) loop the final controller value is end - 1.
// Proving the entire controller range below a Java length therefore also
// bounds (iv + end) >>> 1. The fast guard implies end <= INT_MAX, so the
// unsigned sum fits i32. Signed overflow and exact shifts are not implied.
static bool isControllerMidpoint(Value *V, const VersionPlan &Plan,
                                 ScalarEvolution &SE) {
  if (!V->getType()->isIntegerTy(32) || !match(Plan.Init, m_Zero()) ||
      Plan.Access || Plan.UsesTripCount || !Plan.Step.isOne() ||
      (Plan.Predicate != ICmpInst::ICMP_ULT &&
       Plan.Predicate != ICmpInst::ICMP_SLT) ||
      !match(V, m_LShr(m_c_Add(m_Specific(Plan.IV), m_Specific(Plan.Limit)),
                       m_One())))
    return false;
  auto *Shift = cast<BinaryOperator>(V);
  auto *Sum = cast<BinaryOperator>(Shift->getOperand(0));
  return !Shift->isExact() && !Sum->hasNoSignedWrap() &&
         SE.isLoopEntryGuardedByCond(Plan.L, Plan.Predicate,
                                     SE.getSCEV(Plan.Init),
                                     SE.getSCEV(Plan.Limit));
}

// The two recurrences are modular i32 expressions. A constant ratio of
// their steps is enough to reconstruct the final index from its modular
// start and the signed change in the controller, even for a wrapped offset.
std::optional<int64_t> getIndexScale(const SCEVAddRecExpr *Index,
                                     const AccessBounds &Bounds,
                                     ScalarEvolution &SE) {
  if (!Index->getType()->isIntegerTy(32))
    return std::nullopt;
  const SCEV *Step = Index->getStepRecurrence(SE);
  const auto &Control = Bounds.Control;
  const SCEV *Stride = SE.getSCEV(Control.Step.Operand);
  if (Control.Step.Subtract)
    Stride = SE.getNegativeSCEV(Stride);
  if (Step == Stride)
    return 1;
  if (auto *C = dyn_cast<SCEVConstant>(Step)) {
    if (Stride->isOne() || Stride->isAllOnesValue())
      return C->getAPInt().getSExtValue() * (Stride->isOne() ? 1 : -1);
  }
  if (auto *Product = dyn_cast<SCEVMulExpr>(Step))
    if (auto *Scale = dyn_cast<SCEVConstant>(Product->getOperand(0))) {
      if (SE.getMulExpr(Stride, Scale) == Step)
        return Scale->getAPInt().getSExtValue();
      if (SE.getMulExpr(Stride, SE.getNegativeSCEV(Scale)) == Step)
        return -Scale->getAPInt().getSExtValue();
    }
  return std::nullopt;
}

void collectRangeCheck(ICmpInst *Cmp, bool Success, Loop *L,
                       ScalarEvolution &SE, DominatorTree &DT,
                       AssumptionCache &AC, SCEVExpander &Expander,
                       VersionPlan &Plan, OptimizationRemarkEmitter &ORE) {
  auto &Checks = Plan.Checks;
  if (!Cmp->getOperand(0)->getType()->isIntegerTy() ||
      Cmp->getOperand(0)->getType()->getIntegerBitWidth() > 64)
    return;
  Instruction *At = L->getLoopPreheader()->getTerminator();
  Value *Index = Cmp->getOperand(0), *Bound = Cmp->getOperand(1);
  auto Pred = Success ? Cmp->getPredicate() : Cmp->getInversePredicate();
  if (Pred == ICmpInst::ICMP_UGT || Pred == ICmpInst::ICMP_SGT) {
    std::swap(Index, Bound);
    Pred = ICmpInst::getSwappedPredicate(Pred);
  }
  // An unsigned maximum with the starting IV preserves the first failing
  // index of a batch. Proving the stronger original bound suffices even if
  // the maximum itself has no known signed range.
  Value *Original;
  if (Pred == ICmpInst::ICMP_ULT && Index == Plan.IV &&
      match(Bound, m_c_UMax(m_Specific(Plan.Init), m_Value(Original))))
    Bound = Original;
  Value *Length = getLength(Bound, L, DT, AC, At);
  if (!Length || (Pred != ICmpInst::ICMP_ULT && Pred != ICmpInst::ICMP_SLT))
    return emitMissed(
        ORE, L, "Length",
        "range length is not available or the comparison is unsupported");

  // InstCombine folds (x < 2^k) && (y < 2^k) into (x | y) < 2^k.
  // Every operand must satisfy the endpoint proof before replacing this leaf.
  auto *ConstantBound = dyn_cast<ConstantInt>(Length);
  bool SplitOr = ConstantBound && ConstantBound->getValue().isPowerOf2();
  SmallVector<Value *, 8> Indices{Index};
  SmallVector<RangeCheck, 4> Ranges;
  unsigned Nodes = 0;
  while (!Indices.empty()) {
    Value *V = Indices.pop_back_val();
    if (++Nodes > 16)
      return;
    Value *X, *Y;
    if (SplitOr && match(V, m_Or(m_Value(X), m_Value(Y)))) {
      Indices.push_back(X);
      Indices.push_back(Y);
      continue;
    }
    // Record the recurrence being proved. The midpoint itself is not
    // affine and must never be rewritten by widenCheckedIndexUses.
    if (isControllerMidpoint(V, Plan, SE))
      V = Plan.IV;
    const auto *AR = dyn_cast<SCEVAddRecExpr>(SE.getSCEV(V));
    if (!AR || AR->getLoop() != L || !AR->isAffine())
      return emitMissed(ORE, L, "NonAffine",
                        "index is not an affine recurrence in this loop");
    DefinedStartRewriter Rewriter(V, L, At, SE, AC, DT);
    const SCEV *Start = Rewriter.visit(AR->getStart());
    const SCEV *Step = Rewriter.visit(AR->getStepRecurrence(SE));
    if (!Rewriter.isValid() || !isDefinedStart(Start, L, At, AC, DT) ||
        !isDefinedStart(Step, L, At, AC, DT) ||
        !Expander.isSafeToExpandAt(Start, At) ||
        !Expander.isSafeToExpandAt(Step, At))
      return emitMissed(
          ORE, L, "UnsafeStart",
          "index start or step cannot be safely expanded at loop entry");
    int64_t Scale = 0;
    if (Plan.Access) {
      auto Ratio = getIndexScale(AR, *Plan.Access, SE);
      if (!Ratio && !Plan.Access->BatchSize)
        return emitMissed(ORE, L, "ControllerStep",
                          "requires a constant nonzero controller step or a "
                          "constant scale relative to the controller");
      Scale = Ratio.value_or(0);
    }
    Ranges.push_back({Cmp, V, Start, Step, Length, Success, Scale});
  }
  // Bound both entry work and the number of conditions removed per version.
  if (Checks.size() + Ranges.size() <= 8)
    append_range(Checks, Ranges);
  else
    emitMissed(ORE, L, "RangeBudget", "affine range budget exceeded");
}

void collectCondition(Value *V, bool Success, Loop *L, ScalarEvolution &SE,
                      DominatorTree &DT, AssumptionCache &AC,
                      SCEVExpander &Expander, VersionPlan &Plan,
                      CheckCondition &Condition, SmallPtrSetImpl<Value *> &Seen,
                      OptimizationRemarkEmitter &ORE) {
  if (Seen.size() == 64 || !Seen.insert(V).second)
    return;
  Value *X, *Y;
  if ((Success && match(V, m_LogicalAnd(m_Value(X), m_Value(Y)))) ||
      (!Success && match(V, m_LogicalOr(m_Value(X), m_Value(Y))))) {
    collectCondition(X, Success, L, SE, DT, AC, Expander, Plan, Condition, Seen,
                     ORE);
    collectCondition(Y, Success, L, SE, DT, AC, Expander, Plan, Condition, Seen,
                     ORE);
    Condition.Nodes.push_back(cast<Instruction>(V));
  } else if (match(V, m_Not(m_Value(X)))) {
    collectCondition(X, !Success, L, SE, DT, AC, Expander, Plan, Condition,
                     Seen, ORE);
    Condition.Nodes.push_back(cast<Instruction>(V));
  } else if (auto *Cmp = dyn_cast<ICmpInst>(V)) {
    collectRangeCheck(Cmp, Success, L, SE, DT, AC, Expander, Plan, ORE);
  }
}

// Unlike IRCE and peeling, both affine transforms expose all cloned blocks.
// Allocate call-site entries only after their cost and legality checks succeed.
bool canCloneAffineCall(const CallBase &CB) {
  if (CB.cannotDuplicate() || CB.isConvergent() ||
      CB.hasFnAttr(Attribute::ReturnsTwice))
    return false;
  if (!CB.getAttributes().hasFnAttr(jeandle::Attribute::StatepointID))
    return true;
  const auto *VM = jeandle::getVMCallbacks();
  uint64_t ID;
  return VM && VM->GetNewStatepointID &&
         getUIntFnAttr(CB, jeandle::Attribute::StatepointID, ID) &&
         ID <= INT64_MAX;
}

void finalizeAffineClone(ArrayRef<BasicBlock *> Blocks, StringRef Suffix,
                         AssumptionCache &AC) {
  finalizeClonedLoop(Blocks, Suffix, AC);
  for (BasicBlock *BB : Blocks)
    for (Instruction &I : *BB) {
      auto *CB = dyn_cast<CallBase>(&I);
      uint64_t ID;
      if (!CB ||
          !CB->getAttributes().hasFnAttr(jeandle::Attribute::StatepointID) ||
          !getUIntFnAttr(*CB, jeandle::Attribute::StatepointID, ID))
        continue;
      const auto *VM = jeandle::getVMCallbacks();
      int64_t NewID = VM->GetNewStatepointID(static_cast<int64_t>(ID));
      if (NewID < 0)
        reportInvalidStatepointID(*CB, "AffineCheckVersioning",
                                  "GetNewStatepointID returned a negative id");
      setStatepointID(*CB, static_cast<uint64_t>(NewID));
    }
}

// For a unit step a strict current-IV test is equivalent to an inclusive
// next-IV test in the non-wrapping domain. The guard checks this domain
// even for the final update of the loop.
bool canBoundAccess(const jeandle::InductionExit &Control, Loop &L,
                    AssumptionCache &AC, DominatorTree &DT) {
  if (!Control.IV->getType()->isIntegerTy(32) ||
      !ICmpInst::isSigned(Control.Predicate))
    return false;
  if (Control.TestsCurrent) {
    auto Step = jeandle::getConstantAddStep(Control.Next, Control.IV);
    if (!Step || isInclusive(Control.Predicate) ||
        !(Control.Predicate == ICmpInst::ICMP_SLT ? Step->isOne()
                                                  : Step->isAllOnes()))
      return false;
  }
  BasicBlock *Preheader = L.getLoopPreheader();
  Instruction *At = Preheader->getTerminator();
  unsigned Budget = 256;
  for (Value *V : {Control.IV->getIncomingValueForBlock(Preheader),
                   Control.Limit, Control.Step.Operand}) {
    if (auto *I = dyn_cast<Instruction>(V))
      if (!DT.dominates(I, At))
        return false;
    if (!isDefinedInvariantAt(V, At, AC, DT, Budget))
      return false;
  }
  return true;
}

std::optional<VersionPlan> planVersion(Loop *L, ScalarEvolution &SE,
                                       DominatorTree &DT, AssumptionCache &AC,
                                       OptimizationRemarkEmitter &ORE,
                                       unsigned CloneBudget) {
  auto Miss = [&](const char *Name,
                  StringRef Message) -> std::optional<VersionPlan> {
    emitMissed(ORE, L, Name, Message);
    return std::nullopt;
  };
  if (!L->isInnermost() || !L->isLoopSimplifyForm() || !L->isLCSSAForm(DT) ||
      findOptionMDForLoop(L, VersionedMD))
    return std::nullopt;
  unsigned Size = 0, StateOperands = 0;
  for (BasicBlock *BB : L->blocks()) {
    // Strip mining may replace the latch of an IRCE pre/post loop. The
    // original marked exit still identifies a checked residual range.
    if (BB->isEHPad() || BB->hasAddressTaken() ||
        BB->getTerminator()->getMetadata("loop_constrainer.loop.clone"))
      return std::nullopt;
    for (Instruction &I : *BB) {
      if (++Size + StateOperands > 200 || isa<IndirectBrInst, CallBrInst>(I) ||
          I.getType()->isTokenTy())
        return Miss("LoopBudget",
                    "loop size or instruction shape prevents versioning");
      if (auto *CB = dyn_cast<CallBase>(&I)) {
        if (!canCloneAffineCall(*CB))
          return std::nullopt;
        // Frame-state operands are copied and remapped along with the call.
        StateOperands += CB->getNumTotalBundleOperands();
        if (StateOperands > 200 - Size)
          return Miss("LoopBudget", "loop state exceeds the clone budget");
      }
    }
  }
  BasicBlock *Latch = L->getLoopLatch();
  auto *Br = dyn_cast<BranchInst>(Latch->getTerminator());
  auto Control = Br ? jeandle::InductionExit::match(*L, *Br, L->getHeader())
                    : std::nullopt;
  if (!Control || Control->IV->getType()->getIntegerBitWidth() > 64)
    return Miss("ControllerShape",
                "unsupported induction variable or loop bounds");
  unsigned Backedge = Br->getSuccessor(0) != L->getHeader();
  BasicBlock *ExitBlock = Br->getSuccessor(!Backedge);
  if (ExitBlock->getTerminatingDeoptimizeCall())
    return std::nullopt;
  BasicBlock *Preheader = L->getLoopPreheader();
  Instruction *At = Preheader->getTerminator();
  if (!isa<BranchInst>(At))
    return std::nullopt;

  // Only the sole predecessor of the batch latch tests the natural exit
  // on every continuing iteration. A bypassable break gives no such bound.
  BranchInst *Natural = nullptr;
  unsigned BatchSize = 0;
  if (L->getParentLoop() && any_of(*ExitBlock, jeandle::isStripMinedPoll)) {
    BasicBlock *Body = Latch->getSinglePredecessor();
    auto *Exit = Body ? dyn_cast<BranchInst>(Body->getTerminator()) : nullptr;
    if (Exit)
      if (auto Bound = jeandle::InductionExit::match(*L, *Exit, Latch)) {
        BasicBlock *End = Exit->getSuccessor(Exit->getSuccessor(0) == Latch);
        unsigned Cap = SE.getSmallConstantTripCount(L, Latch);
        if (!End->getTerminatingDeoptimizeCall() && Cap && Cap <= INT32_MAX &&
            canBoundAccess(*Bound, *L, AC, DT)) {
          Natural = Exit;
          Control = Bound;
          BatchSize = Cap;
        }
      }
  }
  PHINode *IV = Control->IV;
  Value *Init = IV->getIncomingValueForBlock(Preheader);
  Value *Limit = Control->Limit;
  auto Step = jeandle::getConstantAddStep(Control->Next, IV);
  auto Pred = Control->Predicate;
  VersionPlan Plan{L,
                   IV,
                   Init,
                   Limit,
                   Step.value_or(APInt(32, 0)),
                   Pred,
                   false,
                   Size + StateOperands,
                   StateOperands,
                   {},
                   {},
                   {},
                   {}};
  unsigned FixedTrips = Control->TestsCurrent && !BatchSize
                            ? SE.getSmallConstantTripCount(L, Latch)
                            : 0;
  if (FixedTrips) {
    // InstCombine can express a fixed batch boundary in terms of the
    // current tick. SCEV accounts for the final iteration and modular wrap.
    Plan.useTripCount(FixedTrips);
  } else if (Control->TestsCurrent || !Step || BatchSize) {
    if (!BatchSize && !canBoundAccess(*Control, *L, AC, DT))
      return Miss("ControllerOperands",
                  "cannot bound this induction variable at loop entry");
    if (Control->TestsCurrent)
      Plan.Predicate = ICmpInst::getNonStrictPredicate(Pred);
    Plan.Access = AccessBounds{*Control, BatchSize};
  } else {
    bool Increasing = !Step->isNegative();
    if (Pred != ICmpInst::ICMP_NE &&
        (Increasing
             ? Pred != ICmpInst::ICMP_SLT && Pred != ICmpInst::ICMP_SLE &&
                   Pred != ICmpInst::ICMP_ULT && Pred != ICmpInst::ICMP_ULE
             : Pred != ICmpInst::ICMP_SGT && Pred != ICmpInst::ICMP_SGE &&
                   Pred != ICmpInst::ICMP_UGT && Pred != ICmpInst::ICMP_UGE))
      return std::nullopt;
    unsigned Budget = 256;
    auto Available = [&](Value *V) {
      return DT.dominates(V, At) &&
             (isDefinedAt(V, At, AC, DT) ||
              (L->getParentLoop() &&
               isDefinedInvariantAt(V, At, AC, DT, Budget)));
    };
    if (!Available(Init) || !Available(Limit))
      return Miss("ControllerOperands",
                  "loop bounds are not defined and available at entry");
  }
  SCEVExpander Expander(SE, "affine");
  for (BasicBlock *BB : L->blocks()) {
    auto *Check = dyn_cast<BranchInst>(BB->getTerminator());
    if (!Check || !Check->isConditional() || Check == Br || Check == Natural)
      continue;
    bool Success = L->contains(Check->getSuccessor(0));
    if (Success == L->contains(Check->getSuccessor(1)))
      continue;
    BasicBlock *Exit = Check->getSuccessor(Success ? 1 : 0);
    if (Exit->isEHPad() || Exit->hasAddressTaken())
      continue;
    CheckCondition Condition{Check, {}};
    SmallPtrSet<Value *, 32> Seen;
    size_t Before = Plan.Checks.size();
    collectCondition(Check->getCondition(), Success, L, SE, DT, AC, Expander,
                     Plan, Condition, Seen, ORE);
    if (Plan.Checks.size() != Before)
      Plan.Conditions.push_back(std::move(Condition));
  }
  if (Plan.Checks.empty())
    return std::nullopt;
  // A dynamic index may be unrelated to the natural exit. Keep the
  // independent full-batch proof in that case, without attributing any
  // direction or no-wrap guarantee to the natural induction variable.
  if (BatchSize &&
      any_of(Plan.Checks, [](const RangeCheck &Check) { return !Check.Scale; }))
    Plan.useTripCount(BatchSize);
  L->getUniqueExitBlocks(Plan.Exits);
  // The exits are dedicated before cloning. Each incoming value needs a
  // cloned counterpart, and each live-out may need two dedicated-exit PHIs.
  // A constant guard can still eliminate checks without using clone budget.
  for (BasicBlock *Exit : Plan.Exits)
    for (PHINode &Phi : Exit->phis()) {
      Plan.CloneCost += 2 + Phi.getNumIncomingValues();
      if (Plan.CloneCost > CloneBudget)
        return Plan;
    }
  return Plan;
}

void widenCheckedIndexUses(const VersionPlan &Plan,
                           ArrayRef<ExpandedRange> Ranges, ScalarEvolution &SE,
                           jeandle::CheckGrowthBudget &Growth,
                           unsigned ReservedIR) {
  Loop *L = Plan.L;
  // The entry guard bounds each final index, even when its intermediate
  // arithmetic wraps. Expand its wide recurrence without widening those
  // intermediate operations or changing Java/deopt uses of the narrow value.
  SCEVExpander WideIndices(SE, "affine.index");
  SCEVExpanderCleaner Cleaner(WideIndices);
  SmallVector<std::pair<CastInst *, Value *>, 4> Replacements;
  SmallPtrSet<Instruction *, 16> Widened;
  for (const RangeCheck &Check : Plan.Checks) {
    // Preserve the controller's extension so standard IndVars can widen
    // its control and address uses together, without a separate recurrence.
    if (Check.Index == Plan.IV)
      continue;

    const ExpandedRange *Range = nullptr;
    for (const ExpandedRange &R : Ranges)
      if (R.Check->Start == Check.Start && R.Check->Step == Check.Step &&
          R.Check->Length == Check.Length) {
        Range = &R;
        break;
      }
    assert(Range && "checked range must have been expanded");
    SmallVector<CastInst *, 4> Extensions;
    for (User *U : Check.Index->users())
      if (auto *Cast = dyn_cast<CastInst>(U))
        if (L->contains(Cast) && (isa<ZExtInst>(Cast) || isa<SExtInst>(Cast)) &&
            Cast->getType()->getIntegerBitWidth() <= 64 &&
            Widened.insert(Cast).second)
          Extensions.push_back(Cast);
    for (CastInst *Cast : Extensions) {
      Type *Ty = Cast->getType();
      // Pin available SSA values: deriving an outer recurrence again could
      // change a modular start that was proved using its existing value.
      auto Pinned = [&](Value *V) -> const SCEV * {
        if (auto *C = dyn_cast<ConstantInt>(V))
          return SE.getConstant(C->getValue());
        return SE.getUnknown(V);
      };
      const SCEV *Start = SE.getZeroExtendExpr(Pinned(Range->First), Ty);
      const SCEV *Step = SE.getSignExtendExpr(Pinned(Range->Step), Ty);
      const SCEV *Wide = SE.getAddRecExpr(Start, Step, L, SCEV::FlagAnyWrap);
      if (!WideIndices.isSafeToExpandAt(Wide, Cast))
        continue;
      Value *Replacement = WideIndices.expandCodeFor(Wide, Ty, Cast);
      Replacements.emplace_back(Cast, Replacement);
    }
  }
  // Widening is optional. Keep the original casts if the expanded
  // recurrences would exceed the space left by the versioned loop.
  if (!Growth.fits(ReservedIR + WideIndices.getAllInsertedInstructions().size(),
                   0))
    return;
  Cleaner.markResultUsed();
  for (auto [Cast, Replacement] : Replacements)
    Cast->replaceAllUsesWith(Replacement);

  // A unit controller starting at zero is the same mathematical recurrence
  // as its truncated array index. Only the fast copy proves every value fits
  // a nonnegative Java int. Expose that fact to InstCombine even when it
  // already folded sext(trunc(IV)) and an element scale into a shift pair.
  if (Plan.UsesTripCount || !Plan.IV->getType()->isIntegerTy(64) ||
      !match(Plan.Init, m_Zero()) || !Plan.Step.isOne())
    return;
  for (const RangeCheck &Check : Plan.Checks) {
    auto *Trunc = dyn_cast<TruncInst>(Check.Index);
    if (!Trunc || !Trunc->getType()->isIntegerTy(32) ||
        Trunc->getOperand(0) != Plan.IV || !L->contains(Trunc) ||
        !Check.Start->isZero() || !Check.Step->isOne())
      continue;
    Trunc->setHasNoUnsignedWrap(true);
    Trunc->setHasNoSignedWrap(true);
    for (User *U : Plan.IV->users()) {
      auto *Shift = dyn_cast<BinaryOperator>(U);
      if (Shift && L->contains(Shift) &&
          match(Shift, m_Shl(m_Specific(Plan.IV), m_ConstantInt<32>()))) {
        Shift->setHasNoUnsignedWrap();
        Shift->setHasNoSignedWrap();
      }
    }
    break;
  }
}

void removeProvedConditions(const VersionPlan &Plan) {
  for (const CheckCondition &Condition : Plan.Conditions) {
    DenseMap<Value *, Value *> Replacements;
    for (const RangeCheck &Check : Plan.Checks)
      Replacements[Check.Condition] =
          ConstantInt::getBool(Plan.IV->getContext(), Check.SuccessOnTrue);
    // Rebuild only the branch's boolean expression. Other uses, including
    // shared conditions and deopt operands, keep their original values.
    for (Instruction *I : Condition.Nodes) {
      if (none_of(I->operands(),
                  [&](Value *V) { return Replacements.contains(V); }))
        continue;
      Instruction *Copy = I->clone();
      Copy->setName(I->getName() + ".affine");
      for (Use &U : Copy->operands())
        if (auto It = Replacements.find(U.get()); It != Replacements.end())
          U.set(It->second);
      Copy->insertBefore(Condition.Branch->getIterator());
      Replacements[I] = Copy;
    }
    if (auto It = Replacements.find(Condition.Branch->getCondition());
        It != Replacements.end())
      Condition.Branch->setCondition(It->second);
  }
}

constexpr unsigned UnprofiledGuardTrips = 10;

// Iterations of one batch of the loop, which fits the cost model.
static unsigned batchTripCount(Loop &L) {
  return std::min<uint64_t>(jeandle::getBatchTripCountLimit(L),
                            std::numeric_limits<unsigned>::max());
}

struct GuardProfile {
  const BlockFrequencyInfo *BFI = nullptr;
  uint64_t Entries = 0;
  // Probability of leaving via a check per loop invocation, not per visit.
  BranchProbability Failure = BranchProbability::getZero();

  unsigned trips(Loop *L, ScalarEvolution &SE, unsigned Fallback) const {
    if (unsigned Exact = SE.getSmallConstantTripCount(L))
      return Exact;
    // The inner loop of a strip-mined nest runs one batch per entry. Without a
    // profile a batch has the batch limit, as the trip count of a loop with a
    // constant batch bound does.
    if (Fallback && jeandle::isMarkedStripMinedInner(*L))
      Fallback = std::max(Fallback, batchTripCount(*L));
    unsigned Trips = getLoopEstimatedTripCount(L).value_or(Fallback);
    if (Entries) {
      uint64_t Header = BFI->getBlockFreq(L->getHeader()).getFrequency();
      Trips = std::clamp<uint64_t>(divideNearest(Header, Entries), 1, UINT_MAX);
    } else if (BasicBlock *Body = L->getLoopLatch()->getSinglePredecessor();
               Body && L->isLoopExiting(Body)) {
      // A separate budget latch describes a full batch. Its sole incoming
      // edge can be much colder when the natural exit usually fires first.
      // Use that profile even if other exits have no weights for BFI.
      auto *Br = dyn_cast<BranchInst>(Body->getTerminator());
      uint64_t T, F;
      if (Br && Br->isConditional() && !hasBranchWeightOrigin(*Br) &&
          extractBranchWeights(*Br, T, F)) {
        if (Br->getSuccessor(1) == L->getLoopLatch())
          std::swap(T, F);
        if (F && T / F < Trips)
          Trips = 1 + T / F;
      }
    }
    unsigned Max = SE.getSmallConstantMaxTripCount(L);
    return Max ? std::min(Trips, Max) : Trips;
  }
};

GuardProfile getGuardProfile(const VersionPlan &Plan, DominatorTree &DT,
                             FunctionAnalysisManager &FAM) {
  Loop *L = Plan.L;
  BasicBlock *Latch = L->getLoopLatch();
  SmallVector<BasicBlock *, 4> Exiting;
  L->getExitingBlocks(Exiting);
  // Without weights for every exit, BFI can assign a heuristic probability
  // to an unprofiled handler. Keep the latch estimate in that case.
  bool Profiled = all_of(Exiting, [](BasicBlock *BB) {
    uint64_t T, F;
    auto *BI = dyn_cast<BranchInst>(BB->getTerminator());
    return BI && BI->isConditional() && extractBranchWeights(*BI, T, F) &&
           (T || F);
  });
  bool Conditional = any_of(Plan.Conditions, [&](const CheckCondition &C) {
    return !DT.dominates(C.Branch->getParent(), Latch);
  });
  GuardProfile Profile;
  if (!Profiled && !Conditional)
    return Profile;
  auto &BFI = FAM.getResult<BlockFrequencyAnalysis>(*Latch->getParent());
  Profile.BFI = &BFI;
  if (!Profiled)
    return Profile;
  Profile.Entries = BFI.getBlockFreq(L->getLoopPreheader()).getFrequency();
  if (!Profile.Entries)
    return Profile;
  // The failure edges are mutually exclusive within an invocation. Weight
  // each by how often its check executes, including conditional checks.
  for (const CheckCondition &C : Plan.Conditions) {
    uint64_t T, F;
    if (!extractBranchWeights(*C.Branch, T, F))
      continue;
    auto Exit = BranchProbability::getBranchProbability(
        L->contains(C.Branch->getSuccessor(0)) ? F : T, T + F);
    uint64_t Visits = BFI.getBlockFreq(C.Branch->getParent()).getFrequency();
    Profile.Failure += BranchProbability::getBranchProbability(
        std::min(Exit.scale(Visits), Profile.Entries), Profile.Entries);
  }
  return Profile;
}

// A checked exception handler can be a frequent exit. For a unit controller
// with indices offset + i * scale, enter an unchecked prefix even when the
// complete trip range would fail. The post loop resumes all original PHIs.
bool constrainAffinePrefix(VersionPlan &Plan, ScalarEvolution &SE,
                           DominatorTree &DT, LoopInfo &LI, AssumptionCache &AC,
                           const GuardProfile &Profile,
                           TargetTransformInfo &TTI, unsigned &CloneBudget) {
  Loop *L = Plan.L;
  if (Plan.Access || Plan.UsesTripCount ||
      !Plan.IV->getType()->isIntegerTy(32) || !match(Plan.Init, m_Zero()) ||
      !Plan.Step.isOne() ||
      (Plan.Predicate != ICmpInst::ICMP_SLT &&
       Plan.Predicate != ICmpInst::ICMP_ULT) ||
      Plan.IV->getIncomingValueForBlock(L->getLoopPreheader()) != Plan.Init ||
      !SE.isLoopEntryGuardedByCond(L, Plan.Predicate, SE.getSCEV(Plan.Init),
                                   SE.getSCEV(Plan.Limit)))
    return false;

  const SCEV *Step = Plan.Checks.front().Step;
  Value *Length = Plan.Checks.front().Length;
  // Scale-one checks are handled by IRCE. Limit this more expensive bound
  // calculation to an invariant step already available without expansion.
  if (Step->isOne() || !Step->getType()->isIntegerTy(32) ||
      !Length->getType()->isIntegerTy(32))
    return false;
  Value *Scale;
  if (auto *C = dyn_cast<SCEVConstant>(Step)) {
    if (!C->getAPInt().isStrictlyPositive())
      return false;
    Scale = C->getValue();
  } else if (auto *U = dyn_cast<SCEVUnknown>(Step))
    Scale = U->getValue();
  else
    return false;

  // A variable scale adds a runtime division to every loop invocation. Only
  // form this prefix with trip-count evidence. Full-loop versioning can still
  // price its division-free endpoint guard using the conservative estimate.
  unsigned Fallback = isa<ConstantInt>(Scale) ? UnprofiledGuardTrips : 0;
  unsigned Trips = Profile.trips(L, SE, Fallback);
  if (!Trips || Trips < MinVersionedTripCount)
    return false;

  // When the whole range normally succeeds, prefer division-free endpoint
  // guards. The prefix can additionally save checks on failing invocations.
  if (!isa<ConstantInt>(Scale) && Profile.Entries) {
    constexpr auto Kind = TargetTransformInfo::TCK_RecipThroughput;
    auto Division =
        TTI.getArithmeticInstrCost(Instruction::UDiv, Scale->getType(), Kind);
    InstructionCost ExtraSavings = 0;
    for (const CheckCondition &C : Plan.Conditions)
      ExtraSavings += TTI.getInstructionCost(C.Branch, Kind);
    for (const RangeCheck &Check : Plan.Checks)
      ExtraSavings += TTI.getInstructionCost(Check.Condition, Kind);
    ExtraSavings *= Profile.Failure.scale(Trips);
    if (!Division.isValid() || !ExtraSavings.isValid() ||
        ExtraSavings <= Division)
      return false;
  }

  unsigned MaxOffset = 0;
  for (const RangeCheck &Check : Plan.Checks) {
    auto *Start = dyn_cast<SCEVConstant>(Check.Start);
    if (Check.Step != Step || Check.Length != Length || !Start ||
        Start->getAPInt().isNegative())
      return false;
    MaxOffset = std::max(MaxOffset, unsigned(Start->getAPInt().getZExtValue()));
  }
  for (const CheckCondition &C : Plan.Conditions) {
    BasicBlock *BB = C.Branch->getParent();
    BasicBlock *Exit =
        C.Branch->getSuccessor(L->contains(C.Branch->getSuccessor(0)) ? 1 : 0);
    if (!DT.dominates(BB, L->getLoopLatch()) ||
        Exit->getTerminatingDeoptimizeCall())
      return false;
  }

  // A single unsigned check at iteration Count must fail, if the source
  // loop still has iterations. Its first failing mathematical index is at
  // most (length - 1) + scale, below 2^32 even when it crosses INT32_MAX.
  // An empty prefix starts directly at the out-of-bounds offset.
  const RangeCheck &First = Plan.Checks.front();
  BranchInst *PostCheck = nullptr;
  if (isa<ConstantInt>(Scale) && Plan.Checks.size() == 1 &&
      Plan.Conditions.size() == 1 && First.SuccessOnTrue &&
      First.Condition->getPredicate() == ICmpInst::ICMP_ULT &&
      First.Condition->getOperand(0) == First.Index &&
      First.Condition->getOperand(1) == Length &&
      Plan.Conditions.front().Branch->getCondition() == First.Condition)
    PostCheck = Plan.Conditions.front().Branch;

  // For a constant scale the length alone tells us when too few accesses
  // can succeed to amortize the prefix division and the extra loop entry.
  uint64_t MinLastIndex = MaxOffset;
  if (auto *Fixed = dyn_cast<ConstantInt>(Scale);
      Fixed && !PostCheck && MinVersionedTripCount > 1)
    MinLastIndex += uint64_t(MinVersionedTripCount - 1) * Fixed->getZExtValue();
  if (MinLastIndex >= INT32_MAX)
    return false;

  const char *Failure = nullptr;
  auto Structure = LoopStructure::parseLoopStructure(SE, *L, true, Failure);
  if (!Structure || !Structure->IndVarIncreasing ||
      Structure->LoopExitAt != Plan.Limit)
    return false;

  IRBuilder<> B(L->getLoopPreheader()->getTerminator());
  Value *Positive = B.CreateICmpSGT(Scale, B.getInt32(0));
  Value *Divisor = B.CreateSelect(Positive, Scale, B.getInt32(1));
  Value *HasPrefix = B.CreateICmpUGT(Length, B.getInt32(MinLastIndex));
  Value *Last = B.CreateSub(Length, B.getInt32(MaxOffset + 1));
  // On the selected path every index stays in [0, length), within signed
  // i32. A nonpositive scale or a short prefix takes the checked loop.
  Value *Count = B.CreateAdd(B.CreateUDiv(Last, Divisor), B.getInt32(1));
  Count =
      B.CreateSelect(B.CreateAnd(Positive, HasPrefix), Count, B.getInt32(0));
  Value *End = B.CreateBinaryIntrinsic(Intrinsic::umin, Count, Plan.Limit);
  LoopConstrainer::SubRanges Ranges;
  Ranges.HighLimit = SE.getUnknown(End);
  Loop *Post = nullptr;
  auto RecordPost = [&](Loop *NewLoop, bool) { Post = NewLoop; };
  LoopConstrainer Constrainer(*L, LI, RecordPost, *Structure, SE, DT,
                              Plan.IV->getType(), Ranges);
  // Cloning preserves instruction metadata. Identify this particular check
  // across LCSSA and dedicated-exit construction, even with shared handlers.
  const unsigned CheckID =
      B.getContext().getMDKindID("jeandle.affine.post.check");
  MDNode *Tag = nullptr;
  if (PostCheck) {
    Tag = MDNode::getDistinct(B.getContext(), {});
    PostCheck->setMetadata(CheckID, Tag);
  }
  bool Constrained = Constrainer.run();
  if (PostCheck)
    PostCheck->setMetadata(CheckID, nullptr);
  if (!Constrained) {
    RecursivelyDeleteTriviallyDeadInstructions(End);
    return false;
  }
  finalizeAffineClone(Post->getBlocks(), "postloop", AC);
  if (PostCheck) {
    for (BasicBlock *BB : Post->blocks()) {
      auto *BI = dyn_cast<BranchInst>(BB->getTerminator());
      if (BI && BI->getMetadata(CheckID) == Tag) {
        BI->setMetadata(CheckID, nullptr);
        if (BI->isConditional())
          BI->setCondition(B.getFalse());
      }
    }
  }
  removeProvedConditions(Plan);
  addStringMetadataToLoop(L, VersionedMD, 1);
  addStringMetadataToLoop(Post, VersionedMD, 1);
  CloneBudget -= Plan.CloneCost;
  return true;
}

// A post-tested loop always visits its initial IV. On the selected path
// the step has the direction of the exit and even the last update stays
// within i32. The endpoint may overestimate the distance, so the natural
// exit must remain in the loop.
Value *buildAccessGuard(const VersionPlan &Plan, ArrayRef<ExpandedRange> Ranges,
                        IRBuilder<> &B) {
  const AccessBounds &Bounds = *Plan.Access;
  const auto &Control = Bounds.Control;
  bool Increasing = Plan.Predicate == ICmpInst::ICMP_SLT ||
                    Plan.Predicate == ICmpInst::ICMP_SLE;
  Type *Ty = B.getInt64Ty();
  Value *Base = B.CreateSExt(Plan.Init, Ty);
  Value *Limit = B.CreateSExt(Plan.Limit, Ty);
  Value *Step = B.CreateSExt(Control.Step.Operand, Ty);
  if (Control.Step.Subtract)
    Step = B.CreateNeg(Step);
  Value *Guard =
      B.CreateICmp(Increasing ? ICmpInst::ICMP_SGT : ICmpInst::ICMP_SLT, Step,
                   B.getInt64(0));
  if (!isInclusive(Plan.Predicate))
    Limit = B.CreateAdd(Limit, B.getInt64(Increasing ? -1 : 1));
  if (Bounds.BatchSize) {
    Value *Advance = B.CreateMul(Step, B.getInt64(Bounds.BatchSize - 1));
    Limit =
        B.CreateBinaryIntrinsic(Increasing ? Intrinsic::smin : Intrinsic::smax,
                                Limit, B.CreateAdd(Base, Advance));
  }
  // Apply the one-visit minimum last. Even a rejected step in the wrong
  // direction then leaves both endpoints in the signed i32 domain.
  Value *Last = B.CreateBinaryIntrinsic(
      Increasing ? Intrinsic::smax : Intrinsic::smin, Base, Limit);
  Value *Next = B.CreateAdd(Last, Step);
  Value *NoWrap = Increasing ? B.CreateICmpSLE(Next, B.getInt64(INT32_MAX))
                             : B.CreateICmpSGE(Next, B.getInt64(INT32_MIN));
  Guard = B.CreateAnd(Guard, NoWrap, "affine.no_wrap");
  Value *Delta = B.CreateSub(Last, Base);
  for (const ExpandedRange &R : Ranges) {
    Value *First = B.CreateSExt(R.First, Ty);
    // A signed i32 start plus a scale of magnitude at most 2^31 times
    // a difference of two i32 values fits signed i64 on the selected path.
    Value *End =
        R.Check->Index == Plan.IV
            ? Last
            : B.CreateAdd(First,
                          B.CreateMul(Delta, B.getInt64(R.Check->Scale)));
    Value *Length = B.CreateZExtOrTrunc(R.Check->Length, Ty);
    Value *Safe = B.CreateAnd(B.CreateICmpULT(First, Length),
                              B.CreateICmpULT(End, Length), "affine.range");
    Guard = B.CreateAnd(Guard, Safe, "affine.safe");
  }
  return Guard;
}

Value *buildTripGuard(const VersionPlan &Plan, ArrayRef<ExpandedRange> Ranges,
                      IRBuilder<> &B, ScalarEvolution &SE,
                      const SimplifyQuery &Q) {
  // For an increasing unit IV stopped by equality, a strictly ordered
  // half-open interval proves both progress and every access directly.
  // The length is nonnegative, so both endpoints fit the signed domain.
  // Equal or reversed endpoints keep the original post-tested loop.
  if (Plan.Predicate == ICmpInst::ICMP_NE && Plan.Step.isOne() &&
      Ranges.size() == 1 && Ranges.front().Check->Index == Plan.IV &&
      Ranges.front().Check->Length->getType() == Plan.IV->getType()) {
    Value *Ordered = B.CreateICmpULT(Plan.Init, Plan.Limit);
    Value *Fits = B.CreateICmpULE(Plan.Limit, Ranges.front().Check->Length);
    return B.CreateAnd(Ordered, Fits, "affine.range");
  }
  Loop *L = Plan.L;
  bool CheckMin, CheckMax;
  unsigned Bits = getGuardWidth(Plan, Ranges, Q, CheckMin, CheckMax);
  IntegerType *Wide = IntegerType::get(B.getContext(), Bits);
  bool Signed = !ICmpInst::isUnsigned(Plan.Predicate);
  bool Increasing = !Plan.Step.isNegative();
  Value *Init = B.CreateIntCast(Plan.Init, Wide, Signed, "affine.init");
  Value *Limit = B.CreateIntCast(Plan.Limit, Wide, Signed, "affine.limit");
  Value *Distance =
      Increasing ? B.CreateSub(Limit, Init) : B.CreateSub(Init, Limit);
  APInt Step = Plan.Step.sextOrTrunc(Bits);
  APInt AbsStep = Increasing ? Step : -Step;
  Value *Stride = ConstantInt::get(Wide, AbsStep);
  // A dominating original entry test also proves a positive strict distance
  // (or a nonnegative inclusive distance) in the mathematical guard domain.
  // Rotated loops without that proof still require their one-trip minimum.
  bool EntryInRange =
      Plan.Predicate != ICmpInst::ICMP_NE &&
      SE.isLoopEntryGuardedByCond(L, Plan.Predicate, SE.getSCEV(Plan.Init),
                                  SE.getSCEV(Plan.Limit));
  Value *Nonnegative =
      EntryInRange
          ? Distance
          : B.CreateSelect(
                B.CreateICmpSGT(Distance, B.getIntN(Wide->getBitWidth(), 0)),
                Distance, ConstantInt::get(Wide, 0));
  Value *Guard = B.getTrue();
  Value *Trips = nullptr;
  if (Plan.Predicate == ICmpInst::ICMP_NE) {
    Guard = B.CreateAnd(B.CreateICmpSGT(Distance, ConstantInt::get(Wide, 0)),
                        B.CreateICmpEQ(B.CreateURem(Nonnegative, Stride),
                                       ConstantInt::get(Wide, 0)));
    Trips = B.CreateUDiv(Nonnegative, Stride);
  } else {
    bool Inclusive = isInclusive(Plan.Predicate);
    Value *Numerator =
        Inclusive
            ? Nonnegative
            : B.CreateAdd(Nonnegative, ConstantInt::get(Wide, AbsStep - 1));
    Trips = B.CreateUDiv(Numerator, Stride);
    if (Inclusive)
      Trips = B.CreateAdd(Trips, ConstantInt::get(Wide, 1));
    // Rotated loops execute at least one iteration even if their initial
    // value already lies beyond the latch limit.
    if (!EntryInRange)
      Trips = B.CreateSelect(B.CreateICmpEQ(Trips, ConstantInt::get(Wide, 0)),
                             ConstantInt::get(Wide, 1), Trips);
  }
  if (CheckMin || CheckMax) {
    Value *Next = B.CreateAdd(
        Init, B.CreateMul(Trips, ConstantInt::get(Wide, Step)), "affine.next");
    unsigned IVBits = Plan.Step.getBitWidth();
    if (CheckMin) {
      APInt Min = Signed ? APInt::getSignedMinValue(IVBits).sextOrTrunc(Bits)
                         : APInt(Bits, 0);
      Guard =
          B.CreateAnd(Guard, B.CreateICmpSGE(Next, ConstantInt::get(Wide, Min)),
                      "affine.no_wrap");
    }
    if (CheckMax) {
      APInt Max = Signed ? APInt::getSignedMaxValue(IVBits).sextOrTrunc(Bits)
                         : APInt::getMaxValue(IVBits).zextOrTrunc(Bits);
      Guard =
          B.CreateAnd(Guard, B.CreateICmpSLE(Next, ConstantInt::get(Wide, Max)),
                      "affine.no_wrap");
    }
  }
  Value *LastIteration = B.CreateSub(Trips, ConstantInt::get(Wide, 1));
  DenseMap<const SCEV *, Value *> Advances;
  DenseMap<Value *, Value *> Lengths;
  for (const GuardRange &G : groupRanges(Ranges, Q)) {
    const ExpandedRange &R = *G.Min;
    Value *&Advance = Advances[R.Check->Step];
    if (!Advance) {
      auto *IndexStep = dyn_cast<SCEVConstant>(R.Check->Step);
      if (EntryInRange && AbsStep.isPowerOf2() && !AbsStep.isOne() &&
          IndexStep && IndexStep->getAPInt().sext(128) == Plan.Step.sext(128)) {
        // Cancel the trip-count division against the equal power-of-two
        // index step. Rounding in the mathematical guard domain preserves
        // the exact endpoint, including non-divisible strict distances.
        bool Inclusive = isInclusive(Plan.Predicate);
        Value *Rounded =
            Increasing
                ? (Inclusive ? Distance
                             : B.CreateSub(Distance, ConstantInt::get(Wide, 1)))
                : B.CreateAdd(B.CreateSub(Limit, Init),
                              ConstantInt::get(Wide, Inclusive ? AbsStep - 1
                                                               : AbsStep));
        Advance = B.CreateAnd(Rounded, ConstantInt::get(Wide, -AbsStep),
                              "affine.advance");
      } else {
        Value *Step = B.CreateIntCast(R.Step, Wide, true, "affine.step");
        Advance = B.CreateMul(LastIteration, Step, "affine.advance");
      }
    }
    Value *First = B.CreateIntCast(R.First, Wide, true, "affine.first");
    Value *Last = B.CreateAdd(First, Advance, "affine.last");
    Value *Low = First;
    Value *High = Last;
    if (G.Min != G.Max) {
      Value *MaxFirst =
          B.CreateIntCast(G.Max->First, Wide, true, "affine.first");
      Value *MaxLast = B.CreateAdd(MaxFirst, Advance, "affine.last");
      Value *Negative = B.CreateICmpSLT(Advance, ConstantInt::get(Wide, 0));
      Low = B.CreateSelect(Negative, Last, First, "affine.min");
      High = B.CreateSelect(Negative, MaxFirst, MaxLast, "affine.max");
    }
    Value *&Length = Lengths[R.Check->Length];
    if (!Length)
      Length = B.CreateIntCast(R.Check->Length, Wide, false, "affine.length");
    // A group's smallest and largest endpoints cover every original range.
    // An ungrouped range uses its two endpoints regardless of step direction.
    Value *Safe = B.CreateAnd(B.CreateICmpULT(Low, Length),
                              B.CreateICmpULT(High, Length), "affine.range");
    Guard = B.CreateAnd(Guard, Safe, "affine.safe");
  }

  return Guard;
}

bool applyVersion(VersionPlan &Plan, ScalarEvolution &SE, DominatorTree &DT,
                  LoopInfo &LI, AssumptionCache &AC, TargetTransformInfo &TTI,
                  OptimizationRemarkEmitter &ORE, const GuardProfile &Profile,
                  jeandle::CheckGrowthBudget &Growth, unsigned &CloneBudget) {
  Loop *L = Plan.L;
  BasicBlock *CheckBB = L->getLoopPreheader();
  Instruction *At = CheckBB->getTerminator();
  SCEVExpander Expander(SE, "affine.start");
  SCEVExpanderCleaner Cleaner(Expander);
  SmallVector<ExpandedRange, 4> Ranges;
  for (const RangeCheck &Check : Plan.Checks) {
    if (any_of(Ranges, [&](const ExpandedRange &R) {
          return R.Check->Start == Check.Start && R.Check->Step == Check.Step &&
                 R.Check->Length == Check.Length;
        }))
      continue;
    Value *First =
        Expander.expandCodeFor(Check.Start, Check.Start->getType(), At);
    Value *Step = Expander.expandCodeFor(Check.Step, Check.Step->getType(), At);
    Ranges.push_back({&Check, First, Step});
  }
  // Expansion uses modular starts. Remove inferred poison flags before range
  // queries so a successful loop check cannot prove its own entry predicate.
  for (Instruction *I : Expander.getAllInsertedInstructions())
    I->dropPoisonGeneratingFlags();
  SimplifyQuery Q(At->getModule()->getDataLayout(), &DT, &AC, At);
  // Build entry arithmetic without changing the CFG. A short candidate may
  // discard both this block and all speculative SCEV expansion.
  BasicBlock *GuardBB =
      BasicBlock::Create(At->getContext(), "", CheckBB->getParent());
  auto RemoveGuard = make_scope_exit([&] {
    GuardBB->dropAllReferences();
    GuardBB->eraseFromParent();
  });
  IRBuilder<> B(GuardBB);
  Value *Guard = Plan.Access ? buildAccessGuard(Plan, Ranges, B)
                             : buildTripGuard(Plan, Ranges, B, SE, Q);
  WeakTrackingVH Result(Guard);
  for (Instruction &I : make_early_inc_range(*GuardBB))
    if (Value *V = simplifyInstruction(&I, Q)) {
      I.replaceAllUsesWith(V);
      I.eraseFromParent();
    }
  Guard = Result;
  if (auto *C = dyn_cast<ConstantInt>(Guard)) {
    // A failed proof needs no clone. A constant successful proof needs no
    // fallback, entry branch, or speculative arithmetic.
    if (C->isZero())
      return false;
    if (!Growth.fits(Plan.conditionCost(), 0))
      return false;
    removeProvedConditions(Plan);
    return true;
  }
  // Both the guard and the modular starts are speculative until this point.
  // Count all inserted instructions, including dead intermediates that a
  // later cleanup pass may remove.
  unsigned ReservedIR = Plan.cloneIRCost() + GuardBB->size() +
                        Expander.getAllInsertedInstructions().size();
  if (Plan.CloneCost > CloneBudget ||
      !Growth.fits(ReservedIR, Plan.StateOperands)) {
    emitMissed(ORE, L, "CloneBudget", "function clone budget exceeded");
    return false;
  }
  {
    unsigned TripCount = Profile.trips(L, SE, UnprofiledGuardTrips);
    constexpr auto Kind = TargetTransformInfo::TCK_RecipThroughput;
    InstructionCost EntryCost = TTI.getCFInstrCost(Instruction::Br, Kind);
    SmallPtrSet<Instruction *, 32> EntryNodes;
    SmallVector<Value *, 32> Work{Guard};
    for (Instruction *I : Expander.getAllInsertedInstructions())
      Work.push_back(I);
    while (!Work.empty()) {
      auto *I = dyn_cast<Instruction>(Work.pop_back_val());
      if (!I ||
          (I->getParent() != GuardBB && !Expander.isInsertedInstruction(I)) ||
          !EntryNodes.insert(I).second)
        continue;
      EntryCost += TTI.getInstructionCost(I, Kind);
      append_range(Work, I->operand_values());
    }
    // Count only instructions whose entire use slice is removed. Mixed
    // boolean conditions and comparisons also used by state remain charged
    // to the loop, rather than overstating the benefit of versioning.
    SmallPtrSet<Instruction *, 32> Removed;
    for (const CheckCondition &Condition : Plan.Conditions) {
      Removed.insert(Condition.Branch);
      for (Instruction *I : Condition.Nodes)
        Removed.insert(I);
    }
    bool Pruned;
    do {
      Pruned = false;
      for (Instruction *I :
           SmallVector<Instruction *, 32>(Removed.begin(), Removed.end()))
        if (!I->isTerminator() && any_of(I->users(), [&](User *U) {
              return !Removed.contains(dyn_cast<Instruction>(U));
            })) {
          Removed.erase(I);
          Pruned = true;
        }
    } while (Pruned);
    DenseMap<Value *, Value *> Replacements;
    for (const RangeCheck &Check : Plan.Checks)
      Replacements[Check.Condition] = B.getInt1(Check.SuccessOnTrue);
    InstructionCost Savings = 0;
    auto CountSaving = [&](Instruction *I) {
      uint64_t Visits = TripCount;
      const auto *BFI = Profile.BFI;
      if (Profile.Entries) {
        uint64_t Frequency = BFI->getBlockFreq(I->getParent()).getFrequency();
        // A failed endpoint guard executes the original checked loop. Apply
        // the discount before rounding so a rare failure does not cost an
        // entire iteration of a short loop.
        uint64_t Fast = Profile.Failure.getCompl().scale(Frequency);
        Visits = std::min(Visits, divideNearest(Fast, Profile.Entries));
      } else if (BFI) {
        auto Frequency = BFI->getBlockFreq(I->getParent()).getFrequency();
        auto Header = BFI->getBlockFreq(L->getHeader()).getFrequency();
        Visits = Header ? BranchProbability::getBranchProbability(
                              std::min(Frequency, Header), Header)
                              .scale(TripCount)
                        : 0;
      }
      Savings += TTI.getInstructionCost(I, Kind) * Visits;
    };
    // A mixed condition may simplify to its remaining leaf. Its branch and
    // any shared comparisons survive, but the boolean operation is saved.
    for (const CheckCondition &Condition : Plan.Conditions) {
      for (Instruction *I : Condition.Nodes) {
        if (Replacements.contains(I))
          continue;
        SmallVector<Value *, 3> Operands(I->operand_values());
        bool Replaced = false;
        for (Value *&Op : Operands)
          if (Value *Known = Replacements.lookup(Op)) {
            Op = Known;
            Replaced = true;
          }
        if (Replaced)
          if (Value *V = simplifyInstructionWithOperands(I, Operands, Q)) {
            Replacements[I] = V;
            if (Removed.contains(I))
              CountSaving(I);
          }
      }
      if (isa_and_nonnull<ConstantInt>(
              Replacements.lookup(Condition.Branch->getCondition())))
        CountSaving(Condition.Branch);
    }
    SmallPtrSet<ICmpInst *, 8> Counted;
    for (const RangeCheck &Check : Plan.Checks)
      if (Counted.insert(Check.Condition).second &&
          all_of(Check.Condition->users(), [&](User *U) {
            return Removed.contains(dyn_cast<Instruction>(U));
          }))
        CountSaving(Check.Condition);
    if (!EntryCost.isValid() || !Savings.isValid() || Savings <= 0 ||
        EntryCost > Savings) {
      emitMissed(ORE, L, "EntryCost",
                 "entry guard cost is not amortized by the estimated trip "
                 "count");
      return false;
    }
    ORE.emit([&] {
      return OptimizationRemark("jeandle-affine-check-versioning", "ShortGuard",
                                At)
             << "short affine guard entry cost "
             << ore::NV("EntryCost", EntryCost.getValue()) << " amortized over "
             << ore::NV("TripCount", TripCount)
             << " trips with estimated savings "
             << ore::NV("Savings", Savings.getValue());
    });
  }
  CloneBudget -= Plan.CloneCost;
  Cleaner.markResultUsed();
  CheckBB->splice(At->getIterator(), GuardBB);
  RemoveGuard.release();
  GuardBB->eraseFromParent();
  CheckBB->setName(L->getHeader()->getName() + ".affine.check");

  BasicBlock *FastPH = SplitBlock(CheckBB, At, &DT, &LI, nullptr,
                                  L->getHeader()->getName() + ".affine.fast");
  ValueToValueMapTy VMap;
  SmallVector<BasicBlock *, 8> SlowBlocks;
  Loop *Slow = cloneLoopWithPreheader(FastPH, CheckBB, L, VMap, ".affine.slow",
                                      &LI, &DT, SlowBlocks);
  remapInstructionsInBlocks(SlowBlocks, VMap);
  finalizeAffineClone(SlowBlocks, "slow", AC);
  for (BasicBlock *Exit : Plan.Exits)
    for (PHINode &Phi : Exit->phis()) {
      unsigned OriginalInputs = Phi.getNumIncomingValues();
      for (unsigned I = 0; I < OriginalInputs; ++I) {
        Value *V = Phi.getIncomingValue(I);
        if (Value *Mapped = VMap.lookup(V))
          V = Mapped;
        auto *From = cast<BasicBlock>(VMap[Phi.getIncomingBlock(I)]);
        Phi.addIncoming(V, From);
      }
    }
  Instruction *OldTerm = CheckBB->getTerminator();
  IRBuilder<> Entry(OldTerm);
  Entry.CreateCondBr(Guard, FastPH, Slow->getLoopPreheader());
  OldTerm->eraseFromParent();
  if (WidenCheckedIndices)
    widenCheckedIndexUses(Plan, Ranges, SE, Growth, ReservedIR);
  if (Plan.Access)
    Plan.Access->Control.Next->setHasNoSignedWrap();
  removeProvedConditions(Plan);
  addStringMetadataToLoop(L, VersionedMD, 1);
  addStringMetadataToLoop(Slow, VersionedMD, 1);
  DT.recalculate(*L->getHeader()->getParent());
  formDedicatedExitBlocks(L, &DT, &LI, nullptr, true);
  formDedicatedExitBlocks(Slow, &DT, &LI, nullptr, true);
  return true;
}

} // namespace

PreservedAnalyses AffineCheckVersioning::run(Function &F,
                                             FunctionAnalysisManager &FAM) {
  if (!EnableAffineVersioning || F.isDeclaration() ||
      F.getInstructionCount() > jeandle::CheckGrowthBudget::MaxInstructions ||
      !F.getParent()->getNamedMetadata(
          jeandle::Metadata::JavaMethodCompilation))
    return PreservedAnalyses::all();
  bool Changed = jeandle::foldResidualCheckFacts(F, FAM);
  if (Changed)
    FAM.invalidate(F, PreservedAnalyses::none());
  unsigned CloneBudget = FunctionCloneBudget;
  if (MDNode *Cost = F.getMetadata(CloneCostMD)) {
    auto *N = Cost->getNumOperands() == 1
                  ? mdconst::dyn_extract<ConstantInt>(Cost->getOperand(0))
                  : nullptr;
    CloneBudget -= N ? N->getValue().getLimitedValue(FunctionCloneBudget)
                     : FunctionCloneBudget;
  }
  unsigned InitialBudget = CloneBudget;
  for (unsigned Versions = 0; Versions != 4; ++Versions) {
    auto &LI = FAM.getResult<LoopAnalysis>(F);
    auto &DT = FAM.getResult<DominatorTreeAnalysis>(F);
    auto &SE = FAM.getResult<ScalarEvolutionAnalysis>(F);
    auto &AC = FAM.getResult<AssumptionAnalysis>(F);
    auto &ORE = FAM.getResult<OptimizationRemarkEmitterAnalysis>(F);
    auto &TTI = FAM.getResult<TargetIRAnalysis>(F);
    bool Versioned = false;
    jeandle::CheckGrowthBudget Growth(F);
    SmallVector<Loop *, 8> Loops = LI.getLoopsInPreorder();
    for (Loop *L : reverse(Loops)) {
      auto Plan = planVersion(L, SE, DT, AC, ORE, CloneBudget);
      if (!Plan)
        continue;
      // The prefix uses a fixed bound calculation and exit selector.
      // Each carried value needs a pseudo-exit PHI and may need an LCSSA PHI.
      unsigned PrefixIR = Plan->cloneIRCost() + 24 +
                          2 * llvm::range_size(L->getHeader()->phis());
      bool CanConstrain = Plan->CloneCost <= CloneBudget &&
                          Growth.fits(PrefixIR, Plan->StateOperands);
      GuardProfile Profile = getGuardProfile(*Plan, DT, FAM);
      if ((!CanConstrain ||
           !constrainAffinePrefix(*Plan, SE, DT, LI, AC, Profile, TTI,
                                  CloneBudget)) &&
          !applyVersion(*Plan, SE, DT, LI, AC, TTI, ORE, Profile, Growth,
                        CloneBudget))
        continue;
      // All loop/SCEV/MemorySSA caches must be refreshed before planning a
      // different source loop. No analysis from this iteration is read again.
      FAM.invalidate(F, PreservedAnalyses::none());
      Versioned = Changed = true;
      break;
    }
    if (!Versioned)
      break;
  }
  if (CloneBudget != InitialBudget)
    F.setMetadata(
        CloneCostMD,
        MDNode::get(F.getContext(), ConstantAsMetadata::get(ConstantInt::get(
                                        Type::getInt32Ty(F.getContext()),
                                        FunctionCloneBudget - CloneBudget))));
  return Changed ? PreservedAnalyses::none() : PreservedAnalyses::all();
}
