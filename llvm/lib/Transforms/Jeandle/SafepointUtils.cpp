//===- SafepointUtils.cpp - Jeandle safepoint utilities ------------------===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "llvm/Transforms/Jeandle/SafepointUtils.h"
#include "LoopInduction.h"
#include "llvm/ADT/STLExtras.h"
#include "llvm/ADT/SmallVector.h"
#include "llvm/Analysis/LazyValueInfo.h"
#include "llvm/Analysis/LoopInfo.h"
#include "llvm/Analysis/MemorySSA.h"
#include "llvm/Analysis/ScalarEvolution.h"
#include "llvm/Analysis/ScalarEvolutionExpressions.h"
#include "llvm/Analysis/ValueTracking.h"
#include "llvm/IR/CFG.h"
#include "llvm/IR/Dominators.h"
#include "llvm/IR/Function.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/IntrinsicInst.h"
#include "llvm/IR/Jeandle/Attributes.h"
#include "llvm/IR/Jeandle/Metadata.h"
#include "llvm/IR/Module.h"
#include "llvm/IR/PatternMatch.h"
#include "llvm/IR/ProfDataUtils.h"
#include "llvm/Support/CommandLine.h"

using namespace llvm;

static cl::opt<bool> EnableSafepointElimination(
    "jeandle-enable-safepoint-elim", cl::init(true),
    cl::desc("Master switch for Jeandle safepoint poll transformations."));

static constexpr uint64_t DefaultPollInterval = 1000;

static cl::opt<uint64_t> LoopStripMiningIter(
    "jeandle-loop-strip-mining-iter", cl::init(DefaultPollInterval),
    cl::desc("Short-loop poll-elimination budget and strip-mining batch size. "
             "0 disables fixed intervals but permits int counted loop poll "
             "elimination and long counted loop splitting."));

static cl::opt<bool> EnableInclusiveLoopVersioning(
    "jeandle-enable-inclusive-loop-versioning", cl::init(true),
    cl::desc("Clone supported runtime-risk inclusive loops behind a no-wrap "
             "guard so the safe version can be strip-mined."));

static cl::opt<uint64_t> SafepointMaxWork(
    "jeandle-safepoint-max-work", cl::Hidden, cl::init(1000000),
    cl::desc("Total safepoint analysis work per function pass invocation."));
static cl::opt<unsigned> SafepointMaxDepth(
    "jeandle-safepoint-max-depth", cl::Hidden, cl::init(64),
    cl::desc("Maximum loop depth for safepoint transformations."));

jeandle::SafepointWorkBudget::SafepointWorkBudget()
    : Remaining(SafepointMaxWork) {}

bool jeandle::SafepointWorkBudget::spend(uint64_t Work) {
  if (Exhausted || Work > Remaining) {
    Exhausted = true;
    return false;
  }
  Remaining -= Work;
  return true;
}

bool jeandle::SafepointWorkBudget::checkDepth(Loop &L) {
  unsigned Depth = 0;
  for (Loop *P = &L; P; P = P->getParentLoop()) {
    if (++Depth > SafepointMaxDepth || !spend()) {
      Exhausted = true;
      return false;
    }
  }
  return true;
}

std::optional<jeandle::SafepointClonePlan>
jeandle::planSafepointClone(Loop &L, unsigned Budget,
                            SafepointWorkBudget &Work) {
  // Reserve the preheaders and control flow for the guard or batch counter.
  // Charge variable-width instructions for their state and incoming edges.
  uint64_t Cost = 6;
  for (BasicBlock *BB : L.blocks()) {
    uint64_t BlockCost = BB->size() + 2ull * succ_size(BB);
    if (!Work.spend(BlockCost) || (Cost += BlockCost) > Budget)
      return std::nullopt;
    for (Instruction &I : *BB)
      if (isa<PHINode, CallBase>(I)) {
        if (!Work.spend(I.getNumOperands()) ||
            (Cost += I.getNumOperands()) > Budget)
          return std::nullopt;
      }
  }
  if (!L.hasDedicatedExits())
    return std::nullopt;
  SafepointClonePlan Plan;
  SmallVector<BasicBlock *, 4> Exits;
  L.getUniqueExitBlocks(Exits);
  for (BasicBlock *Exit : Exits)
    for (PHINode &Phi : Exit->phis()) {
      // Each cloned edge is already charged above. Repairing an existing
      // exit PHI adds one value per original input.
      unsigned RepairCost = Phi.getNumIncomingValues();
      if (!Work.spend(RepairCost) || (Cost += RepairCost) > Budget)
        return std::nullopt;
      for (unsigned I = 0; I != Phi.getNumIncomingValues(); ++I)
        Plan.ExitPhiIncomings.push_back(
            {&Phi, Phi.getIncomingBlock(I), Phi.getIncomingValue(I)});
    }
  Plan.Cost = Cost;
  return Plan;
}

bool jeandle::SafepointLoopAnalysis::checkLoop(Loop &L) {
  return Work.checkDepth(L) && Work.spend(L.getNumBlocks());
}

uint64_t llvm::jeandle::getLoopStripMiningIter() { return LoopStripMiningIter; }

uint64_t llvm::jeandle::getLongCountedLoopIterations(const APInt &Step) {
  if (Step.getBitWidth() != 64 || Step.isZero() || !Step.isSignedIntN(32))
    return 0;
  uint64_t Magnitude = Step.abs().getZExtValue();
  if (Magnitude >= INT32_MAX)
    return 0;
  // C2 reserves a stride and one extra unit for the final update of its
  // int-sized inner loop, and requires room for at least two iterations.
  uint64_t Iterations = (INT32_MAX - Magnitude - 1) / Magnitude;
  return Iterations >= 2 ? Iterations : 0;
}

bool llvm::jeandle::isSafepointEliminationEnabled() {
  return EnableSafepointElimination;
}

bool llvm::jeandle::isStripMiningEnabled() {
  return getLoopStripMiningIter() != 0;
}

bool llvm::jeandle::isInclusiveLoopVersioningEnabled() {
  return EnableInclusiveLoopVersioning;
}

bool llvm::jeandle::isSafepointPoll(const Instruction &I) {
  const auto *CI = dyn_cast<CallInst>(&I);
  if (!CI || CI->isIndirectCall())
    return false;
  const Function *Callee = CI->getCalledFunction();
  return Callee && Callee->getName() == "jeandle.safepoint_poll";
}

bool llvm::jeandle::isSafepoint(const Instruction &I) {
  return isSafepointPoll(I) || isGuaranteedSafepointCall(I);
}

bool llvm::jeandle::isGuaranteedSafepointCall(const Instruction &I) {
  const auto *CB = dyn_cast<CallBase>(&I);
  if (!CB || isSafepointPoll(I) ||
      CB->getOperandBundle(LLVMContext::OB_deopt) == std::nullopt ||
      CB->hasFnAttr(Attribute::NotGuaranteedSafepoint) ||
      CB->hasFnAttr("gc-leaf-function"))
    return false;
  if (const Function *Callee = CB->getCalledFunction()) {
    // A deopt bundle describes state, not whether the successful path polls.
    // In particular, llvm.experimental.guard does not service requests.
    if (Callee->isIntrinsic() &&
        Callee->getIntrinsicID() != Intrinsic::experimental_deoptimize)
      return false;
    if (Callee->hasFnAttribute(Attribute::NotGuaranteedSafepoint) ||
        Callee->hasFnAttribute("gc-leaf-function"))
      return false;
  }
  return true;
}

// A merged load can lose its instruction metadata. The module records the
// HotSpot TLS address and request bit independently of the lowered control.
static const ConstantInt *getPollBit(const LoadInst &Load) {
  using namespace PatternMatch;
  MDNode *Tag = Load.getMetadata(jeandle::Metadata::PollWord);
  const auto *Bit =
      Tag && Tag->getNumOperands() == 1
          ? mdconst::dyn_extract_or_null<ConstantInt>(Tag->getOperand(0))
          : nullptr;
  const NamedMDNode *Layout =
      Load.getModule()->getNamedMetadata(jeandle::Metadata::PollWord);
  if (!Layout)
    return Bit;
  if (Layout->getNumOperands() != 1)
    return nullptr;
  MDNode *MD = Layout->getOperand(0);
  if (MD->getNumOperands() != 2 ||
      !match(Load.getPointerOperand(), m_IntToPtr(m_ConstantInt())) ||
      mdconst::dyn_extract_or_null<Constant>(MD->getOperand(0)) !=
          Load.getPointerOperand())
    return nullptr;
  const auto *Mask =
      mdconst::dyn_extract_or_null<ConstantInt>(MD->getOperand(1));
  return !Tag || Bit == Mask ? Mask : nullptr;
}

static const LoadInst *matchPollBranch(const BasicBlock &BB,
                                       const BranchInst *Br) {
  using namespace PatternMatch;
  if (!Br || !Br->isConditional())
    return nullptr;
  Value *Bits = Br->getCondition();
  ConstantInt *Mask = nullptr;
  unsigned Slow = 0;
  if (auto *Cmp = dyn_cast<ICmpInst>(Bits)) {
    if (!Cmp->isEquality() || !match(Cmp->getOperand(1), m_Zero()) ||
        !match(Cmp->getOperand(0), m_And(m_Value(Bits), m_ConstantInt(Mask))))
      return nullptr;
    Slow = Cmp->getPredicate() == ICmpInst::ICMP_EQ;
  } else if (!match(Bits, m_Trunc(m_Value(Bits)))) {
    return nullptr;
  }
  auto *Load = dyn_cast<LoadInst>(Bits);
  if (!Load || !Load->isVolatile() || Load->getParent() != &BB ||
      Load->getPointerAddressSpace() != jeandle::TLSAddrSpace)
    return nullptr;
  const ConstantInt *Bit = getPollBit(*Load);
  if (!Bit || Bit->getType() != Load->getType() ||
      !Bit->getValue().isPowerOf2() || (Mask ? Mask != Bit : !Bit->isOne()))
    return nullptr;
  bool Serviced =
      llvm::any_of(*Br->getSuccessor(Slow), [](const Instruction &I) {
        auto *CB = dyn_cast<CallBase>(&I);
        return CB && CB->getCalledFunction() &&
               CB->getCalledFunction()->getName() == "safepoint_handler" &&
               jeandle::isGuaranteedSafepointCall(I);
      });
  return Serviced ? Load : nullptr;
}

const LoadInst *llvm::jeandle::getLoweredSafepointPoll(const BasicBlock &BB) {
  auto *Br = dyn_cast<BranchInst>(BB.getTerminator());
  if (!Br || !Br->isConditional())
    return nullptr;
  if (const auto *Load = matchPollBranch(BB, Br))
    return Load;

  // A backedge and a return may test the same load in different blocks to
  // preserve separate deopt states. Both arms must service that very load.
  auto MatchArm = [&](const BasicBlock *Arm) -> const LoadInst * {
    if (Arm->getSinglePredecessor() != &BB || Arm->size() != 1)
      return nullptr;
    return matchPollBranch(BB, dyn_cast<BranchInst>(Arm->getTerminator()));
  };
  const LoadInst *Load = MatchArm(Br->getSuccessor(0));
  return Load && Load == MatchArm(Br->getSuccessor(1)) ? Load : nullptr;
}

bool llvm::jeandle::canProveExclusiveNoWrap(const SCEVAddRecExpr *AR,
                                            const APInt &Step,
                                            const SCEV *LimitS,
                                            const Instruction *CtxI,
                                            bool Signed, bool Increasing,
                                            ScalarEvolution &SE) {
  if (Step.abs().isOne())
    return true;
  if (Signed ? AR->hasNoSignedWrap() : Increasing && AR->hasNoUnsignedWrap())
    return true;

  unsigned BW = AR->getType()->getIntegerBitWidth();
  ICmpInst::Predicate Pred;
  APInt Bound;
  if (Increasing) {
    Pred = Signed ? ICmpInst::ICMP_SLE : ICmpInst::ICMP_ULE;
    Bound = Signed ? APInt::getSignedMaxValue(BW) : APInt::getMaxValue(BW);
    Bound -= Step;
    Bound += 1;
  } else {
    if (Step.isMinSignedValue())
      return false;
    APInt AbsStep = Step.abs();
    Pred = Signed ? ICmpInst::ICMP_SGE : ICmpInst::ICMP_UGE;
    Bound = Signed ? APInt::getSignedMinValue(BW) : APInt::getMinValue(BW);
    Bound += AbsStep;
    Bound -= 1;
  }
  return SE.isKnownPredicateAt(Pred, LimitS, SE.getConstant(Bound), CtxI);
}

bool llvm::jeandle::canProveInclusiveNoWrap(const SCEVAddRecExpr *AR,
                                            const APInt &Step, Value *Limit,
                                            const SCEV *LimitS,
                                            const Instruction *CtxI,
                                            bool Signed, bool Increasing,
                                            ScalarEvolution &SE) {
  if (!isGuaranteedNotToBeUndefOrPoison(Limit))
    return false;
  if (Signed ? AR->hasNoSignedWrap() : Increasing && AR->hasNoUnsignedWrap())
    return true;

  unsigned BW = AR->getType()->getIntegerBitWidth();
  ICmpInst::Predicate Pred;
  APInt Margin;
  if (Increasing) {
    Pred = Signed ? ICmpInst::ICMP_SLT : ICmpInst::ICMP_ULT;
    Margin = Signed ? APInt::getSignedMaxValue(BW) : APInt::getMaxValue(BW);
    Margin -= Step;
    Margin += 1;
  } else {
    if (Step.isMinSignedValue())
      return false;
    APInt AbsStep = Step.abs();
    Pred = Signed ? ICmpInst::ICMP_SGT : ICmpInst::ICMP_UGT;
    Margin = Signed ? APInt::getSignedMinValue(BW) : APInt::getMinValue(BW);
    Margin += AbsStep;
    Margin -= 1;
  }
  const SCEV *MarginS = SE.getConstant(Margin);
  return SE.isKnownPredicate(Pred, LimitS, MarginS) ||
         SE.isKnownPredicateAt(Pred, LimitS, MarginS, CtxI);
}

std::optional<APInt> llvm::jeandle::getConstantAddStep(Value *V, PHINode *Phi) {
  auto *BO = dyn_cast<BinaryOperator>(V);
  if (!BO || BO->getOpcode() != Instruction::Add)
    return std::nullopt;

  Value *Other = nullptr;
  if (BO->getOperand(0) == Phi)
    Other = BO->getOperand(1);
  else if (BO->getOperand(1) == Phi)
    Other = BO->getOperand(0);
  else
    return std::nullopt;

  auto *Step = dyn_cast<ConstantInt>(Other);
  if (!Step || Step->isZero())
    return std::nullopt;
  return Step->getValue();
}

bool llvm::jeandle::isStripMinedPoll(const Instruction &I) {
  if (!isSafepointPoll(I))
    return false;
  return cast<CallInst>(&I)->hasFnAttr(jeandle::Attribute::StripMinedPoll);
}

bool llvm::jeandle::isMarkedStripMinedInner(Loop &L) {
  Loop *Outer = L.getParentLoop();
  if (!Outer)
    return false;
  BasicBlock *OuterLatch = Outer->getLoopLatch();
  if (!OuterLatch)
    return false;
  return llvm::any_of(*OuterLatch, isStripMinedPoll);
}

bool llvm::jeandle::backedgeCountProvablyLessThan(Loop &L,
                                                  uint64_t ExclusiveLimit,
                                                  ScalarEvolution &SE) {
  const SCEV *MaxBTC = SE.getSymbolicMaxBackedgeTakenCount(&L);
  if (!isa<SCEVCouldNotCompute>(MaxBTC) && MaxBTC->getType()->isIntegerTy()) {
    unsigned BW = SE.getTypeSizeInBits(MaxBTC->getType());
    if (BW < 64 && !isUIntN(BW, ExclusiveLimit))
      return true;
    const SCEV *Limit = SE.getConstant(MaxBTC->getType(), ExclusiveLimit);
    if (SE.isKnownPredicate(ICmpInst::ICMP_ULT, MaxBTC, Limit) ||
        SE.isKnownPredicateAt(ICmpInst::ICMP_ULT, MaxBTC, Limit,
                              L.getHeader()->getTerminator()) ||
        SE.isLoopEntryGuardedByCond(&L, ICmpInst::ICMP_ULT, MaxBTC, Limit))
      return true;
  }

  const auto *ConstantMax =
      dyn_cast<SCEVConstant>(SE.getConstantMaxBackedgeTakenCount(&L));
  if (!ConstantMax)
    return false;
  const APInt &Value = ConstantMax->getAPInt();
  if (Value.getBitWidth() < 64 && !isUIntN(Value.getBitWidth(), ExclusiveLimit))
    return true;
  return Value.ult(APInt(Value.getBitWidth(), ExclusiveLimit));
}

// Instruction flags establish progress only for a single update of this PHI.
static bool hasNonWrappingUpdate(PHINode &Phi, BasicBlock *Latch,
                                 const APInt &Step, bool Signed) {
  auto *BO = dyn_cast<BinaryOperator>(Phi.getIncomingValueForBlock(Latch));
  if (!BO ||
      (BO->getOpcode() != Instruction::Add &&
       BO->getOpcode() != Instruction::Sub) ||
      !(Signed ? BO->hasNoSignedWrap() : BO->hasNoUnsignedWrap()))
    return false;
  if (BO->getOpcode() == Instruction::Add)
    return (Signed || !Step.isNegative()) &&
           jeandle::getConstantAddStep(BO, &Phi) == Step;
  if (BO->getOperand(0) != &Phi)
    return false;
  auto *C = dyn_cast<ConstantInt>(BO->getOperand(1));
  return C && !C->getValue().isMinSignedValue() &&
         (Signed || !C->isNegative()) && -C->getValue() == Step;
}

static bool
isProgressFromImpl(Value *V, Value *Base, bool Signed, bool Increasing,
                   ScalarEvolution &SE, jeandle::SafepointWorkBudget &Work,
                   unsigned Depth,
                   DenseMap<std::pair<Value *, unsigned>, bool> &Cache) {
  if (!Work.spend())
    return false;
  if (V == Base)
    return true;
  if (Depth == 8)
    return false;
  auto Key = std::make_pair(V, Depth);
  auto [It, Inserted] = Cache.try_emplace(Key, false);
  if (!Inserted)
    return It->second;
  // Cache failures as well as successes: merged PHI paths can otherwise
  // repeatedly traverse the same value graph.

  bool Result = [&]() {
    if (const auto *AR = dyn_cast<SCEVAddRecExpr>(SE.getSCEV(V))) {
      const auto *Step = dyn_cast<SCEVConstant>(AR->getStepRecurrence(SE));
      if (AR->isAffine() && AR->getStart() == SE.getSCEV(Base) && Step &&
          !Step->getAPInt().isZero() &&
          Step->getAPInt().isNegative() != Increasing) {
        bool NoWrap = Signed ? AR->hasNoSignedWrap()
                             : Increasing && AR->hasNoUnsignedWrap();
        if (auto *Phi = dyn_cast<PHINode>(V)) {
          if (Phi->getParent() == AR->getLoop()->getHeader())
            if (BasicBlock *Latch = AR->getLoop()->getLoopLatch())
              NoWrap |=
                  hasNonWrappingUpdate(*Phi, Latch, Step->getAPInt(), Signed);
        }
        if (NoWrap)
          return true;
      }
    }
    if (auto *Phi = dyn_cast<PHINode>(V))
      return llvm::all_of(Phi->incoming_values(), [&](Value *Incoming) {
        return isProgressFromImpl(Incoming, Base, Signed, Increasing, SE, Work,
                                  Depth + 1, Cache);
      });
    if (auto *BO = dyn_cast<BinaryOperator>(V)) {
      if (BO->getOpcode() != Instruction::Add &&
          BO->getOpcode() != Instruction::Sub)
        return false;
      auto *C = dyn_cast<ConstantInt>(BO->getOperand(1));
      bool NoWrap = Signed ? BO->hasNoSignedWrap() : BO->hasNoUnsignedWrap();
      if (!C || !NoWrap || (!Signed && C->isNegative()))
        return false;
      bool Forward = BO->getOpcode() == Instruction::Add
                         ? C->getValue().isNegative() != Increasing
                         : BO->getOpcode() == Instruction::Sub &&
                               C->getValue().isNegative() == Increasing;
      return Forward &&
             isProgressFromImpl(BO->getOperand(0), Base, Signed, Increasing, SE,
                                Work, Depth + 1, Cache);
    }
    return false;
  }();
  Cache[Key] = Result;
  return Result;
}

static bool isProgressFrom(Value *V, Value *Base, bool Signed, bool Increasing,
                           ScalarEvolution &SE,
                           jeandle::SafepointWorkBudget &Work) {
  DenseMap<std::pair<Value *, unsigned>, bool> Cache;
  return isProgressFromImpl(V, Base, Signed, Increasing, SE, Work, 0, Cache);
}

Value *jeandle::SafepointLoopAnalysis::getWidenedBatchBase(PHINode &Start) {
  using namespace PatternMatch;
  if (!Work.spend(Start.getNumIncomingValues()))
    return nullptr;
  for (Value *V : Start.incoming_values()) {
    Value *Base;
    if (match(V, m_SExtLike(m_Value(Base))))
      return isProgressFrom(&Start, V, /*Signed=*/true, /*Increasing=*/true, SE,
                            Work)
                 ? Base
                 : nullptr;
  }
  return nullptr;
}

// The limit and the prologue must observe the same batch base. Follow
// loop-carried integer arithmetic through LCSSA PHIs, checking every seed.
// Poison propagates to the branch, whereas undef can vary between uses.
bool llvm::jeandle::hasStableBatchBase(Value *Base,
                                       jeandle::SafepointWorkBudget &Work) {
  SmallVector<Value *, 8> Pending{Base};
  SmallPtrSet<Value *, 16> Seen;
  while (!Pending.empty()) {
    Value *V = Pending.pop_back_val();
    if (!Seen.insert(V).second)
      continue;
    auto *I = dyn_cast<Instruction>(V);
    if (I &&
        (isa<PHINode, TruncInst, ZExtInst, SExtInst, SelectInst, ICmpInst>(I) ||
         I->getOpcode() == Instruction::Add ||
         I->getOpcode() == Instruction::Sub ||
         I->getOpcode() == Instruction::Xor ||
         I->getOpcode() == Instruction::And ||
         ((I->getOpcode() == Instruction::Mul ||
           I->getOpcode() == Instruction::UDiv ||
           I->getOpcode() == Instruction::LShr ||
           I->getOpcode() == Instruction::Shl) &&
          isa<ConstantInt>(I->getOperand(1))))) {
      if (!Work.spend(I->getNumOperands()))
        return false;
      append_range(Pending, I->operands());
    } else if (auto *II = dyn_cast<IntrinsicInst>(V);
               II && (isa<MinMaxIntrinsic>(II) ||
                      II->getIntrinsicID() == Intrinsic::uadd_sat ||
                      II->getIntrinsicID() == Intrinsic::usub_sat)) {
      if (!Work.spend(2))
        return false;
      Pending.push_back(II->getArgOperand(0));
      Pending.push_back(II->getArgOperand(1));
    } else if (!isGuaranteedNotToBeUndef(V)) {
      return false;
    }
  }
  return true;
}

static Value *getClampedDistanceBound(Value *Limit, Value *Start, bool Signed,
                                      bool Increasing, ScalarEvolution &SE,
                                      jeandle::SafepointWorkBudget &Work) {
  if (auto *BO = dyn_cast<BinaryOperator>(Limit)) {
    bool NoWrap = (BO->getOpcode() == Instruction::Add ||
                   BO->getOpcode() == Instruction::Sub) &&
                  (Signed ? BO->hasNoSignedWrap() : BO->hasNoUnsignedWrap());
    if (!NoWrap) {
      // base + trunc(min(limit.wide - base.wide, cap)) cannot be more
      // than cap ahead of base in signed order. A negative difference
      // reconstructs the original representable limit exactly. For a
      // positive difference, signed wrap can only lower the result.
      using namespace PatternMatch;
      if (!Signed || !Increasing || BO->getOpcode() != Instruction::Add)
        return nullptr;
      for (unsigned I : {0u, 1u}) {
        Value *Base = BO->getOperand(I), *End;
        // With a nonnegative distance, overflow of the signed limit can
        // only shorten a relational loop with a nonwrapping induction.
        Value *Chunk = BO->getOperand(1 - I);
        if (Start == Base && SE.isKnownNonNegative(SE.getSCEV(Chunk)) &&
            jeandle::hasStableBatchBase(Base, Work))
          return Chunk;
        ConstantInt *Cap = nullptr;
        if (match(Chunk, m_Trunc(m_Intrinsic<Intrinsic::smin>(
                             m_Sub(m_Value(End), m_SExt(m_Specific(Base))),
                             m_ConstantInt(Cap)))) &&
            !Cap->isNegative() &&
            SE.getSignedRange(SE.getSCEV(End)).getMinSignedBits() <=
                Base->getType()->getIntegerBitWidth() &&
            isProgressFrom(Start, Base, Signed, Increasing, SE, Work))
          return Cap;
      }
      return nullptr;
    }
    if (Increasing && BO->getOpcode() == Instruction::Add) {
      // min(start, last) + distance is at most distance ahead of start.
      using namespace PatternMatch;
      Value *Distance;
      if (!Signed &&
          match(BO, m_c_Add(m_c_UMin(m_Specific(Start), m_Value()),
                            m_Value(Distance))) &&
          jeandle::hasStableBatchBase(Start, Work))
        return Distance;
      if (isProgressFrom(Start, BO->getOperand(0), Signed, Increasing, SE,
                         Work))
        return BO->getOperand(1);
      if (isProgressFrom(Start, BO->getOperand(1), Signed, Increasing, SE,
                         Work))
        return BO->getOperand(0);
    }
    if (!Increasing && BO->getOpcode() == Instruction::Sub &&
        isProgressFrom(Start, BO->getOperand(0), Signed, Increasing, SE, Work))
      return BO->getOperand(1);
  }
  if (Signed)
    return nullptr;
  // O3 canonicalizes an unsigned select to umin and may widen both
  // the prologue IV and the comparison. The main loop starts at or past
  // the same zero-extended base, so saturation can only reduce the gap.
  using namespace PatternMatch;
  Value *Base, *Distance;
  auto *Ext = dyn_cast<ZExtInst>(Limit);
  if (Increasing && match(Ext ? Ext->getOperand(0) : Limit,
                          m_c_UMin(m_Intrinsic<Intrinsic::uadd_sat>(
                                       m_Value(Base), m_Value(Distance)),
                                   m_Value()))) {
    if (!jeandle::hasStableBatchBase(Base, Work))
      return nullptr;
    if (Ext) {
      if (match(Start, m_ZExt(m_Specific(Base))))
        return Distance;
      auto *Phi = dyn_cast<PHINode>(Start);
      if (!Phi || !Work.spend(Phi->getNumIncomingValues()))
        return nullptr;
      auto It = llvm::find_if(Phi->incoming_values(), [&](Value *V) {
        return match(V, m_ZExt(m_Specific(Base)));
      });
      if (It == Phi->incoming_values().end())
        return nullptr;
      Base = It->get();
    }
    if (isProgressFrom(Start, Base, Signed, Increasing, SE, Work))
      return Distance;
  }
  auto *Sel = dyn_cast<SelectInst>(Limit);
  if (!Sel)
    return nullptr;
  auto *Cmp = dyn_cast<ICmpInst>(Sel->getCondition());
  if (!Cmp)
    return nullptr;
  Value *Cap = Sel->getTrueValue();
  Value *Other = Sel->getFalseValue();
  auto Pred = Cmp->getPredicate();
  if (Cmp->getOperand(0) == Other && Cmp->getOperand(1) == Cap)
    Pred = CmpInst::getSwappedPredicate(Pred);
  else if (Cmp->getOperand(0) != Cap || Cmp->getOperand(1) != Other)
    return nullptr;
  if (Increasing ? (Pred != ICmpInst::ICMP_ULT && Pred != ICmpInst::ICMP_ULE)
                 : (Pred != ICmpInst::ICMP_UGT && Pred != ICmpInst::ICMP_UGE))
    return nullptr;
  auto *Sat = dyn_cast<IntrinsicInst>(Cap);
  if (!Sat ||
      Sat->getIntrinsicID() !=
          (Increasing ? Intrinsic::uadd_sat : Intrinsic::usub_sat) ||
      !isProgressFrom(Start, Sat->getArgOperand(0), Signed, Increasing, SE,
                      Work))
    return nullptr;
  return Sat->getArgOperand(1);
}

uint64_t llvm::jeandle::getBatchTripCountLimit(Loop &L) {
  if (uint64_t Interval = getLoopStripMiningIter())
    return Interval;
  int Limit = getIntLoopAttribute(&L, Metadata::LongCountedInner);
  return Limit >= 2 && Limit <= INT32_MAX - 2 ? Limit : 0;
}

// The outer IV can lose range information at a loop merge. Check the
// incoming values on the edges guarded by the outer continuation test.
bool jeandle::SafepointLoopAnalysis::batchBaseInRange(
    Value *Base, const ConstantRange &Allowed, Instruction *At,
    unsigned Depth) {
  if (Allowed.contains(SE.getSignedRange(SE.getSCEV(Base))) ||
      (LoweredLVI &&
       Allowed.contains(LoweredLVI->getConstantRange(Base, At, false))))
    return true;
  auto *Phi = dyn_cast<PHINode>(Base);
  if (!Phi || !Work.spend(Phi->getNumIncomingValues()))
    return false;
  return llvm::all_of(Phi->incoming_values(), [&](const Use &U) {
    BasicBlock *Pred = Phi->getIncomingBlock(U);
    ConstantRange Range = LoweredLVI ? LoweredLVI->getConstantRangeOnEdge(
                                           U.get(), Pred, Phi->getParent())
                                     : SE.getSignedRange(SE.getSCEV(U.get()));
    if (Allowed.contains(Range))
      return true;
    if (LoweredLVI && Depth && isa<PHINode>(U.get()) &&
        batchBaseInRange(U.get(), Allowed, Pred->getTerminator(), Depth - 1))
      return true;
    // IRCE can freeze the value passed from a pre-loop to a post-loop.
    // A freeze of poison can choose UINT_MAX. Only look through it if
    // each incoming seed is a constant or tested by the incoming branch.
    if (auto *F = dyn_cast<FreezeInst>(U.get()); LoweredLVI && F) {
      auto *Merge = dyn_cast<PHINode>(F->getOperand(0));
      if (Merge && Work.spend(Merge->getNumIncomingValues()) &&
          hasStableBatchBase(Merge, Work) &&
          llvm::all_of(Merge->incoming_values(), [&](const Use &Seed) {
            if (auto *C = dyn_cast<ConstantInt>(Seed.get()))
              return Allowed.contains(C->getValue());
            BasicBlock *From = Merge->getIncomingBlock(Seed);
            auto *Br = dyn_cast<BranchInst>(From->getTerminator());
            auto *Test = Br && Br->isConditional()
                             ? dyn_cast<ICmpInst>(Br->getCondition())
                             : nullptr;
            return Test && Test->getOperand(0) == Seed.get() &&
                   Br->getSuccessor(0) != Br->getSuccessor(1) &&
                   Allowed.contains(LoweredLVI->getConstantRangeOnEdge(
                       Seed.get(), From, Merge->getParent()));
          }))
        return true;
    }
    // Poll lowering can put a diamond between the outer continuation
    // test and the backedge. Only use a comparison on the incoming SSA
    // value whose selected edge dominates this particular predecessor.
    auto *Node = DT.getNode(Pred);
    for (unsigned Depth = 0; Node && Depth != 8;
         ++Depth, Node = Node->getIDom()) {
      if (!Work.spend())
        return false;
      BasicBlock *BB = Node->getBlock();
      auto *Br = dyn_cast<BranchInst>(BB->getTerminator());
      if (!Br || !Br->isConditional() ||
          Br->getSuccessor(0) == Br->getSuccessor(1))
        continue;
      auto *Cmp = dyn_cast<ICmpInst>(Br->getCondition());
      if (!Cmp)
        continue;
      // The main-loop exit can pass umin(end, limit) to the post-loop
      // after testing end <u limit. The minimum inherits that upper bound.
      auto Matches = [&](Value *Op) {
        using namespace PatternMatch;
        return Op == U.get() ||
               (LoweredLVI &&
                match(U.get(), m_c_UMin(m_Specific(Op), m_Value())) &&
                hasStableBatchBase(Op, Work));
      };
      bool Swap = !Matches(Cmp->getOperand(0));
      if (Swap && !Matches(Cmp->getOperand(1)))
        continue;
      auto R = SE.getSignedRange(SE.getSCEV(Cmp->getOperand(!Swap)));
      for (unsigned I : {0u, 1u}) {
        BasicBlock *To = Br->getSuccessor(I);
        if (BB == Pred ? To != Phi->getParent()
                       : !DT.dominates(BasicBlockEdge(BB, To), Pred))
          continue;
        auto P = I ? Cmp->getInversePredicate() : Cmp->getPredicate();
        auto Bound = ConstantRange::makeAllowedICmpRegion(
            Swap ? CmpInst::getSwappedPredicate(P) : P, R);
        if (Cmp->getOperand(Swap) != U.get())
          Bound = Bound.umin(ConstantRange::getFull(Bound.getBitWidth()));
        if (Allowed.contains(Bound))
          return true;
      }
    }
    return false;
  });
}

bool jeandle::SafepointLoopAnalysis::excludesBatchValue(Value *Base,
                                                        const APInt &Bad,
                                                        Instruction *At) {
  return batchBaseInRange(Base, ConstantRange(Bad).inverse(), At);
}

bool jeandle::SafepointLoopAnalysis::hasBoundedPostTestedLimit(
    Value *Base, Value *End, Instruction *At, uint64_t Budget) {
  using namespace PatternMatch;
  // A zero-based counter compares directly with the batch count. LVI
  // retains both bounds when a small clamp folds to a select.
  if (LoweredLVI && match(Base, m_Zero())) {
    ConstantRange R = LoweredLVI->getConstantRange(End, At, false);
    if (!R.isEmptySet() && !R.getUnsignedMin().isZero() &&
        R.getUnsignedMax().ule(Budget) && hasStableBatchBase(End, Work))
      return true;
  }

  // Exclude the only base for which base + 1 would wrap. Lowering can
  // drop nuw when a batch starts at the result of a preceding loop.
  Value *UnsignedCap, *First;
  if (Budget &&
      match(End, m_c_UMax(m_c_UMin(m_Intrinsic<Intrinsic::uadd_sat>(
                                       m_Specific(Base), m_Value(UnsignedCap)),
                                   m_Value()),
                          m_Value(First))) &&
      match(First, m_Add(m_Specific(Base), m_One())))
    return hasStableBatchBase(End, Work) &&
           SE.getUnsignedRangeMax(SE.getSCEV(UnsignedCap)).ule(Budget) &&
           (cast<BinaryOperator>(First)->hasNoUnsignedWrap() ||
            excludesBatchValue(
                Base, APInt::getMaxValue(Base->getType()->getIntegerBitWidth()),
                At));

  // A zero-extended batch end can lose nuw when its entry test moves
  // to the previous latch. Prove the positive distance in the source
  // width before distributing the extension over the addition.
  Value *Start;
  const APInt *Stop, *Cap;
  if (match(Base, m_ZExt(m_Value(Start))) &&
      match(End,
            m_ZExt(m_c_Add(m_Specific(Start),
                           m_c_UMin(m_Sub(m_APInt(Stop), m_Specific(Start)),
                                    m_APInt(Cap))))) &&
      !Stop->isZero() && !Cap->isZero() && Cap->ule(Budget) &&
      hasStableBatchBase(Start, Work) &&
      batchBaseInRange(
          Start, ConstantRange::makeExactICmpRegion(ICmpInst::ICMP_ULT, *Stop),
          At))
    return true;

  // For a fixed base below signed max, smax(base + chunk, base + 1) is
  // strictly ahead of base. If the first sum wraps in signed order, the
  // maximum selects base + 1, so the distance is either chunk or one.
  Value *Chunk;
  if (!Budget || !match(End, m_c_SMax(m_c_Add(m_Specific(Base), m_Value(Chunk)),
                                      m_c_Add(m_Specific(Base), m_One()))))
    return false;
  unsigned Bits = Base->getType()->getIntegerBitWidth();
  return hasStableBatchBase(End, Work) &&
         SE.getUnsignedRangeMax(SE.getSCEV(Chunk)).ule(Budget) &&
         excludesBatchValue(Base, APInt::getSignedMaxValue(Bits), At);
}

// After peeling K iterations the post-tested recurrence starts at base+K.
// Its first guard proves chunk > 1, since a signed overflow of base+chunk
// would put the sum below the nonwrapping base+1. Each peeled exit must
// then exclude the next possible distance, including a saturated last lane.
static bool hasPeeledBatchLimit(Loop &L, Value *Start, Value *Limit,
                                uint64_t Budget,
                                jeandle::SafepointWorkBudget &Work) {
  using namespace PatternMatch;
  Value *Base, *End, *First, *Chunk, *Distance;
  const APInt *Peeled, *Cap;
  if (!Start->getType()->isIntegerTy(32) ||
      !match(Start, m_NSWAdd(m_Value(Base), m_APInt(Peeled))) ||
      !Peeled->isStrictlyPositive() ||
      !match(Limit, m_SMax(m_Value(End), m_Value(First))) ||
      !match(First, m_Add(m_Specific(Base), m_One())) ||
      !match(End, m_Add(m_Specific(Base), m_Value(Chunk))) ||
      !match(Chunk, m_Trunc(m_UMin(m_SMax(m_Value(Distance), m_Zero()),
                                   m_APInt(Cap)))) ||
      Cap->ugt(Budget) || Cap->ugt(INT32_MAX) ||
      Cap->ult(Peeled->getZExtValue()) ||
      !jeandle::hasStableBatchBase(Limit, Work))
    return false;

  BasicBlock *Next = L.getHeader();
  BasicBlock *BB = L.getLoopPredecessor();
  for (uint64_t K = Peeled->getZExtValue(); BB && Work.spend(); --K) {
    auto *Br = dyn_cast<BranchInst>(BB->getTerminator());
    auto *Test = Br && Br->isConditional()
                     ? dyn_cast<ICmpInst>(Br->getCondition())
                     : nullptr;
    if (!Test || Br->getSuccessor(0) == Br->getSuccessor(1))
      return false;
    auto P = Br->getSuccessor(0) == Next ? Test->getPredicate()
                                         : Test->getInversePredicate();
    if (K == 1)
      return P == ICmpInst::ICMP_SLT && Test->getOperand(0) == First &&
             Test->getOperand(1) == End;
    if (Test->getOperand(0) != Distance)
      return false;
    // At K == cap every distance >= K already exhausted the batch.
    // On this continuation the residual loop will be unreachable.
    bool Last = *Cap == K;
    if (P != (Last ? ICmpInst::ICMP_SLE : ICmpInst::ICMP_NE) ||
        !match(Test->getOperand(1), m_SpecificInt(K - Last)))
      return false;
    Next = BB;
    BB = BB->getSinglePredecessor();
  }
  return false;
}

bool jeandle::SafepointLoopAnalysis::hasBoundedBatchTripCount(
    Loop &L, uint64_t TripLimit) {
  if (!TripLimit || !Work.spend(L.getNumBlocks()))
    return false;
  BasicBlock *Latch = L.getLoopLatch();
  BasicBlock *Preheader = L.getLoopPredecessor();
  if (!Latch || !Preheader)
    return false;
  for (BasicBlock *BB : L.blocks()) {
    auto *Br = dyn_cast<BranchInst>(BB->getTerminator());
    if (!Br || !Br->isConditional() ||
        L.contains(Br->getSuccessor(0)) == L.contains(Br->getSuccessor(1)) ||
        !DT.dominates(BB, Latch))
      continue;
    auto *Cmp = dyn_cast<ICmpInst>(Br->getCondition());
    if (!Cmp)
      continue;
    auto Pred = Cmp->getPredicate();
    if (!L.contains(Br->getSuccessor(0)))
      Pred = CmpInst::getInversePredicate(Pred);
    for (PHINode &Phi : L.getHeader()->phis()) {
      if (!Work.spend())
        return false;
      if (!Phi.getType()->isIntegerTy())
        continue;
      const auto *AR = dyn_cast<SCEVAddRecExpr>(SE.getSCEV(&Phi));
      if (!AR || AR->getLoop() != &L || !AR->isAffine())
        continue;
      const auto *Step = dyn_cast<SCEVConstant>(AR->getStepRecurrence(SE));
      if (!Step || Step->getAPInt().isZero() ||
          Step->getAPInt().isMinSignedValue())
        continue;
      // A rewritten stride can tighten the bound, never enlarge the batch.
      uint64_t Budget = TripLimit;
      if (!isStripMiningEnabled())
        Budget =
            std::min(Budget, getLongCountedLoopIterations(Step->getAPInt()));
      if (!Budget)
        continue;
      Value *Checked = Cmp->getOperand(0);
      Value *Limit = Cmp->getOperand(1);
      auto ContinuePred = Pred;
      auto IsChecked = [&](Value *V) {
        return V == &Phi || V == Phi.getIncomingValueForBlock(Latch);
      };
      if (!IsChecked(Checked)) {
        std::swap(Checked, Limit);
        ContinuePred = CmpInst::getSwappedPredicate(ContinuePred);
      }
      if (!IsChecked(Checked) || !L.isLoopInvariant(Limit))
        continue;
      // A next value must really be one step of this recurrence. Cyclic PHIs
      // and arbitrary latch-carried expressions are not induction proofs.
      unsigned Offset = Checked != &Phi;
      if (SE.getSCEV(Checked) != (Offset ? SE.getAddExpr(AR, Step) : AR))
        continue;
      bool Signed = ICmpInst::isSigned(ContinuePred);
      bool Increasing = !Step->getAPInt().isNegative();
      bool Inclusive;
      Value *Start = Phi.getIncomingValueForBlock(Preheader);
      switch (ContinuePred) {
      case ICmpInst::ICMP_NE:
        // Only an exact unit update visits every value up to the endpoint.
        if (Offset && Step->getAPInt().isOne() &&
            getConstantAddStep(Checked, &Phi) == Step->getAPInt() &&
            (hasBoundedPostTestedLimit(Start, Limit, Cmp, Budget) ||
             (LoweredLVI &&
              hasPeeledBatchLimit(L, Start, Limit, Budget, Work))))
          return true;
        continue;
      case ICmpInst::ICMP_SLT:
      case ICmpInst::ICMP_ULT:
        if (!Increasing)
          continue;
        Inclusive = false;
        break;
      case ICmpInst::ICMP_SLE:
      case ICmpInst::ICMP_ULE:
        if (!Increasing)
          continue;
        Inclusive = true;
        break;
      case ICmpInst::ICMP_SGT:
      case ICmpInst::ICMP_UGT:
        if (Increasing)
          continue;
        Inclusive = false;
        break;
      case ICmpInst::ICMP_SGE:
      case ICmpInst::ICMP_UGE:
        if (Increasing)
          continue;
        Inclusive = true;
        break;
      default:
        continue;
      }
      bool NoWrap = Signed ? AR->hasNoSignedWrap()
                           : Increasing && AR->hasNoUnsignedWrap();
      NoWrap |= hasNonWrappingUpdate(Phi, Latch, Step->getAPInt(), Signed);
      // A modular add of a negative stride cannot carry LLVM's nuw flag.
      // For an unsigned countdown, prove no borrow directly: the first
      // update starts at or above |step|, and a continuation cannot take the
      // recurrence below the predicate's no-borrow margin.
      if (!NoWrap && !Signed && !Increasing) {
        const SCEV *Magnitude = SE.getConstant(Step->getAPInt().abs());
        const SCEV *Margin =
            SE.getConstant(Step->getAPInt().abs() - !Inclusive);
        NoWrap =
            SE.isLoopEntryGuardedByCond(&L, ICmpInst::ICMP_UGE,
                                        SE.getSCEV(Start), Magnitude) &&
            SE.isKnownPredicate(ICmpInst::ICMP_UGE, SE.getSCEV(Limit), Margin);
      }
      if (!NoWrap)
        continue;
      Value *Distance =
          getClampedDistanceBound(Limit, Start, Signed, Increasing, SE, Work);
      if (!Distance)
        continue;
      const SCEV *Dist = SE.getSCEV(Distance);
      // At most N-1 true continuation tests. Use a wider type for the
      // multiplication so extreme budgets cannot truncate the proof.
      unsigned Width = Step->getAPInt().getBitWidth() + 65;
      APInt Allowed = Step->getAPInt().abs().zext(Width) *
                      APInt(Width, Budget - 1 + Offset);
      if (Inclusive) {
        if (Allowed.isZero())
          continue;
        --Allowed;
      }
      APInt Max =
          Signed ? SE.getSignedRangeMax(Dist) : SE.getUnsignedRangeMax(Dist);
      if (Signed) {
        // A negative distance puts the limit behind the initial value. For
        // positive distances, nsw truncation preserves any tighter upper
        // bound on the wide, clamped operand.
        if (auto *T = dyn_cast<TruncInst>(Distance);
            T && T->hasNoSignedWrap()) {
          APInt WideMax = SE.getSignedRangeMax(SE.getSCEV(T->getOperand(0)));
          if (WideMax.isSignedIntN(Max.getBitWidth()))
            Max = APIntOps::smin(Max, WideMax.trunc(Max.getBitWidth()));
        }
        if (Max.isNegative())
          Max.clearAllBits();
      }
      if (Max.getActiveBits() <= Width && Max.zextOrTrunc(Width).ule(Allowed))
        return true;
    }
  }
  return false;
}

static uint64_t getShortLoopBudget() {
  uint64_t Budget = jeandle::getLoopStripMiningIter();
  return Budget ? Budget : DefaultPollInterval;
}

bool llvm::jeandle::loopWithinPollBudget(Loop &L, ScalarEvolution &SE) {
  return backedgeCountProvablyLessThan(L, getShortLoopBudget(), SE);
}

namespace {

// Cut the reverse search at a safepoint, and never cross the header into a
// previous iteration. A visited block is shared by all latches, so merged
// backedges and nested cycles do not multiply the work.
bool scanBackedgePaths(Loop &L, jeandle::SafepointWorkBudget &Work,
                       const jeandle::RequiredPolls *Accepted = nullptr,
                       const jeandle::RequiredPolls *Excluded = nullptr,
                       jeandle::RequiredPolls *Selected = nullptr,
                       const jeandle::RequiredPolls *Pending = nullptr) {
  SmallVector<BasicBlock *, 8> Worklist;
  L.getLoopLatches(Worklist);
  if (Worklist.empty())
    return false;
  SmallPtrSet<BasicBlock *, 32> Visited;
  bool Covered = true;
  while (!Worklist.empty()) {
    BasicBlock *BB = Worklist.pop_back_val();
    if (!Visited.insert(BB).second)
      continue;
    if (!Work.spend(BB->size() + pred_size(BB) + 1))
      return false;
    if (llvm::any_of(*BB, jeandle::isGuaranteedSafepointCall))
      continue;
    CallInst *Poll = nullptr;
    for (Instruction &I : llvm::reverse(*BB))
      if (jeandle::isSafepointPoll(I)) {
        auto *P = cast<CallInst>(&I);
        if ((!Accepted || Accepted->contains(P)) &&
            (!Excluded || !Excluded->contains(P)) &&
            (!Pending || !Pending->contains(P))) {
          Poll = P;
          break;
        }
      }
    if (Poll) {
      if (Selected)
        Selected->insert(Poll);
      continue;
    }
    if (BB == L.getHeader()) {
      Covered = false;
      continue;
    }
    for (BasicBlock *Pred : predecessors(BB)) {
      if (L.contains(Pred))
        Worklist.push_back(Pred);
      else
        Covered = false;
    }
  }
  return Covered;
}

BasicBlock *getIDomBlock(DominatorTree &DT, BasicBlock *BB) {
  auto *Node = DT.getNode(BB);
  auto *IDom = Node ? Node->getIDom() : nullptr;
  return IDom ? IDom->getBlock() : nullptr;
}

} // namespace

jeandle::SafepointLoopAnalysis::Coverage &
jeandle::SafepointLoopAnalysis::getCoverage(Loop &L) {
  auto [It, Inserted] = CoverageCache.try_emplace(&L);
  if (Inserted && checkLoop(L)) {
    RequiredPolls NoPolls;
    It->second.Calls = scanBackedgePaths(L, Work, &NoPolls);
    It->second.Covered = It->second.Calls || scanBackedgePaths(L, Work);
  }
  return It->second;
}

bool jeandle::SafepointLoopAnalysis::hasCoverage(Loop &L, bool CallsOnly) {
  auto &C = getCoverage(L);
  return !Work.exhausted() && (CallsOnly ? C.Calls : C.Covered);
}

// A countdown can test (remaining + 1) > 1 on the edge that carries
// remaining into the next batch. Exclude zero on every incoming edge.
static bool excludesZeroOnEntry(Value *V, LazyValueInfo &LVI,
                                jeandle::SafepointLoopAnalysis &A) {
  auto *Phi = dyn_cast<PHINode>(V);
  if (!Phi || !A.Work.spend(Phi->getNumIncomingValues()))
    return false;
  APInt Zero = APInt::getZero(V->getType()->getIntegerBitWidth());
  for (const Use &U : Phi->incoming_values()) {
    auto *From = Phi->getIncomingBlock(U);
    if (!LVI.getConstantRangeOnEdge(U.get(), From, Phi->getParent())
             .contains(Zero))
      continue;
    auto *Br = dyn_cast<BranchInst>(From->getTerminator());
    auto *Test = Br && Br->isConditional()
                     ? dyn_cast<ICmpInst>(Br->getCondition())
                     : nullptr;
    if (!Test || Br->getSuccessor(0) == Br->getSuccessor(1) ||
        Test->getOperand(0)->getType() != V->getType())
      return false;
    auto *Offset = dyn_cast<SCEVConstant>(A.SE.getMinusSCEV(
        A.SE.getSCEV(Test->getOperand(0)), A.SE.getSCEV(U.get())));
    if (!Offset)
      return false;
    auto P = Br->getSuccessor(0) == Phi->getParent()
                 ? Test->getPredicate()
                 : Test->getInversePredicate();
    auto Range = A.SE.getSignedRange(A.SE.getSCEV(Test->getOperand(1)));
    if (ConstantRange::makeAllowedICmpRegion(P, Range).contains(
            Offset->getAPInt()))
      return false;
  }
  return true;
}

// An unsigned array-bounds check below a nonnegative length also proves
// that the widened start index is nonnegative in the original signed type.
static bool hasNonNegativeStart(Loop &L, Value *Start,
                                jeandle::SafepointLoopAnalysis &A) {
  auto *S = A.SE.getSCEV(Start);
  if (A.SE.isLoopEntryGuardedByCond(&L, ICmpInst::ICMP_SGE, S,
                                    A.SE.getZero(Start->getType())))
    return true;
  for (User *U : Start->users()) {
    if (!A.Work.spend())
      break;
    auto *Test = dyn_cast<ICmpInst>(U);
    if (!Test || Test->getOperand(0) != Start ||
        Test->getPredicate() != ICmpInst::ICMP_ULT)
      continue;
    auto *Length = A.SE.getSCEV(Test->getOperand(1));
    if (A.SE.isAvailableAtLoopEntry(Length, &L) &&
        A.SE.isKnownNonNegative(Length) &&
        A.SE.isLoopEntryGuardedByCond(&L, ICmpInst::ICMP_ULT, S, Length))
      return true;
  }
  return false;
}

// Runtime unrolling with an epilogue starts the main loop at zero and
// exits on equality with the full-chunk prefix. A zero or misaligned prefix
// could require wraparound or be unreachable.
static uint64_t getAlignedPrefixTrips(Loop &L, LazyValueInfo &LVI,
                                      jeandle::SafepointLoopAnalysis &A,
                                      std::optional<uint64_t> MaxLimit = {}) {
  using namespace PatternMatch;
  BasicBlock *Latch = L.getLoopLatch();
  BasicBlock *Pred = L.getLoopPredecessor();
  auto *Cmp = L.getLatchCmpInst();
  if (!Pred || !Cmp || !Cmp->isEquality())
    return 0;
  auto *Br = cast<BranchInst>(Latch->getTerminator());
  if (Br->getSuccessor(0) == Br->getSuccessor(1) ||
      Br->getSuccessor(Cmp->getPredicate() == ICmpInst::ICMP_EQ) !=
          L.getHeader())
    return 0;

  Value *Next = Cmp->getOperand(0), *Limit = Cmp->getOperand(1);
  if (!L.isLoopInvariant(Limit))
    std::swap(Next, Limit);
  Value *Source;
  ConstantInt *Mask, *Step;
  Value *Counter;
  if (!L.isLoopInvariant(Limit) ||
      !match(Limit, m_And(m_Value(Source), m_ConstantInt(Mask))) ||
      !match(Next, m_Add(m_Value(Counter), m_ConstantInt(Step))))
    return 0;
  auto *IV = dyn_cast<PHINode>(Counter);
  if (!IV || IV->getParent() != L.getHeader() ||
      IV->getIncomingValueForBlock(Latch) != Next ||
      !match(IV->getIncomingValueForBlock(Pred), m_Zero()) ||
      !Step->getValue().isPowerOf2() || Step->isOne() ||
      (!isGuaranteedNotToBeUndef(Source, nullptr, Pred->getTerminator(),
                                 &A.DT) &&
       !jeandle::hasStableBatchBase(Source, A.Work)))
    return 0;
  const APInt &Stride = Step->getValue();
  const APInt &Bits = Mask->getValue();
  if (!(Bits & (Stride - 1)).isZero())
    return 0;

  auto Trips = [&](Value *Count) -> uint64_t {
    ConstantRange R = LVI.getConstantRangeOnEdge(Count, Pred, L.getHeader());
    // The entry comparison may guard the original index before widening.
    if (auto *Ext = dyn_cast<ZExtInst>(Count)) {
      auto Narrow =
          LVI.getConstantRangeOnEdge(Ext->getOperand(0), Pred, L.getHeader());
      R = R.intersectWith(Narrow.zeroExtend(R.getBitWidth()));
    }
    // Reverse loops can count (zext(lastIndex) + 1) iterations and
    // guard the last index directly, before the widening operation.
    Value *Index;
    if (match(Count, m_NUWAdd(m_ZExt(m_Value(Index)), m_One()))) {
      auto Last = LVI.getConstantRangeOnEdge(Index, Pred, L.getHeader());
      R = R.intersectWith(Last.zeroExtend(R.getBitWidth())
                              .add(ConstantRange(APInt(R.getBitWidth(), 1))));
    }
    // Preserve LVI's possibly disjoint interval around zero for the
    // lower-bound proof. Intersect the upper bounds separately.
    APInt MaxCount = APIntOps::umin(
        R.getUnsignedMax(), A.SE.getUnsignedRangeMax(A.SE.getSCEV(Count)));
    // A post-tested batch clamps the distance to [1, cap]. The entry
    // guard for an unrolled prefix can test the unclamped distance, before
    // widening it to the counter type. Both operands of umin must cover
    // the first group; otherwise rounding down could produce zero.
    Value *Narrow = Count;
    if (auto *Ext = dyn_cast<ZExtInst>(Count))
      Narrow = Ext->getOperand(0);
    Value *Distance;
    const APInt *Bound;
    if (R.getUnsignedMin().ult(Stride) &&
        match(Narrow,
              m_c_UMin(m_c_UMax(m_Value(Distance), m_One()), m_APInt(Bound))) &&
        Bound->zextOrTrunc(Stride.getBitWidth()).uge(Stride) &&
        A.SE.isLoopEntryGuardedByCond(
            &L, ICmpInst::ICMP_UGE, A.SE.getSCEV(Distance),
            A.SE.getConstant(Stride.zextOrTrunc(Bound->getBitWidth()))))
      R = R.intersectWith(
          ConstantRange::makeExactICmpRegion(ICmpInst::ICMP_UGE, Stride));
    // InstCombine can remove high mask bits known zero on this edge.
    if (Count == Source && Bits != -Stride) {
      APInt Mask = Bits | (Stride - 1);
      if (!Mask.isMask() || MaxCount.ugt(Mask))
        return 0;
    }
    // The zero-trip guard can be outside a containing loop, with the
    // unroll threshold on the local entry edge. Both facts constrain Count.
    Value *Base;
    const APInt *Cap;
    if (R.contains(APInt::getZero(R.getBitWidth())) &&
        (A.SE.isLoopEntryGuardedByCond(&L, ICmpInst::ICMP_NE,
                                       A.SE.getSCEV(Count),
                                       A.SE.getZero(Count->getType())) ||
         (match(Count, m_c_UMin(m_Value(Base), m_APInt(Cap))) &&
          !Cap->isZero() && excludesZeroOnEntry(Base, LVI, A))))
      R = R.difference(ConstantRange(APInt::getZero(R.getBitWidth())));
    if (R.isEmptySet())
      return 0;
    if (R.getUnsignedMin().ult(Stride) &&
        (R.contains(APInt::getZero(R.getBitWidth())) ||
         !A.SE.isLoopEntryGuardedByCond(
             &L, ICmpInst::ICMP_UGE,
             A.SE.getMinusSCEV(A.SE.getSCEV(Count),
                               A.SE.getOne(Count->getType())),
             A.SE.getConstant(Stride - 1)))) {
      // The full signed int distance may need all 32 unsigned bits.
      // start < end excludes zero; start - end <=u -stride then proves
      // end - start >=u stride, so rounding the prefix down stays positive.
      Value *Start, *End;
      if (!MaxLimit || !match(Count, m_Sub(m_Value(End), m_Value(Start))) ||
          !A.SE.isLoopEntryGuardedByCond(
              &L, ICmpInst::ICMP_ULE, A.SE.getNegativeSCEV(A.SE.getSCEV(Count)),
              A.SE.getConstant(-Stride)))
        return 0;
      if (!Count->getType()->isIntegerTy(32)) {
        // Widening preserves the original signed distance only when
        // the lower endpoint is nonnegative and start < end.
        if (!match(Start, m_ZExt(m_Value(Start))) ||
            !match(End, m_ZExt(m_Value(End))) ||
            !Start->getType()->isIntegerTy(32) ||
            End->getType() != Start->getType() ||
            !hasNonNegativeStart(L, Start, A))
          return 0;
        MaxCount = APIntOps::umin(MaxCount, APInt(R.getBitWidth(), INT32_MAX));
      }
      if (!A.SE.isLoopEntryGuardedByCond(
              &L, ICmpInst::ICMP_SLT, A.SE.getSCEV(Start), A.SE.getSCEV(End)))
        return 0;
    }
    APInt End = APIntOps::umin(Bits, MaxCount);
    if (MaxLimit && End.ugt(*MaxLimit))
      return 0;
    APInt Trips = End.udiv(Stride);
    return Trips.getActiveBits() <= 64 ? Trips.getZExtValue() : 0;
  };
  if (uint64_t N = Trips(Source))
    return N;
  // InstCombine distributes successive masks onto the same source. A
  // guarded count that retains the same high bits rounds down to Limit.
  for (User *U : Source->users()) {
    if (!A.Work.spend())
      break;
    auto *Count = dyn_cast<Instruction>(U);
    ConstantInt *CountBits;
    if (Count &&
        match(Count, m_c_And(m_Specific(Source), m_ConstantInt(CountBits))) &&
        (CountBits->getValue() & -Stride) == Bits &&
        A.DT.dominates(Count, Pred->getTerminator()))
      if (uint64_t N = Trips(Count))
        return N;
  }
  return 0;
}

// Native scans are part of a single leaf operation. Only the post-lowering
// verifier sees them. They neither service a request nor multiply the Java
// trip count used to decide whether a caller needs a backedge poll.
bool jeandle::SafepointLoopAnalysis::isNativeIntrinsicLoop(
    const Loop &L) const {
  if (!LoweredLVI ||
      getIntLoopAttribute(&L, jeandle::Metadata::NativeIntrinsicLoop) != 1)
    return false;
  // An exit from a nested scan may also be a backedge of its caller.
  // Its loop annotation belongs to the innermost loop owning that branch.
  return llvm::all_of(predecessors(L.getHeader()), [&](const BasicBlock *BB) {
    return !L.contains(BB) || LI.getLoopFor(BB) == &L;
  });
}

bool jeandle::SafepointLoopAnalysis::isInnermostJavaLoop(Loop &L) const {
  return llvm::all_of(L.getSubLoops(), [&](const Loop *Child) {
    return isNativeIntrinsicLoop(*Child);
  });
}

// In a reducible nest a parent iteration can enter each direct child at
// most once. A fixed interval counts header visits, including siblings
// and visits to the parent that skip a child. Without a fixed interval
// apply a total work bound to Java nests. Use the lightweight-loop
// budget from Graal's LoopSafepointEliminationPhase with an instruction
// count in place of profile-weighted cycles.
uint64_t jeandle::SafepointLoopAnalysis::getBoundedNestWork(Loop &L) {
  auto It = NestWorkCache.find(&L);
  if (It != NestWorkCache.end())
    return It->second;
  if (!checkLoop(L))
    return 0;
  constexpr uint64_t NestBudget = 4'000'000;
  bool CountInstructions = !isStripMiningEnabled();
  uint64_t Budget = CountInstructions ? NestBudget : getLoopStripMiningIter();
  uint64_t Trips = SE.getSmallConstantMaxTripCount(&L);
  if (LoweredLVI && (!Trips || Trips > Budget))
    Trips = getAlignedPrefixTrips(L, *LoweredLVI, *this);

  uint64_t Total = 0;
  if (Trips && Trips <= Budget) {
    uint64_t PerIteration = 1;
    if (CountInstructions) {
      PerIteration = 0;
      for (BasicBlock *BB : L.blocks()) {
        if (LI.getLoopFor(BB) != &L)
          continue;
        if (!Work.spend(BB->size()))
          return 0;
        PerIteration += llvm::count_if(*BB, [](Instruction &I) {
          return !isSafepointPoll(I) && !I.isDebugOrPseudoInst();
        });
      }
      if (PerIteration > Budget / Trips)
        return 0;
      // Graal can remove the enclosing poll when full unrolling makes
      // the parent a leaf. Apply DefaultLoopPolicies' size and trip
      // limits to the bounded long child without requiring duplication.
      if (LongNests.contains(&L) && isInnermostJavaLoop(L)) {
        constexpr unsigned MaxTrips = 600;
        unsigned MaxGrowth = SE.getSmallConstantTripCount(&L) ? 800 : 700;
        if (Trips > MaxTrips || (Trips - 1) * PerIteration > MaxGrowth)
          return 0;
      }
    }
    for (Loop *Child : L.getSubLoops()) {
      if (isNativeIntrinsicLoop(*Child))
        continue;
      uint64_t ChildWork = getBoundedNestWork(*Child);
      if (!ChildWork || ChildWork > Budget / Trips - PerIteration) {
        PerIteration = 0;
        break;
      }
      PerIteration += ChildWork;
    }
    Total = PerIteration * Trips;
  }
  NestWorkCache[&L] = Total;
  return Total;
}

// Java byte and short increments are int arithmetic followed by narrowing.
// InstCombine can leave the extension on the backedge, or narrow the PHI.
static Value *stripNarrowIntUpdate(Value *V, unsigned &Bits, bool &Unsigned) {
  if (auto *Ext = dyn_cast<CastInst>(V)) {
    auto *Tr = dyn_cast<TruncInst>(Ext->getOperand(0));
    if ((isa<SExtInst>(Ext) || isa<ZExtInst>(Ext)) && Tr &&
        Ext->getType()->isIntegerTy(32) &&
        (Tr->getType()->isIntegerTy(8) || Tr->getType()->isIntegerTy(16)) &&
        Tr->getSrcTy()->isIntegerTy(32)) {
      Bits = Tr->getType()->getIntegerBitWidth();
      Unsigned = isa<ZExtInst>(Ext);
      return Tr->getOperand(0);
    }
  }
  using namespace PatternMatch;
  Value *Sum;
  ConstantInt *Mask;
  if (match(V, m_c_And(m_Value(Sum), m_ConstantInt(Mask))) &&
      V->getType()->isIntegerTy(32) && Mask->getValue().isMask()) {
    unsigned Width = Mask->getValue().popcount();
    if (Width == 8 || Width == 15 || Width == 16) {
      Bits = Width;
      Unsigned = true;
      return Sum;
    }
  }
  return V;
}

// Limit the reloaded-bound exemption to read-only scans. An ordered access,
// a write or a call with side effects may be part of a progress protocol.
static bool isReadOnlyScan(Loop &L, jeandle::SafepointWorkBudget &Work) {
  if (!L.isInnermost())
    return false;
  for (BasicBlock *BB : L.blocks()) {
    if (!Work.spend(BB->size()))
      return false;
    for (Instruction &I : *BB)
      if (I.mayHaveSideEffects() && !jeandle::isSafepointPoll(I))
        return false;
  }
  return true;
}

// Recognize the recurrence actually tested on every backedge. A finite SCEV
// trip count alone also describes native long IVs and modular int recurrences.
static bool isIntCountedExit(Loop &L, BasicBlock *Latch, BasicBlock *Entry,
                             ICmpInst &Cmp, ICmpInst::Predicate Pred,
                             Value *Checked, Value *Limit,
                             jeandle::SafepointLoopAnalysis &A,
                             bool LoweredInt) {
  Type *CmpTy = Checked->getType();
  if (!CmpTy->isIntegerTy())
    return false;
  auto &SE = A.SE;
  auto &DT = A.DT;
  Value *V = Checked;
  unsigned Bits = 32;
  bool NarrowUnsigned = false;
  bool ZeroExtended = false;
  if (auto *Cast = dyn_cast<CastInst>(V)) {
    if (isa<TruncInst>(Cast) && CmpTy->isIntegerTy(32))
      V = Cast->getOperand(0);
    else if ((isa<SExtInst>(Cast) || isa<ZExtInst>(Cast)) &&
             Cast->getSrcTy()->getIntegerBitWidth() <= 32 &&
             stripNarrowIntUpdate(Cast, Bits, NarrowUnsigned) == Cast) {
      ZeroExtended = isa<ZExtInst>(Cast);
      V = Cast->getOperand(0);
    }
  }
  unsigned VBits = V->getType()->getIntegerBitWidth();
  if (VBits > 32 && !CmpTy->isIntegerTy(32) && !LoweredInt)
    return false;
  if (VBits < 32 && VBits != 8 && VBits != 16)
    return false;

  auto *Phi = dyn_cast<PHINode>(V);
  if (!Phi) {
    auto *Update =
        dyn_cast<BinaryOperator>(stripNarrowIntUpdate(V, Bits, NarrowUnsigned));
    if (!Update)
      return false;
    Phi = dyn_cast<PHINode>(Update->getOperand(0));
    if (!Phi && Update->getOpcode() == Instruction::Add)
      Phi = dyn_cast<PHINode>(Update->getOperand(1));
  }
  if (!Phi || Phi->getParent() != L.getHeader())
    return false;
  Value *Next = Phi->getIncomingValueForBlock(Latch);
  bool PostIncrement = V == Next;
  if (V != Phi && !PostIncrement)
    return false;
  auto *Update = dyn_cast<BinaryOperator>(
      stripNarrowIntUpdate(Next, Bits, NarrowUnsigned));
  if (!Update)
    return false;
  Bits = std::min(Bits, VBits);
  auto Stride = jeandle::InductionStep::match(Update, Phi);
  if (!Stride)
    return false;
  Value *Operand = Stride->Operand;
  if (!L.isLoopInvariant(Limit)) {
    auto *Load = dyn_cast<LoadInst>(Limit);
    auto *C = dyn_cast<ConstantInt>(Operand);
    if (!Load || !Load->isUnordered() ||
        !L.isLoopInvariant(Load->getPointerOperand()) ||
        !CmpTy->isIntegerTy(32) || Checked != V || Next != Update || !C ||
        !C->getValue().abs().isOne() ||
        (Pred != ICmpInst::ICMP_SLT && Pred != ICmpInst::ICMP_SGT) ||
        !isReadOnlyScan(L, A.Work))
      return false;
    // The poll can prevent LICM of an ordinary field load. Even if the
    // value changes, a strict test leaves room for another unit step.
    // Use the extreme endpoint only for the proof, including the first
    // update of a post-tested loop. Keep the actual comparison untouched.
    Limit = ConstantInt::getSigned(
        CmpTy, Pred == ICmpInst::ICMP_SLT ? INT32_MAX : INT32_MIN);
  }
  APInt Step(VBits, 0);
  if (auto *C = dyn_cast<ConstantInt>(Operand)) {
    Step = C->getValue();
  } else {
    // Only a monotone, untruncated int recurrence can use the extreme
    // stride for its wrap margin. It advances at least one unit each
    // iteration. Equality also needs divisibility by the actual stride.
    if (VBits != 32 || Checked != V || Next != Update || Cmp.isEquality() ||
        !L.isLoopInvariant(Operand) ||
        !isGuaranteedNotToBeUndef(Operand, nullptr, Update, &DT))
      return false;
    const SCEV *Delta = SE.getSCEV(Operand);
    // A versioned loop may establish the direction only on its fast
    // entry. With a nonwrapping signed update, no maximum stride is
    // needed to prove that the induction crosses its signed endpoint.
    if (Update->hasNoSignedWrap() &&
        (ICmpInst::isSigned(Pred) || Cmp.hasSameSign())) {
      auto SignedPred = ICmpInst::getSignedPredicate(Pred);
      bool Up =
          SignedPred == ICmpInst::ICMP_SLT || SignedPred == ICmpInst::ICMP_SLE;
      auto Direction =
          Up != Stride->Subtract ? ICmpInst::ICMP_SGT : ICmpInst::ICMP_SLT;
      return SE.isAvailableAtLoopEntry(Delta, &L) &&
             SE.isLoopEntryGuardedByCond(&L, Direction, Delta,
                                         SE.getZero(Delta->getType()));
    }
    ConstantRange Range = SE.getSignedRange(Delta);
    if (Range.getSignedMin().isStrictlyPositive())
      Step = Range.getSignedMax();
    else if (Range.getSignedMax().isNegative())
      Step = Range.getSignedMin();
    else
      return false;
  }
  if (Stride->Subtract)
    Step = -Step;
  if (!Step.isSignedIntN(32) || Step.isZero() || Step.abs().ugt(INT32_MAX / 2))
    return false;

  bool Increasing = Step.isStrictlyPositive();
  bool Equality = Pred == ICmpInst::ICMP_NE;
  bool UnsignedCmp = ICmpInst::isUnsigned(Pred) && !Cmp.hasSameSign();
  // A zero extension of the tested value is independent of how the
  // backedge reconstructs the IV. In particular, zext(sext(byte)) maps
  // negative bytes above INT_MAX, even for a signed i64 comparison.
  bool Unsigned = UnsignedCmp || ZeroExtended || NarrowUnsigned;
  auto Strict = Increasing ? ICmpInst::ICMP_SLT : ICmpInst::ICMP_SGT;
  auto Inclusive = ICmpInst::getNonStrictPredicate(Strict);
  auto SignedPred = ICmpInst::getSignedPredicate(Pred);
  if (Equality ? !(Step.abs().isOne() || LoweredInt)
               : (SignedPred != Strict && SignedPred != Inclusive))
    return false;

  // Compute the proof in at least i32 so a narrow endpoint or a stride
  // margin cannot wrap inside the proof itself.
  Type *ProofTy = CmpTy->getIntegerBitWidth() < 32
                      ? Type::getInt32Ty(Cmp.getContext())
                      : CmpTy;
  Value *Initial = Phi->getIncomingValueForBlock(Entry);
  const SCEV *Start = SE.getSCEV(Initial);
  if (VBits > CmpTy->getIntegerBitWidth())
    Start = SE.getTruncateExpr(Start, CmpTy);
  Start = Unsigned ? SE.getTruncateOrZeroExtend(Start, ProofTy)
                   : SE.getTruncateOrSignExtend(Start, ProofTy);
  const SCEV *End = SE.getSCEV(Limit);
  End = UnsignedCmp ? SE.getTruncateOrZeroExtend(End, ProofTy)
                    : SE.getTruncateOrSignExtend(End, ProofTy);
  if (!SE.isAvailableAtLoopEntry(Start, &L) ||
      !SE.isAvailableAtLoopEntry(End, &L))
    return false;
  // IndVars can widen an IRCE remainder after its int entry test. On a
  // defined path both nneg extensions preserve signed order, so a unit
  // update reaches the target without leaving the nonnegative int range.
  if (LoweredInt && Equality && PostIncrement && Step.isOne() &&
      CmpTy->isIntegerTy(64) && V == Checked && Update == Next) {
    auto *Lo = dyn_cast<ZExtInst>(Initial);
    auto *Hi = dyn_cast<ZExtInst>(Limit);
    if (Lo && Hi && Lo->hasNonNeg() && Hi->hasNonNeg() &&
        Lo->getSrcTy()->isIntegerTy(32) && Hi->getSrcTy()->isIntegerTy(32) &&
        isGuaranteedNotToBeUndef(Lo->getOperand(0), nullptr, &Cmp, &DT) &&
        isGuaranteedNotToBeUndef(Hi->getOperand(0), nullptr, &Cmp, &DT) &&
        SE.isLoopEntryGuardedByCond(&L, ICmpInst::ICMP_SLT,
                                    SE.getSCEV(Lo->getOperand(0)),
                                    SE.getSCEV(Hi->getOperand(0))))
      return true;
  }
  std::optional<ScalarEvolution::LoopGuards> Guards;
  auto OnEntry = [&](ICmpInst::Predicate P, const SCEV *A, const SCEV *B) {
    // An entry guard cannot constrain a different use of undef. Keep
    // unconditional range facts such as the full-width unit-stride bound.
    if ((A == Start && !isGuaranteedNotToBeUndef(Initial)) ||
        ((A == End || B == End) && !isGuaranteedNotToBeUndef(Limit)))
      return SE.isKnownPredicate(P, A, B);
    if (SE.isLoopEntryGuardedByCond(&L, P, A, B))
      return true;
    if (!LoweredInt && !Equality)
      return false;
    if (!Guards)
      Guards.emplace(ScalarEvolution::LoopGuards::collect(&L, SE));
    return SE.isKnownPredicate(P, SE.applyLoopGuards(A, *Guards),
                               SE.applyLoopGuards(B, *Guards));
  };
  auto Ordered = [&](ICmpInst::Predicate P) {
    // A second use of undef need not take the value seen by the entry test.
    return isGuaranteedNotToBeUndef(Initial, nullptr, &Cmp, &DT) &&
           isGuaranteedNotToBeUndef(Limit, nullptr, &Cmp, &DT) &&
           OnEntry(P, Start, End);
  };

  // For unsigned i32, stay in the common nonnegative signed/unsigned domain.
  // A narrower zero-extended byte or char may use its entire unsigned range.
  // When the IV is sign extended, only its nonnegative half preserves
  // ordering under a subsequent zero extension or unsigned comparison.
  bool UnsignedNarrow =
      Bits < 32 && (NarrowUnsigned || (VBits == Bits && ZeroExtended) ||
                    (CmpTy->isIntegerTy(Bits) && UnsignedCmp));
  int64_t Min = Unsigned ? 0 : -(int64_t(1) << (Bits - 1));
  int64_t Max = (int64_t(1) << (Bits - !UnsignedNarrow)) - 1;
  auto Number = [&](int64_t N) {
    return SE.getConstant(ProofTy, N, /*isSigned=*/true);
  };
  if (Bits < ProofTy->getIntegerBitWidth() || Unsigned) {
    for (const SCEV *Value : {Start, End})
      if (!OnEntry(ICmpInst::ICMP_SGE, Value, Number(Min)) ||
          !OnEntry(ICmpInst::ICMP_SLE, Value, Number(Max)))
        return false;
  }

  if (Equality) {
    // SCEV can recover the exact iteration of an unrolled equality from its
    // prologue. The matching int nsw update separately rules out traversing
    // the signed boundary on the way to that exit.
    if (LoweredInt && !Unsigned && Update->getType()->isIntegerTy(Bits) &&
        Update->hasNoSignedWrap() &&
        !isa<SCEVCouldNotCompute>(SE.getExitCount(&L, Cmp.getParent())))
      return true;
    if (!Ordered(PostIncrement ? Strict : Inclusive))
      return false;
    // Runtime unrolling can replace a unit-step equality by a power-of-two
    // stride. Both the initial ordering and divisibility are necessary.
    return Step.abs().isOne() ||
           (Step.abs().isPowerOf2() &&
            SE.getMinTrailingZeros(SE.getMinusSCEV(End, Start)) >=
                Step.abs().logBase2());
  }
  if (!Unsigned && Update->getType()->isIntegerTy(Bits) &&
      Update->hasNoSignedWrap())
    return true;

  // With a strict exit the last continuing IV is at most limit-1 (or at
  // least limit+1 for a countdown). A post-tested exit executes the first
  // update before it has tested the limit.
  int64_t Margin = (Increasing ? Max : Min) - Step.getSExtValue();
  auto Within = Increasing ? ICmpInst::ICMP_SLE : ICmpInst::ICMP_SGE;
  int64_t LastLimit = Margin;
  if (SignedPred != Inclusive)
    LastLimit += Increasing ? 1 : -1;
  return OnEntry(Within, End, Number(LastLimit)) &&
         (!PostIncrement || OnEntry(Within, Start, Number(Margin)) ||
          Ordered(SignedPred == Inclusive ? Inclusive : Strict));
}

static bool hasIntCountedOrigin(MDNode *LoopID) {
  MDNode *MD = findOptionMDForLoopID(LoopID, jeandle::Metadata::IntCounted);
  auto *Origin = MD && MD->getNumOperands() == 2
                     ? mdconst::dyn_extract<ConstantInt>(MD->getOperand(1))
                     : nullptr;
  return Origin && Origin->getBitWidth() == 32 && Origin->isOne();
}

static bool isIntCountedLoop(Loop &L, jeandle::SafepointLoopAnalysis &A,
                             bool AfterLowering, bool LoweredInt) {
  BasicBlock *Latch = L.getLoopLatch();
  BasicBlock *Entry = L.getLoopPredecessor();
  if (!Latch || !Entry)
    return false;
  for (BasicBlock *BB : L.blocks()) {
    if (!A.Work.spend())
      return false;
    auto *Br = dyn_cast<BranchInst>(BB->getTerminator());
    if (!Br || !Br->isConditional() || !A.DT.dominates(BB, Latch) ||
        L.contains(Br->getSuccessor(0)) == L.contains(Br->getSuccessor(1)))
      continue;
    auto *Cmp = dyn_cast<ICmpInst>(Br->getCondition());
    if (!Cmp)
      continue;
    auto Pred = Cmp->getPredicate();
    if (!L.contains(Br->getSuccessor(0)))
      Pred = ICmpInst::getInversePredicate(Pred);
    Value *Checked = Cmp->getOperand(0), *Limit = Cmp->getOperand(1);
    if (L.isLoopInvariant(Checked) || isa<LoadInst>(Checked)) {
      std::swap(Checked, Limit);
      Pred = ICmpInst::getSwappedPredicate(Pred);
    }
    // An unrolled final iteration can exit before the new unconditional
    // latch. Its original loop metadata stays on the counted exit branch.
    bool LoweredExit =
        LoweredInt ||
        (AfterLowering &&
         hasIntCountedOrigin(Br->getMetadata(LLVMContext::MD_loop)));
    if (isIntCountedExit(L, Latch, Entry, *Cmp, Pred, Checked, Limit, A,
                         LoweredExit))
      return true;
  }
  return false;
}

// Use the actual trip bound for a native long induction. A large stride can
// make a long range cheap even when no int-sized batch can represent it.
static bool isBoundedLongLoop(Loop &L, ScalarEvolution &SE) {
  ICmpInst *Cmp = L.getLatchCmpInst();
  if (!Cmp || !Cmp->getOperand(0)->getType()->isIntegerTy(64))
    return false;
  Value *Checked = Cmp->getOperand(0), *Limit = Cmp->getOperand(1);
  if (L.isLoopInvariant(Checked))
    std::swap(Checked, Limit);
  if (!L.isLoopInvariant(Limit))
    return false;
  auto *Phi = dyn_cast<PHINode>(Checked);
  if (!Phi)
    if (auto *Add = dyn_cast<BinaryOperator>(Checked)) {
      Phi = dyn_cast<PHINode>(Add->getOperand(0));
      if (!Phi)
        Phi = dyn_cast<PHINode>(Add->getOperand(1));
    }
  if (!Phi || Phi->getParent() != L.getHeader())
    return false;
  Value *Next = Phi->getIncomingValueForBlock(L.getLoopLatch());
  return (Checked == Phi || Checked == Next) &&
         jeandle::getConstantAddStep(Next, Phi) &&
         jeandle::backedgeCountProvablyLessThan(L, UINT32_MAX, SE);
}

const char *jeandle::SafepointLoopAnalysis::getCountedSourceTag(Loop &L) const {
  if (getLoopStripMiningIter() || LoweredLVI || !ShortLoopCache.lookup(&L))
    return nullptr;
  return L.isInnermost() && LongNests.contains(&L) ? Metadata::BoundedLong
                                                   : Metadata::IntCounted;
}

bool jeandle::SafepointLoopAnalysis::isExempt(Loop &L) {
  if (isNativeIntrinsicLoop(L))
    return true;
  if (isMarkedStripMinedInner(L) && isInnermostJavaLoop(L) &&
      hasBoundedBatchTripCount(L, getBatchTripCountLimit(L)))
    return true;
  if (!getLoopStripMiningIter()) {
    // A narrowed counter still belongs to its original long batch.
    if (findOptionMDForLoop(&L, Metadata::LongCountedInner))
      return false;
    auto [It, Inserted] = ShortLoopCache.try_emplace(&L, false);
    if (!Inserted)
      return It->second;
    // Keep the counted-loop exemption for leaves. For Java nests,
    // independent bounds on the children do not bound the total work.
    // Propagate the origin through short nests and through IV narrowing.
    if (!checkLoop(L))
      return false;
    bool Mixed = false;
    for (Loop *Child : L.getSubLoops()) {
      if (!isExempt(*Child))
        return false;
      Mixed |= LongNests.contains(Child) ||
               findOptionMDForLoop(Child, Metadata::LongCountedInner);
    }
    if (!isInnermostJavaLoop(L) && !getBoundedNestWork(L))
      return false;
    bool LoweredInt = LoweredLVI && hasIntCountedOrigin(L.getLoopID());
    bool Counted =
        isIntCountedLoop(L, *this, LoweredLVI != nullptr, LoweredInt) ||
        (LoweredInt &&
         (loopWithinPollBudget(L, SE) ||
          (L.getLatchCmpInst() && !L.getLatchCmpInst()->isEquality() &&
           isBoundedLongLoop(L, SE)) ||
          getAlignedPrefixTrips(L, *LoweredLVI, *this, UINT32_MAX)));
    // Source metadata distinguishes Java long loops from native scans
    // introduced by lowering. Recompute the bound on the current IR.
    if (!Counted && !LoweredInt && isInnermostJavaLoop(L) &&
        (!LoweredLVI || getIntLoopAttribute(&L, Metadata::BoundedLong) == 1) &&
        isBoundedLongLoop(L, SE)) {
      LongNests.insert(&L);
      Counted = true;
    }
    if (Counted &&
        (Mixed || getIntLoopAttribute(&L, Metadata::BoundedLong) == 1))
      LongNests.insert(&L);
    ShortLoopCache[&L] = Counted;
    return Counted;
  }
  if (!isInnermostJavaLoop(L))
    return getBoundedNestWork(L) != 0;
  auto [It, Inserted] = ShortLoopCache.try_emplace(&L, false);
  if (Inserted && checkLoop(L))
    It->second =
        loopWithinPollBudget(L, SE) || (LoweredLVI && getBoundedNestWork(L));
  return It->second;
}

bool jeandle::SafepointLoopAnalysis::hasIndependentCoverage(
    Loop &L, const RequiredPolls &Excluded) {
  return checkLoop(L) &&
         scanBackedgePaths(L, Work, nullptr, &Excluded, nullptr,
                           &PendingPolls) &&
         !Work.exhausted();
}

void jeandle::SafepointLoopAnalysis::excludePlannedPolls(Loop &L) {
  if (!L.getParentLoop())
    return;
  for (BasicBlock *BB : L.blocks())
    for (Instruction &I : *BB)
      if (isSafepointPoll(I))
        PendingPolls.insert(cast<CallInst>(&I));
}

void jeandle::dropSourceTripCount(Loop &L) {
  if (findOptionMDForLoop(&L, LLVMLoopEstimatedTripCount))
    L.setLoopID(makePostTransformationMetadata(
        L.getHeader()->getContext(), L.getLoopID(),
        {LLVMLoopEstimatedTripCount}, {}));
}

bool jeandle::SafepointLoopAnalysis::retainPolls(Loop &L,
                                                 RequiredPolls &Retained) {
  if (!checkLoop(L))
    return false;
  if (isExempt(L))
    return !Work.exhausted();
  // Descendant polls already retained for their own backedges may cover all
  // parent paths. In particular, a necessarily entered child can make every
  // poll owned by its parent redundant.
  if (scanBackedgePaths(L, Work, &Retained))
    return !Work.exhausted();
  // Prefer a dominating poll that an ancestor cannot do without even when
  // every other source poll remains. This preserves an early header poll
  // when a later latch poll would miss an ancestor's zero-trip child exit.
  RequiredPolls Preferred;
  for (BasicBlock *BB : L.blocks()) {
    if (LI.getLoopFor(BB) != &L)
      continue;
    if (!Work.spend(BB->size()))
      return false;
    for (Instruction &I : *BB) {
      if (!isSafepointPoll(I))
        continue;
      auto *Poll = cast<CallInst>(&I);
      RequiredPolls Excluded{Poll};
      for (Loop *Parent = L.getParentLoop(); Parent;
           Parent = Parent->getParentLoop())
        if (!isExempt(*Parent) && !hasIndependentCoverage(*Parent, Excluded)) {
          Preferred.insert(Poll);
          break;
        }
    }
  }
  if (CallInst *Keeper = findKeepOne(L, LI, DT, Preferred)) {
    if (Work.exhausted())
      return false;
    Retained.insert(Keeper);
    return true;
  }
  RequiredPolls Selected;
  if (!scanBackedgePaths(L, Work, nullptr, nullptr, &Selected) ||
      Work.exhausted())
    return false;
  Retained.insert_range(Selected);
  return true;
}

bool jeandle::AncestorPollRequirements::isRequired(const CallInst &Poll,
                                                   DominatorTree &DT) const {
  return !Complete || Polls.contains(&Poll);
}

jeandle::AncestorPollRequirements
jeandle::computeAncestorPollRequirements(Loop &L, SafepointLoopAnalysis &A) {
  AncestorPollRequirements Requirements;
  if (!A.checkLoop(L)) {
    Requirements.Complete = false;
    return Requirements;
  }
  RequiredPolls Excluded;
  for (BasicBlock *BB : L.blocks()) {
    if (!A.Work.spend(BB->size())) {
      Requirements.Complete = false;
      return Requirements;
    }
    for (Instruction &I : *BB)
      if (isSafepointPoll(I))
        Excluded.insert(cast<CallInst>(&I));
  }
  for (Loop *Ancestor = L.getParentLoop(); Ancestor;
       Ancestor = Ancestor->getParentLoop()) {
    if (!A.isExempt(*Ancestor) &&
        !A.hasIndependentCoverage(*Ancestor, Excluded)) {
      Requirements.Polls.insert_range(Excluded);
      break;
    }
  }
  Requirements.Complete = !A.Work.exhausted();
  return Requirements;
}

// Phase 2 keeper selection (C2 remove_safepoints keep_one idom-path keeper).
// The latch-closest poll this loop owns on the dominator chain, preferring one
// required by an ancestor (it must survive anyway); otherwise any dominating
// poll. Returns null if the loop has no single-latch keeper.
CallInst *llvm::jeandle::findKeepOne(Loop &L, LoopInfo &LI, DominatorTree &DT,
                                     const RequiredPolls &Required) {
  BasicBlock *Latch = L.getLoopLatch();
  if (!Latch)
    return nullptr;
  // Prefer an ancestor-required keeper; otherwise take any dominating poll.
  // Walk the dominator chain latch-up through the header (a header poll is a
  // valid keeper — the header dominates the latch).
  for (bool RequiredOnly : {true, false}) {
    for (BasicBlock *BB = Latch; BB && L.contains(BB);
         BB = getIDomBlock(DT, BB)) {
      if (LI.getLoopFor(BB) != &L)
        continue;
      for (Instruction &I : llvm::reverse(*BB)) {
        if (!jeandle::isSafepointPoll(I))
          continue;
        auto *P = cast<CallInst>(&I);
        if (RequiredOnly && !Required.contains(P))
          continue;
        return P;
      }
    }
  }
  return nullptr;
}

static bool memoryStateMatchesBackedge(CallInst *Poll, Loop *L,
                                       BasicBlock *Header, BasicBlock *Latch,
                                       MemorySSA &MSSA) {
  MemoryAccess *PollAccess = MSSA.getMemoryAccess(Poll);
  if (!PollAccess)
    return false;

  assert(isa<MemoryDef>(PollAccess) && "safepoint poll must be a MemoryDef");

  MemoryPhi *HeaderMemory = MSSA.getMemoryAccess(Header);
  if (HeaderMemory) {
    if (HeaderMemory->getBasicBlockIndex(Latch) < 0)
      return false;
    return HeaderMemory->getIncomingValueForBlock(Latch) == PollAccess;
  }

  // With no loop-header MemoryPhi, only a MemoryUse can be loop-invariant.
  return false;
}

static bool isUnmodeledRelocationHazard(const Instruction &I, MemorySSA &MSSA) {
  if (I.isDebugOrPseudoInst() || I.isLifetimeStartOrEnd())
    return false;
  return I.mayHaveSideEffects() && !MSSA.getMemoryAccess(&I);
}

// Walk backward from the latch and stop at the poll block. Since the poll block
// dominates the latch, this visits exactly the current-iteration paths that can
// still reach the backedge and ignores side-exit-only paths.
static bool hasNoUnmodeledRelocationHazardAfterPoll(CallInst *Poll, Loop *L,
                                                    BasicBlock *Latch,
                                                    MemorySSA &MSSA) {
  BasicBlock *PollBB = Poll->getParent();
  SmallVector<BasicBlock *, 8> Worklist{Latch};
  SmallPtrSet<BasicBlock *, 16> Visited;
  bool ReachedPoll = false;

  while (!Worklist.empty()) {
    BasicBlock *BB = Worklist.pop_back_val();
    if (!Visited.insert(BB).second)
      continue;
    if (!L->contains(BB))
      return false;

    if (BB == PollBB) {
      ReachedPoll = true;
      for (auto It = std::next(Poll->getIterator()), End = BB->end(); It != End;
           ++It)
        if (isUnmodeledRelocationHazard(*It, MSSA))
          return false;
      continue;
    }

    for (Instruction &I : *BB)
      if (isUnmodeledRelocationHazard(I, MSSA))
        return false;

    for (BasicBlock *Pred : predecessors(BB)) {
      if (!L->contains(Pred))
        return false;
      Worklist.push_back(Pred);
    }
  }
  return ReachedPoll;
}

bool llvm::jeandle::canRelocateSafepointPoll(CallInst &Poll, Loop &L,
                                             MemorySSA &MSSA) {
  BasicBlock *Latch = L.getLoopLatch();
  return Latch && L.contains(Poll.getParent()) &&
         MSSA.getDomTree().dominates(&Poll, Latch->getTerminator()) &&
         memoryStateMatchesBackedge(&Poll, &L, L.getHeader(), Latch, MSSA) &&
         hasNoUnmodeledRelocationHazardAfterPoll(&Poll, &L, Latch, MSSA);
}
