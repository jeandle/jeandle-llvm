//===- CheckOptimization.cpp - Java checks --------------------------------===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "llvm/Transforms/Jeandle/CheckOptimization.h"
#include "llvm/ADT/DenseMap.h"
#include "llvm/ADT/STLFunctionalExtras.h"
#include "llvm/ADT/ScopeExit.h"
#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/Analysis/AssumptionCache.h"
#include "llvm/Analysis/BlockFrequencyInfo.h"
#include "llvm/Analysis/DomTreeUpdater.h"
#include "llvm/Analysis/GuardUtils.h"
#include "llvm/Analysis/Jeandle/PartialEscapeUtils.h"
#include "llvm/Analysis/LoopInfo.h"
#include "llvm/Analysis/OptimizationRemarkEmitter.h"
#include "llvm/Analysis/ScalarEvolution.h"
#include "llvm/Analysis/ScalarEvolutionExpressions.h"
#include "llvm/Analysis/SimplifyQuery.h"
#include "llvm/Analysis/ValueTracking.h"
#include "llvm/IR/Constants.h"
#include "llvm/IR/Dominators.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/IntrinsicInst.h"
#include "llvm/IR/Jeandle/Attributes.h"
#include "llvm/IR/Jeandle/Deoptimization.h"
#include "llvm/IR/Jeandle/JeandleUtils.h"
#include "llvm/IR/Jeandle/Metadata.h"
#include "llvm/IR/Jeandle/OopCast.h"
#include "llvm/IR/Module.h"
#include "llvm/IR/PatternMatch.h"
#include "llvm/IR/ProfDataUtils.h"
#include "llvm/IR/ValueHandle.h"
#include "llvm/Support/CommandLine.h"
#include "llvm/Transforms/InstCombine/InstCombine.h"
#include "llvm/Transforms/Jeandle/AffineCheckVersioning.h"
#include "llvm/Transforms/Jeandle/ArrayLengthOptimization.h"
#include "llvm/Transforms/Jeandle/CheckFacts.h"
#include "llvm/Transforms/Jeandle/CheckReadiness.h"
#include "llvm/Transforms/Jeandle/ConstrainedMainChecks.h"
#include "llvm/Transforms/Jeandle/InvariantTypeCheckOptimization.h"
#include "llvm/Transforms/Jeandle/JeandleTransformUtils.h"
#include "llvm/Transforms/Jeandle/LoopCheckAnchors.h"
#include "llvm/Transforms/Jeandle/SafepointBudgetStripMining.h"
#include "llvm/Transforms/Jeandle/SafepointUtils.h"
#include "llvm/Transforms/Scalar/ConstraintElimination.h"
#include "llvm/Transforms/Scalar/EarlyCSE.h"
#include "llvm/Transforms/Scalar/GuardWidening.h"
#include "llvm/Transforms/Scalar/IndVarSimplify.h"
#include "llvm/Transforms/Scalar/InductiveRangeCheckElimination.h"
#include "llvm/Transforms/Scalar/InstSimplifyPass.h"
#include "llvm/Transforms/Scalar/LICM.h"
#include "llvm/Transforms/Scalar/LoopPassManager.h"
#include "llvm/Transforms/Scalar/LoopPredication.h"
#include "llvm/Transforms/Scalar/LoopRotation.h"
#include "llvm/Transforms/Scalar/LowerWidenableCondition.h"
#include "llvm/Transforms/Scalar/SimpleLoopUnswitch.h"
#include "llvm/Transforms/Scalar/SimplifyCFG.h"
#include "llvm/Transforms/Utils/BasicBlockUtils.h"
#include "llvm/Transforms/Utils/Cloning.h"
#include "llvm/Transforms/Utils/LCSSA.h"
#include "llvm/Transforms/Utils/Local.h"
#include "llvm/Transforms/Utils/LoopPeel.h"
#include "llvm/Transforms/Utils/LoopSimplify.h"
#include "llvm/Transforms/Utils/LoopUtils.h"
#include "llvm/Transforms/Utils/UnrollLoop.h"
#include <iterator>

using namespace llvm;
using namespace llvm::PatternMatch;

static cl::opt<bool>
    OptimizeChecks("jeandle-optimize-checks", cl::init(true), cl::Hidden,
                   cl::desc("Enable Jeandle's early and late Java null and "
                            "array bounds check transforms"));

static cl::opt<bool> CheckUnrollPolicy(
    "jeandle-check-loop-unroll-policy", cl::init(true), cl::Hidden,
    cl::desc("Account for short and non-counted array loops when unrolling"));

static cl::opt<bool> LateCheckOptimization(
    "jeandle-late-check-optimization", cl::init(true), cl::Hidden,
    cl::desc("Revisit array checks after counted safepoint polls are removed"));

bool jeandle::canCloneCheckCall(const CallBase &CB) {
  return !CB.cannotDuplicate() && !CB.isConvergent() &&
         !CB.hasFnAttr(jeandle::Attribute::StatepointID);
}

jeandle::CheckGrowthBudget::CheckGrowthBudget(Function &F)
    : F(F), Instructions(F.getInstructionCount()) {}

bool jeandle::CheckGrowthBudget::fits(uint64_t AddedIR, uint64_t AddedState) {
  if (Instructions + AddedIR > MaxInstructions)
    return false;
  if (!AddedState)
    return true;
  if (!State) {
    State = 0;
    for (Instruction &I : instructions(F))
      if (auto *CB = dyn_cast<CallBase>(&I))
        *State += CB->getNumTotalBundleOperands();
  }
  return *State + AddedState <= MaxStateOperands;
}

// Predication can leave behind an assume of the last lane's bounds check.
// Once IR optimizations finish, keeping that use makes loop strength
// reduction bias the IV towards the last lane and compute a separate
// exit expression on every iteration.
PreservedAnalyses DropLoweredRangeAssumes::run(Module &M,
                                               ModuleAnalysisManager &AM) {
  auto *Assume = Intrinsic::getDeclarationIfExists(&M, Intrinsic::assume);
  if (!Assume || Assume->use_empty())
    return PreservedAnalyses::all();

  auto &FAM = AM.getResult<FunctionAnalysisManagerModuleProxy>(M).getManager();
  bool Changed = false;
  for (User *U : make_early_inc_range(Assume->users())) {
    auto *AI = dyn_cast<AssumeInst>(U);
    if (!AI || AI->hasOperandBundles())
      continue;
    auto *Cmp = dyn_cast<ICmpInst>(AI->getArgOperand(0));
    if (!Cmp || !Cmp->hasOneUse() ||
        !Cmp->getMetadata(jeandle::Metadata::RangeCheck))
      continue;
    if (auto *AC = FAM.getCachedResult<AssumptionAnalysis>(*AI->getFunction()))
      AC->unregisterAssumption(AI);
    AI->eraseFromParent();
    Cmp->eraseFromParent();
    Changed = true;
  }
  return Changed ? PreservedAnalyses::none() : PreservedAnalyses::all();
}

bool llvm::isJavaCheckBranch(const BranchInst &BI) {
  if (!BI.isConditional() || isa<Constant>(BI.getCondition()))
    return false;
  // A rewritten branch may retain its old metadata after the actual check
  // folds away. Match the source on the comparison still feeding the branch.
  for (StringRef Kind :
       {jeandle::Metadata::NullCheck, jeandle::Metadata::RangeCheck}) {
    MDNode *Origin = BI.getMetadata(Kind);
    if (!Origin)
      continue;
    auto IsSource = [&](Value *V) {
      auto *Cmp = dyn_cast<ICmpInst>(V);
      return Cmp && Cmp->getMetadata(Kind) == Origin;
    };
    Value *X, *Y;
    if (IsSource(BI.getCondition()) ||
        (match(BI.getCondition(), m_LogicalAnd(m_Value(X), m_Value(Y))) &&
         (IsSource(X) || IsSource(Y))))
      return true;
  }

  // CFG cleanup can rebuild a check without copying its metadata. Require
  // both the expected predicate and a direct recovery edge. A Java branch
  // can enter ordinary code that happens to deoptimize at a later bytecode.
  const auto *Cmp = dyn_cast<ICmpInst>(BI.getCondition());
  if (!Cmp)
    return false;
  using Deopt = jeandle::Deoptimization;
  for (unsigned Fail : {0u, 1u}) {
    const BasicBlock *Succ = BI.getSuccessor(Fail);
    auto *Call = Succ->getTerminatingDeoptimizeCall();
    if (!Call || Call->arg_empty() ||
        Succ->getFirstNonPHIIt() != Call->getIterator())
      continue;
    auto *Request = dyn_cast<ConstantInt>(Call->getArgOperand(0));
    if (!Request || !Request->getType()->isIntegerTy(32) ||
        !Request->isNegative())
      continue;
    unsigned Reason =
        ~uint32_t(Request->getZExtValue()) >> Deopt::_reason_shift;
    auto PassPred =
        Fail == 1 ? Cmp->getPredicate() : Cmp->getInversePredicate();
    if (Reason == Deopt::Reason_range_check &&
        (PassPred == ICmpInst::ICMP_ULT || PassPred == ICmpInst::ICMP_UGT))
      return true;
    if (Reason == Deopt::Reason_null_check && PassPred == ICmpInst::ICMP_NE &&
        (isa<ConstantPointerNull>(Cmp->getOperand(0)) ||
         isa<ConstantPointerNull>(Cmp->getOperand(1))))
      return true;
  }
  return false;
}

// Prove shifted indices while the counted recurrence is still shared.
// Profile-driven peeling otherwise copies the access into straight-line
// blocks and gives the residual induction a different starting value.
bool llvm::foldProfiledLoopRangeChecks(Function &F,
                                       FunctionAnalysisManager &FAM,
                                       unsigned MaxTripCount) {
  if (!OptimizeChecks || !F.hasProfileData() ||
      F.getInstructionCount() > jeandle::CheckGrowthBudget::MaxInstructions ||
      !F.getParent()->getNamedMetadata(
          jeandle::Metadata::JavaMethodCompilation))
    return false;
  SmallVector<ICmpInst *, 8> Checks;
  for (Loop *L : FAM.getResult<LoopAnalysis>(F).getLoopsInPreorder()) {
    if (!L->isInnermost() ||
        getLoopEstimatedTripCount(L).value_or(UINT_MAX) > MaxTripCount)
      continue;
    for (BasicBlock *BB : L->blocks())
      for (Instruction &I : *BB) {
        auto *Cmp = dyn_cast<ICmpInst>(&I);
        if (!Cmp || !Cmp->getType()->isIntegerTy(1) ||
            Cmp->getPredicate() != ICmpInst::ICMP_ULT ||
            !Cmp->getMetadata(jeandle::Metadata::RangeCheck) ||
            !L->isLoopInvariant(Cmp->getOperand(1)))
          continue;
        Value *X, *Y;
        if (!match(Cmp->getOperand(0), m_Add(m_Value(X), m_Value(Y))))
          continue;
        if (L->isLoopInvariant(X))
          std::swap(X, Y);
        auto *IV = dyn_cast<PHINode>(X);
        if (IV && IV->getParent() == L->getHeader() && L->isLoopInvariant(Y) &&
            Checks.size() < 16)
          Checks.push_back(Cmp);
      }
  }
  if (Checks.empty())
    return false;
  auto &DT = FAM.getResult<DominatorTreeAnalysis>(F);
  auto &AC = FAM.getResult<AssumptionAnalysis>(F);
  auto &SE = FAM.getResult<ScalarEvolutionAnalysis>(F);
  llvm::erase_if(Checks, [&](ICmpInst *Cmp) {
    return !jeandle::proveUnsignedLessThan(
        Cmp->getOperand(0), Cmp->getOperand(1), Cmp, DT, AC, &SE);
  });
  for (ICmpInst *Cmp : Checks)
    Cmp->replaceAllUsesWith(ConstantInt::getTrue(F.getContext()));
  return !Checks.empty();
}

// The latch of a strip-mined scan has no trip profile when the scan may
// stop early. The profile of the side exit itself still describes how
// often we have to leave a partially processed group of elements.
static bool isColdExitScan(Loop &L) {
  if (L.getNumBlocks() != 2 || L.getHeader()->getParent()->hasOptSize() ||
      !jeandle::isMarkedStripMinedInner(L) ||
      jeandle::getBatchTripCountLimit(L) < 32 || !L.isLoopSimplifyForm())
    return false;
  // Leave check failures to the regular unroller. Its deopt handling can
  // already choose a larger factor, for example on a reference array.
  auto *Exit = dyn_cast<BranchInst>(L.getHeader()->getTerminator());
  auto *Latch = dyn_cast<BranchInst>(L.getLoopLatch()->getTerminator());
  if (!Exit || !Exit->isConditional() || !Latch || !Latch->isConditional() ||
      !L.isLoopExiting(L.getHeader()) || !L.isLoopExiting(L.getLoopLatch()) ||
      hasBranchWeightOrigin(*Exit) || isJavaCheckBranch(*Exit))
    return false;
  uint64_t Stop, Continue;
  if (!extractBranchWeights(*Exit, Stop, Continue))
    return false;
  if (L.contains(Exit->getSuccessor(0)))
    std::swap(Stop, Continue);
  // At most one stop per sixteen full four-lane groups.
  if (!Continue || Stop > Continue / 64)
    return false;

  // Commoning two reads of the same element can drop array.access.
  // Require a read through a varying Java heap address in either case.
  bool ReadsHeap = false;
  unsigned Size = 0;
  for (BasicBlock *BB : L.blocks()) {
    if (BB->getTerminator()->getMetadata("loop_constrainer.loop.clone"))
      return false;
    for (Instruction &I : *BB) {
      if (++Size > 20)
        return false;
      if (auto *Load = dyn_cast<LoadInst>(&I)) {
        if (!Load->isUnordered())
          return false;
        Value *Ptr = Load->getPointerOperand();
        ReadsHeap |=
            jeandle::isWideOopType(Ptr->getType()) && !L.isLoopInvariant(Ptr);
      } else if (auto *AI = dyn_cast<AssumeInst>(&I)) {
        if (AI->hasOperandBundles() || !jeandle::canCloneCheckCall(*AI))
          return false;
      } else if (isa<CallBase>(I) || I.mayHaveSideEffects() ||
                 I.mayReadOrWriteMemory()) {
        return false;
      }
    }
  }
  return ReadsHeap;
}

static bool unrollColdExitScan(Loop &L, FunctionAnalysisManager &FAM,
                               jeandle::CheckGrowthBudget &Growth) {
  constexpr unsigned Factor = 4;
  // Include a scalar remainder and its dispatch in the growth estimate.
  unsigned Cost =
      Factor * (L.getHeader()->size() + L.getLoopLatch()->size()) + 16;
  if (!Growth.fits(Cost, 0))
    return false;
  Function &F = *L.getHeader()->getParent();
  auto &DT = FAM.getResult<DominatorTreeAnalysis>(F);
  if (!L.isLCSSAForm(DT))
    return false;
  auto &SE = FAM.getResult<ScalarEvolutionAnalysis>(F);
  unsigned Max = SE.getSmallConstantMaxTripCount(&L);
  if ((Max && Max < 32) ||
      isa<SCEVCouldNotCompute>(SE.getExitCount(&L, L.getLoopLatch())))
    return false;
  // The standard runtime unroller normally requires the side exit to
  // deoptimize. A profiled rare break is also predictable. Let LLVM split
  // the remainder and update the live-out values for every exit.
  UnrollLoopOptions Options{};
  Options.Count = Factor;
  Options.Runtime = true;
  Options.RuntimeUnrollMultiExit = true;
  Options.SCEVExpansionBudget = 16;
  auto Result = UnrollLoop(&L, Options, &FAM.getResult<LoopAnalysis>(F), &SE,
                           &DT, &FAM.getResult<AssumptionAnalysis>(F),
                           &FAM.getResult<TargetIRAnalysis>(F),
                           &FAM.getResult<OptimizationRemarkEmitterAnalysis>(F),
                           /*PreserveLCSSA=*/true);
  if (Result == LoopUnrollResult::Unmodified)
    return false;
  if (Result == LoopUnrollResult::PartiallyUnrolled)
    L.setLoopAlreadyUnrolled();
  Growth.charge(Cost, 0);
  return true;
}

PreservedAnalyses CheckLoopUnrollPolicy::run(Function &F,
                                             FunctionAnalysisManager &FAM) {
  if (!OptimizeChecks || !CheckUnrollPolicy || F.isDeclaration() ||
      F.hasOptNone() ||
      F.getInstructionCount() > jeandle::CheckGrowthBudget::MaxInstructions ||
      !F.getParent()->getNamedMetadata(
          jeandle::Metadata::JavaMethodCompilation))
    return PreservedAnalyses::all();
  auto &LI = FAM.getResult<LoopAnalysis>(F);
  ScalarEvolution *SE = nullptr;
  jeandle::CheckGrowthBudget Growth(F);
  unsigned Visited = 0;
  SmallVector<Loop *, 4> Scans;
  for (Loop *L : LI.getLoopsInPreorder()) {
    if (++Visited > 128)
      break;
    if (!L->isInnermost() || !L->getLoopLatch())
      continue;
    // A long batch can include both full chunks and a short tail. Leave
    // its unroll factor to LLVM even when the mean trip count is small.
    MDNode *ID = L->getLoopID();
    if (ID && any_of(drop_begin(ID->operands()), [](const MDOperand &Op) {
          auto *Node = dyn_cast_or_null<MDNode>(Op);
          auto *Name = Node && Node->getNumOperands()
                           ? dyn_cast<MDString>(Node->getOperand(0))
                           : nullptr;
          if (!Name)
            return false;
          StringRef Kind = Name->getString();
          return Kind == jeandle::Metadata::LongCountedInner ||
                 Kind.starts_with("llvm.loop.unroll.") ||
                 Kind == "llvm.loop.disable_nonforced";
        }))
      continue;
    auto Trips = getLoopEstimatedTripCount(L);
    if (!Trips) {
      if (isColdExitScan(*L))
        Scans.push_back(L);
      continue;
    }
    bool ArrayAccess = false, LeafTraversal = true;
    unsigned Instructions = 0;
    uint64_t StateOperands = 0;
    bool Residual = false;
    for (BasicBlock *BB : L->blocks()) {
      Residual |= BB->getTerminator()->getMetadata(
                      "loop_constrainer.loop.clone") != nullptr;
      for (Instruction &I : *BB) {
        ++Instructions;
        ArrayAccess |= I.getMetadata("jeandle.array.access") != nullptr;
        if (auto *Load = dyn_cast<LoadInst>(&I)) {
          LeafTraversal &= Load->isUnordered();
        } else if (auto *CB = dyn_cast<CallBase>(&I)) {
          StateOperands += CB->getNumTotalBundleOperands();
          auto *Callee = CB->getCalledFunction();
          LeafTraversal &= isa<CallInst>(CB) && Callee &&
                           Callee->getName() == "jeandle.safepoint_poll";
        } else {
          LeafTraversal &= !I.mayHaveSideEffects() && !I.mayReadOrWriteMemory();
        }
      }
    }
    if (!ArrayAccess || Instructions > 80)
      continue;
    if (!SE)
      SE = &FAM.getResult<ScalarEvolutionAnalysis>(F);
    if (SE->getSmallConstantTripCount(L))
      continue;
    bool Counted = !isa<SCEVCouldNotCompute>(SE->getBackedgeTakenCount(L));
    // With another exit (e.g. a retained bounds check), unrolling can
    // replicate the exit test as well as the access. Avoid the dispatch
    // and remainder for up to two groups of eight in that case.
    // For checked IRCE clones a new latch can carry the poll interval as
    // its weight, which overestimates the number of remaining iterations.
    // OSR resumes an invocation selected by its backedge activity. The
    // average over earlier calls does not estimate its remaining work.
    bool DisableRuntime =
        Residual ||
        (Counted && !F.hasFnAttribute(jeandle::Attribute::OSREntry) &&
         (*Trips <= 8 || (*Trips <= 16 && !L->getExitingBlock())));
    if (!DisableRuntime && (!LeafTraversal || *Trips < 16 || Counted))
      continue;
    // A short runtime loop otherwise pays for both unroll dispatch and an
    // epilogue after its checks have disappeared. Non-counted read-only
    // traversals can instead share invariant loads across two iterations;
    // the standard unroller owns legality, early exits and poll duplication.
    SmallVector<Metadata *, 8> MDs(1, nullptr);
    if (ID)
      append_range(MDs, drop_begin(ID->operands()));
    auto &C = F.getContext();
    if (DisableRuntime) {
      MDs.push_back(
          MDNode::get(C, MDString::get(C, "llvm.loop.unroll.runtime.disable")));
    } else {
      if (!Growth.fits(Instructions, StateOperands))
        continue;
      Growth.charge(Instructions, StateOperands);
      Metadata *Count[] = {
          MDString::get(C, "llvm.loop.unroll.count"),
          ConstantAsMetadata::get(ConstantInt::get(Type::getInt32Ty(C), 2))};
      MDs.push_back(MDNode::get(C, Count));
    }
    auto *NewID = MDNode::getDistinct(C, MDs);
    NewID->replaceOperandWith(0, NewID);
    L->setLoopID(NewID);
  }
  // Only mutate the CFG after the metadata walk. These innermost loops
  // are disjoint and UnrollLoop updates LI, DT, SE and the assumption cache.
  bool Unrolled = false;
  for (Loop *L : Scans)
    Unrolled |= unrollColdExitScan(*L, FAM, Growth);
  return Unrolled ? PreservedAnalyses::none() : PreservedAnalyses::all();
}

namespace {
// Lowering a widenable latch can leave the induction test in the header.
// IRCE needs the test on the backedge to split out the checked post-loop.
class RotateCheckedLoop : public PassInfoMixin<RotateCheckedLoop> {
public:
  PreservedAnalyses run(Loop &L, LoopAnalysisManager &AM,
                        LoopStandardAnalysisResults &AR, LPMUpdater &U) {
    BasicBlock *Latch = L.getLoopLatch();
    if (!L.isInnermost() || !Latch || !Latch->getSingleSuccessor() ||
        !L.isLoopExiting(L.getHeader()))
      return PreservedAnalyses::all();
    for (BasicBlock *BB : L.blocks()) {
      auto *BI = dyn_cast<BranchInst>(BB->getTerminator());
      if (BB != L.getHeader() && BI && L.isLoopExiting(BB) &&
          isJavaCheckBranch(*BI))
        return LoopRotatePass().run(L, AM, AR, U);
    }
    return PreservedAnalyses::all();
  }
};

// LFTR can replace ordered loop exits with equality. A unit-step recurrence
// reaches its limit before wrapping when its entry value is on the ordered
// side and the check executes before every backedge. Restore that form for
// predication and range-check elimination without changing other cmp users.
class PrepareLoopCheckExits : public PassInfoMixin<PrepareLoopCheckExits> {
public:
  PreservedAnalyses run(Function &F, FunctionAnalysisManager &FAM) {
    auto &LI = FAM.getResult<LoopAnalysis>(F);
    auto &SE = FAM.getResult<ScalarEvolutionAnalysis>(F);
    auto &DT = FAM.getResult<DominatorTreeAnalysis>(F);
    struct Rewrite {
      BranchInst *Branch;
      Value *IV, *Limit;
      ICmpInst::Predicate Predicate;
      const char *Name;
      Instruction *ClampPoint = nullptr;
    };
    SmallVector<std::pair<Loop *, BranchInst *>, 8> Candidates;
    SmallPtrSet<Loop *, 32> EligibleLoops;
    SmallVector<Rewrite, 8> Rewrites;
    unsigned Visited = 0;
    for (Loop *L : LI.getLoopsInPreorder()) {
      if (++Visited > 128)
        break;
      BasicBlock *Latch = L->getLoopLatch();
      if (!Latch || !L->getLoopPredecessor())
        continue;
      EligibleLoops.insert(L);
      if (auto *BI = dyn_cast<BranchInst>(Latch->getTerminator()))
        Candidates.emplace_back(L, BI);
    }
    for (BasicBlock &BB : F) {
      if (Candidates.size() == 256)
        break;
      Loop *L = LI.getLoopFor(&BB);
      if (!L || !EligibleLoops.contains(L) || &BB == L->getLoopLatch() ||
          !DT.dominates(&BB, L->getLoopLatch()))
        continue;
      auto *BI = dyn_cast<BranchInst>(BB.getTerminator());
      auto *Cmp = BI && BI->isConditional()
                      ? dyn_cast<ICmpInst>(BI->getCondition())
                      : nullptr;
      if (!Cmp || !Cmp->isEquality() ||
          !Cmp->getOperand(0)->getType()->isIntegerTy())
        continue;
      unsigned Continue = Cmp->getPredicate() == ICmpInst::ICMP_NE ? 0 : 1;
      BasicBlock *Fail = BI->getSuccessor(1 - Continue);
      if (!L->contains(BI->getSuccessor(Continue)) || L->contains(Fail) ||
          !Fail->getTerminatingDeoptimizeCall())
        continue;
      Candidates.emplace_back(L, BI);
    }
    for (auto [L, BI] : Candidates) {
      auto *Cmp = BI->isConditional() ? dyn_cast<ICmpInst>(BI->getCondition())
                                      : nullptr;
      if (Cmp && BI->getParent() == L->getLoopLatch() && Cmp->isRelational()) {
        // A nonnegative narrow update cannot reach UINT_MAX. Saturating a
        // wider upper bound there preserves a strict comparison for every
        // defined update, including an end above the entire narrow domain.
        auto Pred = Cmp->getPredicate();
        Value *Next = Cmp->getOperand(0), *Limit = Cmp->getOperand(1);
        if (L->isLoopInvariant(Next)) {
          std::swap(Next, Limit);
          Pred = ICmpInst::getSwappedPredicate(Pred);
        }
        auto *Ext = dyn_cast<ZExtInst>(Next);
        bool ExitOnTrue = BI->getSuccessor(1) == L->getHeader();
        if (ExitOnTrue)
          Pred = ICmpInst::getInversePredicate(Pred);
        if (Ext && Ext->hasNonNeg() && Ext->getSrcTy()->isIntegerTy() &&
            L->isLoopInvariant(Limit) && Pred == ICmpInst::ICMP_ULT &&
            BI->getSuccessor(ExitOnTrue ? 1 : 0) == L->getHeader() &&
            !L->contains(BI->getSuccessor(ExitOnTrue ? 0 : 1))) {
          Value *Narrow = Ext->getOperand(0);
          const auto *AR = dyn_cast<SCEVAddRecExpr>(SE.getSCEV(Narrow));
          auto *Point = L->getLoopPredecessor()->getTerminator();
          if (!L->getExitingBlock() && AR && AR->getLoop() == L &&
              AR->isAffine() && AR->getStepRecurrence(SE)->isOne() &&
              DT.dominates(Limit, Point) && jeandle::isCheckValueDefined(Limit))
            Rewrites.push_back(
                {BI, Narrow, Limit,
                 ExitOnTrue ? ICmpInst::ICMP_UGE : ICmpInst::ICMP_ULT,
                 "check.latch", Point});
        }
      }
      if (!Cmp || !Cmp->isEquality() || !L->getLoopPreheader())
        continue;
      // The ordered proof applies only when inequality continues the loop.
      unsigned Continue = Cmp->getPredicate() == ICmpInst::ICMP_NE ? 0 : 1;
      if (!L->contains(BI->getSuccessor(Continue)) ||
          L->contains(BI->getSuccessor(1 - Continue)))
        continue;
      Value *IV = Cmp->getOperand(0), *Limit = Cmp->getOperand(1);
      const SCEV *IVS = SE.getSCEV(IV), *LimitS = SE.getSCEV(Limit);
      if (SE.isLoopInvariant(IVS, L)) {
        std::swap(IV, Limit);
        std::swap(IVS, LimitS);
      }
      auto *AR = dyn_cast<SCEVAddRecExpr>(IVS);
      if (!AR || AR->getLoop() != L || !AR->isAffine() ||
          !SE.isLoopInvariant(LimitS, L))
        continue;
      const SCEV *Step = AR->getStepRecurrence(SE);
      ICmpInst::Predicate Ordered;
      if (Step->isOne()) {
        if (SE.isLoopEntryGuardedByCond(L, ICmpInst::ICMP_ULE, AR->getStart(),
                                        LimitS))
          Ordered = ICmpInst::ICMP_ULT;
        // A signed Java entry test compares the current value, while
        // the latch compares the next. Query the original strict test so
        // SCEV need not infer non-wrapping addition for start + 1.
        else if (BI->getParent() == L->getLoopLatch() &&
                 SE.isLoopEntryGuardedByCond(
                     L, ICmpInst::ICMP_SLT,
                     SE.getMinusSCEV(AR->getStart(), Step), LimitS))
          Ordered = ICmpInst::ICMP_SLT;
        else
          continue;
      } else if (Step->isAllOnesValue()) {
        if (!SE.isLoopEntryGuardedByCond(L, ICmpInst::ICMP_UGE, AR->getStart(),
                                         LimitS))
          continue;
        Ordered = ICmpInst::ICMP_UGT;
      } else {
        continue;
      }
      // Unit steps reach the limit before wrapping in the proved direction.
      // Equality is the complement of that ordered continuation condition.
      if (Cmp->getPredicate() == ICmpInst::ICMP_EQ)
        Ordered = ICmpInst::getInversePredicate(Ordered);
      Rewrites.push_back({BI, IV, Limit, Ordered,
                          BI->getParent() == L->getLoopLatch()
                              ? "check.latch"
                              : "check.range"});
    }
    for (const Rewrite &R : Rewrites) {
      Value *Limit = R.Limit;
      if (R.ClampPoint) {
        IRBuilder<> B(R.ClampPoint);
        unsigned Width = R.IV->getType()->getIntegerBitWidth();
        auto *Max = ConstantInt::get(
            Limit->getType(), APInt::getMaxValue(Width).zext(
                                  Limit->getType()->getIntegerBitWidth()));
        Value *Clamped = B.CreateBinaryIntrinsic(Intrinsic::umin, Limit, Max);
        Limit = B.CreateTrunc(Clamped, R.IV->getType(), "narrow.limit");
      }
      auto *Cmp = new ICmpInst(R.Branch->getIterator(), R.Predicate, R.IV,
                               Limit, R.Name);
      R.Branch->setCondition(Cmp);
    }
    return Rewrites.empty() ? PreservedAnalyses::all()
                            : PreservedAnalyses::none();
  }
};
} // namespace

void llvm::collectJavaCheckConditions(Function &F,
                                      SmallPtrSetImpl<Value *> &Conditions) {
  SmallVector<Value *, 16> Pending;
  for (BasicBlock &BB : F)
    if (auto *Br = dyn_cast<BranchInst>(BB.getTerminator()))
      if (isJavaCheckBranch(*Br))
        Pending.push_back(Br->getCondition());
  while (!Pending.empty()) {
    Value *V = Pending.pop_back_val();
    if (!Conditions.insert(V).second)
      continue;
    Value *LHS, *RHS;
    if (match(V, m_LogicalAnd(m_Value(LHS), m_Value(RHS))) ||
        match(V, m_LogicalOr(m_Value(LHS), m_Value(RHS)))) {
      Pending.push_back(LHS);
      Pending.push_back(RHS);
    }
  }
}

namespace {

// The producer marks the deoptimization of a null check that may trap, and a
// failure that only deoptimizes stays on the null edge of every branch that
// tests the pointer.
bool deoptAllowsImplicitNullCheck(const BranchInst &BI) {
  if (!BI.isConditional())
    return false;
  auto *Cmp = dyn_cast<ICmpInst>(BI.getCondition());
  if (!Cmp || !Cmp->isEquality() ||
      !Cmp->getOperand(0)->getType()->isPointerTy())
    return false;
  if (!isa<ConstantPointerNull>(Cmp->getOperand(0)) &&
      !isa<ConstantPointerNull>(Cmp->getOperand(1)))
    return false;
  unsigned NullSuccessor = Cmp->getPredicate() == ICmpInst::ICMP_EQ ? 0 : 1;
  auto *Deopt = BI.getSuccessor(NullSuccessor)->getTerminatingDeoptimizeCall();
  return Deopt && Deopt->hasFnAttr(jeandle::Metadata::ImplicitNullCheck);
}

} // namespace

PreservedAnalyses NullCheckElimination::run(Function &F,
                                            FunctionAnalysisManager &FAM) {
  if (!OptimizeChecks || F.isDeclaration() ||
      !F.getParent()->getNamedMetadata(
          jeandle::Metadata::JavaMethodCompilation))
    return PreservedAnalyses::all();
  // Widening and CFG simplification copy a null test without its metadata,
  // and O3 can keep only such a copy. Only the code generator reads the
  // metadata, so it is derived from the permission again here, ahead of a
  // budget that limits code growth only.
  for (BasicBlock &BB : F) {
    auto *BI = dyn_cast<BranchInst>(BB.getTerminator());
    if (!BI || BI->getMetadata(LLVMContext::MD_make_implicit) ||
        !deoptAllowsImplicitNullCheck(*BI))
      continue;
    BI->setMetadata(LLVMContext::MD_make_implicit,
                    MDNode::get(F.getContext(), {}));
  }
  jeandle::CheckGrowthBudget Growth(F);
  if (!Growth.fits(0, 0))
    return PreservedAnalyses::all();

  // Prove the entire slice before changing any uses or CFG edges.
  SmallVector<std::pair<ICmpInst *, bool>, 8> Known;
  SmallVector<std::pair<ICmpInst *, Value *>, 16> Candidates;
  constexpr unsigned MaxQueries = 128;
  struct UseCandidates {
    SmallVector<Use *, 16> First, Additional;
  };
  UseCandidates ConversionUses, OtherUses;
  SmallPtrSet<Value *, 32> Queued;
  auto Queue = [&](Value *V, UseCandidates &Uses) {
    if (Uses.First.size() == MaxQueries || V->use_empty() ||
        !Queued.insert(V).second)
      return;
    bool First = true;
    for (Use &U : V->uses()) {
      if (!isa<Instruction>(U.getUser()))
        continue;
      (First ? Uses.First : Uses.Additional).push_back(&U);
      First = false;
      if (Uses.Additional.size() == MaxQueries)
        break;
    }
  };
  for (BasicBlock &BB : F)
    for (Instruction &I : BB) {
      if (jeandle::isJavaOopType(I.getType())) {
        auto *Cast = dyn_cast<AddrSpaceCastInst>(&I);
        auto *CB = dyn_cast<CallBase>(&I);
        if ((Cast && jeandle::isOopCast(Cast->getSrcTy(), Cast->getDestTy())) ||
            (CB && jeandle::getOopConversionInput(*CB)))
          Queue(&I, ConversionUses);
        else if (isa<PHINode, SelectInst, FreezeInst>(I) ||
                 (isa<GetElementPtrInst>(I) &&
                  cast<GetElementPtrInst>(I).hasAllZeroIndices()))
          Queue(&I, OtherUses);
      }
      auto *Cmp = dyn_cast<ICmpInst>(&I);
      if (!Cmp || !Cmp->isEquality() || Cmp->use_empty())
        continue;
      Value *Pointer = nullptr;
      if (isa<ConstantPointerNull>(Cmp->getOperand(0)))
        Pointer = Cmp->getOperand(1);
      else if (isa<ConstantPointerNull>(Cmp->getOperand(1)))
        Pointer = Cmp->getOperand(0);
      if (Pointer)
        Candidates.emplace_back(Cmp, Pointer);
    }
  // A leaf can be proved null only if the IR tests that very SSA value.
  // Collect its uses after the definitions so casts keep their own priority.
  for (auto [Cmp, Pointer] : Candidates)
    if (jeandle::isJavaOopType(Pointer->getType()) && !isa<Constant>(Pointer))
      Queue(Pointer, OtherUses);
  if (Candidates.empty() && ConversionUses.First.empty() &&
      OtherUses.First.empty())
    return PreservedAnalyses::all();

  auto &NullDT = FAM.getResult<DominatorTreeAnalysis>(F);
  auto &NullAC = FAM.getResult<AssumptionAnalysis>(F);
  jeandle::OopCheckFacts Facts(NullDT, NullAC);
  if (Candidates.size() > MaxQueries) {
    SmallPtrSet<Value *, 32> Conditions;
    collectJavaCheckConditions(F, Conditions);
    std::stable_partition(
        Candidates.begin(), Candidates.end(),
        [&](const auto &C) { return Conditions.contains(C.first); });
    Candidates.truncate(MaxQueries);
  }
  for (auto [Cmp, Pointer] : Candidates) {
    if (Facts.isKnownNull(Pointer, Cmp)) {
      Known.emplace_back(Cmp, Cmp->getPredicate() == ICmpInst::ICMP_EQ);
      continue;
    }
    auto Proof =
        Facts.knownDefinedNonNull(Pointer, Cmp, FAM.getResult<LoopAnalysis>(F));
    if (Proof)
      Known.emplace_back(Cmp, Cmp->getPredicate() == ICmpInst::ICMP_NE);
    else if (Proof.Reason == jeandle::CheckProofReason::Budget)
      FAM.getResult<OptimizationRemarkEmitterAnalysis>(F).emit([&]() {
        return OptimizationRemarkMissed("jeandle-check-facts", "NullBudget",
                                        Cmp)
               << "retained null check: budget";
      });
  }
  SmallVector<std::pair<Use *, Value *>, 16> Replacements;
  // Give each candidate value a proof before spending more of the budget on
  // one value's repeated call and frame-state uses.
  SmallVector<Use *, 16> Uses = std::move(ConversionUses.First);
  auto Append = [&](ArrayRef<Use *> Batch) {
    append_range(Uses, Batch.take_front(MaxQueries - Uses.size()));
  };
  Append(OtherUses.First);
  Append(ConversionUses.Additional);
  Append(OtherUses.Additional);
  for (Use *U : Uses) {
    Value *V = U->get();
    if (Facts.isKnownNull(*U)) {
      Replacements.emplace_back(U, Constant::getNullValue(V->getType()));
      continue;
    }
    Value *Input = jeandle::matchOopConversion(V);
    Value *Original = Input ? jeandle::matchOopConversion(Input) : nullptr;
    if (Original && Original->getType() == V->getType() &&
        Facts.usesCompressedOops() &&
        jeandle::isCheckValueDefined(Original, &NullAC, cast<Instruction>(V),
                                     &NullDT))
      Replacements.emplace_back(U, Original);
  }
  bool Changed = !Known.empty() || !Replacements.empty();
  if (Changed) {
    for (auto [Operand, Replacement] : Replacements) {
      if (Operand->get() == Replacement)
        continue;
      // A proof on an incoming edge holds at the predecessor's terminator.
      // Parallel edges must agree even if only one use fit the query budget.
      if (auto *PN = dyn_cast<PHINode>(Operand->getUser())) {
        BasicBlock *Pred = PN->getIncomingBlock(*Operand);
        if (Pred->getTerminator()->getNumSuccessors() > 1) {
          PN->setIncomingValueForBlock(Pred, Replacement);
          continue;
        }
      }
      Operand->set(Replacement);
    }
    for (auto [Cmp, Result] : Known)
      Cmp->replaceAllUsesWith(ConstantInt::get(Cmp->getType(), Result));
    FAM.invalidate(F, PreservedAnalyses::none());
  }

  struct Edge {
    BasicBlock *Check, *Pred, *Pass;
  };
  SmallVector<Edge, 16> Edges;
  for (BasicBlock &BB : F) {
    auto *BI = dyn_cast<BranchInst>(BB.getTerminator());
    auto *Cmp = BI && BI->isConditional()
                    ? dyn_cast<ICmpInst>(BI->getCondition())
                    : nullptr;
    if (!Cmp || !Cmp->isEquality() || Cmp->getParent() != &BB ||
        Cmp->getNextNode() != BI || BB.isEHPad() || BB.hasAddressTaken() ||
        BB.size() > 8 || pred_size(&BB) < 2)
      continue;
    Value *Pointer = nullptr;
    if (isa<ConstantPointerNull>(Cmp->getOperand(0)))
      Pointer = Cmp->getOperand(1);
    else if (isa<ConstantPointerNull>(Cmp->getOperand(1)))
      Pointer = Cmp->getOperand(0);
    if (!Pointer || !Pointer->getType()->isPointerTy())
      continue;
    auto *PN = dyn_cast<PHINode>(Pointer);
    if (!PN || PN->getParent() != &BB || PN->getNumIncomingValues() > 16)
      continue;
    BasicBlock *Pass =
        BI->getSuccessor(Cmp->getPredicate() == ICmpInst::ICMP_NE ? 0 : 1);
    if (Pass == &BB || BI->getSuccessor(0) == BI->getSuccessor(1))
      continue;

    bool Duplicable = true;
    for (Instruction &I : BB) {
      if (&I == BI)
        continue;
      if (!isa<PHINode>(I) &&
          (I.mayHaveSideEffects() || I.mayReadOrWriteMemory())) {
        Duplicable = false;
        break;
      }
      // Decode is a pure, non-throwing JavaOp at this point. Other calls may
      // carry convergence, deoptimization or duplication obligations.
      if (auto *CB = dyn_cast<CallBase>(&I)) {
        auto *Callee = CB->getCalledFunction();
        if (!Callee || Callee->getName() != "jeandle.decode_heap_oop" ||
            CB->hasOperandBundles() || CB->isConvergent() ||
            CB->cannotDuplicate() || !CB->doesNotAccessMemory()) {
          Duplicable = false;
          break;
        }
      }
      for (Use &U : I.uses()) {
        auto *User = dyn_cast<Instruction>(U.getUser());
        // A same-block PHI reads the previous iteration on its incoming
        // edge. Bypassing the header would also bypass that recurrence.
        if (User && User->getParent() == &BB) {
          // A two-input self-PHI has just one seed. With another
          // backedge, that edge can reset the value carried by the self-edge.
          if (auto *Phi = dyn_cast<PHINode>(User);
              Phi && (Phi != &I || Phi->getNumIncomingValues() != 2)) {
            Duplicable = false;
            break;
          }
          continue;
        }
        auto *Phi = dyn_cast_or_null<PHINode>(User);
        if (!Phi || Phi->getIncomingBlock(U) != &BB ||
            (Phi->getParent() != BI->getSuccessor(0) &&
             Phi->getParent() != BI->getSuccessor(1))) {
          Duplicable = false;
          break;
        }
      }
      if (!Duplicable)
        break;
    }
    if (!Duplicable)
      continue;

    auto &DT = FAM.getResult<DominatorTreeAnalysis>(F);
    auto &AC = FAM.getResult<AssumptionAnalysis>(F);
    for (unsigned Idx = 0; Idx < PN->getNumIncomingValues(); ++Idx) {
      BasicBlock *Pred = PN->getIncomingBlock(Idx);
      // Only bypass checks on existing natural-loop backedges. This cannot
      // create an additional loop entry, unlike general header threading.
      if (Pred == &BB || !isa<BranchInst>(Pred->getTerminator()) ||
          !DT.isReachableFromEntry(Pred) || !DT.dominates(Pass, Pred) ||
          count(successors(Pred), &BB) != 1)
        continue;
      SimplifyQuery Q(F.getDataLayout(), &DT, &AC, Pred->getTerminator());
      if (isKnownNonZero(PN->getIncomingValue(Idx), Q))
        Edges.push_back({&BB, Pred, Pass});
      if (Edges.size() == 16)
        break;
    }
    if (Edges.size() == 16)
      break;
  }
  if (Edges.empty())
    return Changed ? PreservedAnalyses::none() : PreservedAnalyses::all();

  // All proofs precede mutation. Cloning/remapping preserves the expressions
  // on each edge; no memory facts are inferred across calls or fresh loads.
  auto &DT = FAM.getResult<DominatorTreeAnalysis>(F);
  DomTreeUpdater DTU(DT, DomTreeUpdater::UpdateStrategy::Eager);
  for (auto [BB, Pred, Pass] : Edges) {
    // Another threaded check may have split either of these original edges.
    if (pred_size(BB) < 2 || count(successors(Pred), BB) != 1 ||
        count(successors(BB), Pass) != 1)
      continue;
    ValueToValueMapTy VMap;
    auto *BI = cast<BranchInst>(BB->getTerminator());
    auto *Cmp = cast<ICmpInst>(BI->getCondition());
    // The split gets one branch and the non-PHI prefix before the comparison.
    // Calls with operand bundles were excluded by the duplication checks.
    unsigned Cost =
        1 + std::distance(BB->getFirstNonPHIIt(), Cmp->getIterator());
    if (!Growth.fits(Cost, 0))
      continue;
    Growth.charge(Cost, 0);
    Changed = true;
    BasicBlock *Split =
        DuplicateInstructionsInSplitBetween(BB, Pred, Cmp, VMap, DTU);
    // The comparison is not cloned; its result is known on the success edge.
    VMap[Cmp] = ConstantInt::get(Cmp->getType(),
                                 Cmp->getPredicate() == ICmpInst::ICMP_NE);
    for (PHINode &Phi : Pass->phis()) {
      Value *V = Phi.getIncomingValueForBlock(BB);
      if (Value *Mapped = VMap.lookup(V))
        V = Mapped;
      Phi.addIncoming(V, Split);
    }
    BB->removePredecessor(Split, /*KeepOneInputPHIs=*/true);
    Split->getTerminator()->setSuccessor(0, Pass);
    DTU.applyUpdates({{DominatorTree::Delete, Split, BB},
                      {DominatorTree::Insert, Split, Pass}});
  }
  return Changed ? PreservedAnalyses::none() : PreservedAnalyses::all();
}

static bool foldClampedRangeChecks(Function &F, FunctionAnalysisManager &FAM) {
  SmallVector<std::pair<ICmpInst *, bool>, 8> Folded;
  for (BasicBlock &BB : F) {
    for (Instruction &I : BB) {
      auto *Cmp = dyn_cast<ICmpInst>(&I);
      if (!Cmp || Cmp->use_empty() ||
          !Cmp->getOperand(0)->getType()->isIntegerTy())
        continue;
      Value *Index = Cmp->getOperand(0), *Length = Cmp->getOperand(1);
      ICmpInst::Predicate Pred = Cmp->getPredicate();
      if (Pred == ICmpInst::ICMP_UGT || Pred == ICmpInst::ICMP_ULE) {
        std::swap(Index, Length);
        Pred = ICmpInst::getSwappedPredicate(Pred);
      }
      if (Pred != ICmpInst::ICMP_ULT && Pred != ICmpInst::ICMP_UGE)
        continue;
      Value *Lower, *Upper;
      if (!match(Index, m_SMin(m_Value(Lower), m_Value(Upper))))
        continue;
      auto IsLastIndex = [&](Value *V) {
        return match(V, m_c_Add(m_Specific(Length), m_AllOnes())) ||
               match(V, m_Sub(m_Specific(Length), m_One()));
      };
      if (!IsLastIndex(Upper)) {
        std::swap(Lower, Upper);
        if (!IsLastIndex(Upper))
          continue;
      }
      auto &DT = FAM.getResult<DominatorTreeAnalysis>(F);
      auto &AC = FAM.getResult<AssumptionAnalysis>(F);
      const DataLayout &DL = F.getDataLayout();
      SimplifyQuery Q(DL, &DT, &AC, Cmp);
      // For positive signed length, length - 1 cannot wrap and is nonnegative.
      // Signed min with a nonnegative operand is then in [0, length), even if
      // the expression clamped by that operand used wrapping Java arithmetic.
      if (!isKnownNonNegative(Lower, Q) ||
          (!isKnownPositive(Length, Q) &&
           isImpliedByDomCondition(ICmpInst::ICMP_SGT, Length,
                                   ConstantInt::get(Length->getType(), 0), Cmp,
                                   DL) != true))
        continue;
      Folded.emplace_back(Cmp, Pred == ICmpInst::ICMP_ULT);
    }
  }
  for (auto [Cmp, Result] : Folded)
    Cmp->replaceAllUsesWith(ConstantInt::get(Cmp->getType(), Result));
  return !Folded.empty();
}

static void addCleanup(FunctionPassManager &PM) {
  PM.addPass(EarlyCSEPass());
  PM.addPass(InstCombinePass());
  PM.addPass(ConstraintEliminationPass());
  PM.addPass(SimplifyCFGPass());
}

static bool hasLoopCheck(Function &F, LoopInfo &LI) {
  SmallPtrSet<Loop *, 8> HasExit, HasMultipleExits;
  for (BasicBlock &BB : F) {
    Loop *L = LI.getLoopFor(&BB);
    auto *BI = dyn_cast<BranchInst>(BB.getTerminator());
    if (L && BI && BI->isConditional() &&
        L->contains(BI->getSuccessor(0)) != L->contains(BI->getSuccessor(1)) &&
        !HasExit.insert(L).second)
      HasMultipleExits.insert(L);
  }
  // A lone exiting comparison controls the loop; it is not an additional
  // range check. Leave such loops to the normal loop pipeline.
  for (BasicBlock &BB : F) {
    Loop *L = LI.getLoopFor(&BB);
    auto *BI = dyn_cast<BranchInst>(BB.getTerminator());
    if (!HasMultipleExits.contains(L) || &BB == L->getLoopLatch() || !BI ||
        !BI->isConditional() ||
        L->contains(BI->getSuccessor(0)) == L->contains(BI->getSuccessor(1)))
      continue;
    SmallVector<Value *, 8> Worklist{BI->getCondition()};
    SmallPtrSet<Value *, 32> Seen;
    while (!Worklist.empty()) {
      Value *V = Worklist.pop_back_val();
      if (!Seen.insert(V).second)
        continue;
      // An exhausted discovery budget is a candidate, not proof that the
      // expression contains no check. The transforms have their own budgets.
      if (Seen.size() > 32)
        return true;
      if (auto *Cmp = dyn_cast<ICmpInst>(V)) {
        if (Cmp->getOperand(0)->getType()->isIntegerTy())
          return true;
      } else if (auto *I = dyn_cast<Instruction>(V)) {
        if (I->getType()->isIntegerTy(1) &&
            (isa<BinaryOperator, SelectInst, PHINode>(I)))
          append_range(Worklist, I->operands());
      }
    }
  }
  return false;
}

// Boolean results are often widened to int or selected into a frame-state
// slot. Such encodings alone do not justify speculation. An inconclusive
// search simply leaves the original Java null tests in place.
static bool hasProgramUse(Use &U, unsigned &Budget, unsigned Depth = 0) {
  if (!Budget || Depth == 8)
    return false;
  --Budget;
  auto *I = cast<Instruction>(U.getUser());
  if (auto *CB = dyn_cast<CallBase>(I))
    return !CB->isBundleOperand(&U);
  if (!isa<CastInst, SelectInst, BinaryOperator, FreezeInst, PHINode>(I))
    return true;
  for (Use &Next : I->uses()) {
    if (!Budget)
      break;
    if (hasProgramUse(Next, Budget, Depth + 1))
      return true;
  }
  return false;
}

static bool isDeoptStateUse(const Use &U) {
  auto *CB = dyn_cast<CallBase>(U.getUser());
  return CB &&
         (isa<DbgInfoIntrinsic>(CB) ||
          CB->isOperandBundleOfType(LLVMContext::OB_deopt, U.getOperandNo()));
}

// Match the cold hint emitted by the Java frontend. Branch weights are
// 32-bit, so the scaled failure weight fits in 64 bits.
static bool hasColdNullEdge(BranchInst &BI, unsigned Fail) {
  uint64_t Success, Failure;
  if (!extractBranchWeights(BI, Success, Failure))
    return false;
  if (Fail == 0)
    std::swap(Success, Failure);
  return Failure && Success >= 1048575 * Failure;
}

// A normal Java guard can also use the comparison to select the trap
// request. Only that guard's terminating deopt may consume the request.
static bool isColdNullGuard(BranchInst &BI, ICmpInst *Cmp,
                            SelectInst *&Request) {
  auto *Origin = BI.getMetadata(jeandle::Metadata::NullCheck);
  if (!Origin || !BI.isConditional() || !hasColdNullEdge(BI, 1))
    return false;
  Use *Condition, *WC;
  BasicBlock *Pass, *Fail;
  if (!parseWidenableBranch(&BI, Condition, WC, Pass, Fail) ||
      (Condition ? Condition->get() : nullptr) != Cmp)
    return false;
  auto *Deopt = Fail->getTerminatingDeoptimizeCall();
  if (!Deopt || !Deopt->hasFnAttr(jeandle::Metadata::ImplicitNullCheck) ||
      Deopt->arg_empty())
    return false;
  if (!Cmp)
    return &BI.getParent()->front() == WC->get() &&
           BI.getPrevNode() == WC->get() && &Fail->front() == Deopt;

  if (Cmp->getMetadata(jeandle::Metadata::NullCheck) != Origin)
    return false;
  Request = dyn_cast<SelectInst>(Deopt->getArgOperand(0));
  if (!Request)
    return &Fail->front() == Deopt && isa<ConstantInt>(Deopt->getArgOperand(0));
  return &Fail->front() == Request && Request->getNextNode() == Deopt &&
         Request->hasOneUse() && Request->getCondition() == Cmp &&
         isa<ConstantInt>(Request->getTrueValue()) &&
         isa<ConstantInt>(Request->getFalseValue());
}

// The first memory access must be able to absorb the check. A later
// field access can use the same non-null fact even at a larger offset.
// Both loads and stores through the field address can carry the implicit
// null check, so the absorbing access may be either.
static bool startsWithFieldAccess(
    BasicBlock *BB, const SmallPtrSetImpl<Instruction *> &Accesses,
    ArrayRef<CallBase *> Forwarded, DominatorTree &DT, unsigned &Budget) {
  while (BB && BB->getSinglePredecessor()) {
    for (Instruction &I : *BB) {
      if (!Budget)
        return false;
      --Budget;
      if (Accesses.contains(&I)) {
        Value *Ptr = isa<LoadInst>(&I)
                         ? cast<LoadInst>(&I)->getPointerOperand()
                         : cast<StoreInst>(&I)->getPointerOperand();
        auto *Addr = cast<GetElementPtrInst>(Ptr);
        const DataLayout &DL = Addr->getDataLayout();
        APInt Offset(DL.getIndexTypeSizeInBits(Addr->getType()), 0);
        const uint64_t PageSize = getNullCheckPageSize(*Addr->getModule());
        Type *AccessTy =
            isa<LoadInst>(&I)
                ? I.getType()
                : cast<StoreInst>(&I)->getValueOperand()->getType();
        if (!Addr->accumulateConstantOffset(DL, Offset) ||
            Offset.isNegative() || Offset.uge(PageSize) ||
            DL.getTypeStoreSize(AccessTy).getFixedValue() >
                PageSize - Offset.getZExtValue())
          return false;
        // An opaque call after a successful access cannot benefit from a
        // separate speculative guard on the same argument.
        if (!all_of(Forwarded,
                    [&](CallBase *CB) { return DT.dominates(&I, CB); }))
          return false;
        return all_of(Accesses, [&](Instruction *Other) {
          return Other == &I || DT.dominates(&I, Other);
        });
      }
      if (isa<CallBase>(I) || I.mayReadOrWriteMemory() ||
          I.mayHaveSideEffects())
        return false;
    }
    BB = BB->getSingleSuccessor();
  }
  return false;
}

// Speculating on a cold field access (load or store) can replace an implicit
// check with a separate explicit branch. Keep the original check and its
// state when no other program use can benefit from the non-null fact.
static bool hasOnlyColdFieldReads(CallInst &Marker, DominatorTree &DT,
                                  unsigned &Budget) {
  Value *Arg = Marker.getArgOperand(0);
  ICmpInst *Cmp = nullptr;
  SmallPtrSet<Instruction *, 4> Accesses;
  SmallVector<CallInst *, 4> LaterProfiles;
  SmallVector<CallBase *, 4> Forwarded;
  for (Use &U : Arg->uses()) {
    if (!Budget)
      return false;
    --Budget;
    if (U.getUser() == &Marker || isDeoptStateUse(U))
      continue;
    if (auto *Other = dyn_cast<CallInst>(U.getUser());
        Other && Other->getCalledFunction() == Marker.getCalledFunction() &&
        match(Other->getArgOperand(1), m_One())) {
      LaterProfiles.push_back(Other);
      continue;
    }
    if (auto *Call = dyn_cast<CallBase>(U.getUser());
        Call && Call->isArgOperand(&U) &&
        Call->getCalledFunction() != Marker.getCalledFunction() &&
        !isa<IntrinsicInst>(Call)) {
      Forwarded.push_back(Call);
      continue;
    }
    if (!Cmp && isa<ICmpInst>(U.getUser())) {
      Cmp = cast<ICmpInst>(U.getUser());
      continue;
    }
    auto *Addr = dyn_cast<GetElementPtrInst>(U.getUser());
    if (!Addr || Addr->getNumIndices() != 1 || !Addr->hasAllConstantIndices())
      return false;
    for (User *User : Addr->users()) {
      if (!Budget)
        return false;
      --Budget;
      if (auto *Load = dyn_cast<LoadInst>(User)) {
        if (!Load->isUnordered())
          return false;
        Type *Ty = Load->getType();
        if (!Ty->isIntegerTy() && !Ty->isFloatingPointTy() &&
            !Ty->isPointerTy())
          return false;
        Accesses.insert(Load);
      } else if (auto *Store = dyn_cast<StoreInst>(User)) {
        // Only a store through the field address absorbs the check; storing
        // the oop itself elsewhere escapes it.
        if (Store->getPointerOperand() != Addr || !Store->isUnordered())
          return false;
        Type *Ty = Store->getValueOperand()->getType();
        if (!Ty->isIntegerTy() && !Ty->isFloatingPointTy() &&
            !Ty->isPointerTy())
          return false;
        Accesses.insert(Store);
      } else {
        return false;
      }
    }
  }
  if (!Cmp || Accesses.empty() || !Cmp->isEquality() ||
      !isa<ConstantPointerNull>(Cmp->getOperand(1)) ||
      !DT.dominates(&Marker, Cmp))
    return false;

  auto *BI = dyn_cast<BranchInst>(Cmp->getParent()->getTerminator());
  if (!BI || !BI->isConditional())
    return false;
  SelectInst *Request = nullptr;
  BasicBlock *Pass = BI->getSuccessor(0);
  User *Guard = BI;
  if (Cmp->getPredicate() == ICmpInst::ICMP_NE) {
    if (!isColdNullGuard(*BI, Cmp, Request))
      return false;
    Guard = cast<User>(BI->getCondition());
  } else {
    // A synthesized receiver check has no cold hint of its own. Require
    // the adjacent empty Java guard that CheckPreparation will remove.
    if (BI->getCondition() != Cmp ||
        !BI->getMetadata(LLVMContext::MD_make_implicit) ||
        (BI->getMetadata(LLVMContext::MD_prof) && !hasColdNullEdge(*BI, 0)) ||
        Pass->getTerminatingDeoptimizeCall() != &Pass->front())
      return false;
    BasicBlock *Next = BI->getSuccessor(1);
    auto *Empty = dyn_cast<BranchInst>(Next->getTerminator());
    if (!Next->getSinglePredecessor() || !Empty ||
        !isColdNullGuard(*Empty, nullptr, Request))
      return false;
    Pass = Empty->getSuccessor(0);
  }

  // Inlining can fold a second getter's comparison while retaining its
  // profile. Only the first successful null check supplies the fact on
  // those paths. A sibling or an earlier marker needs its own decision.
  unsigned Success = Cmp->getPredicate() == ICmpInst::ICMP_EQ ? 1 : 0;
  BasicBlockEdge NonNull(BI->getParent(), BI->getSuccessor(Success));
  if (!all_of(LaterProfiles, [&](CallInst *Other) {
        return DT.dominates(NonNull, Other->getParent());
      }))
    return false;

  for (Use &U : Cmp->uses()) {
    if (!Budget)
      return false;
    --Budget;
    if (U.getUser() != Guard && U.getUser() != Request && !isDeoptStateUse(U))
      return false;
  }
  return startsWithFieldAccess(Pass, Accesses, Forwarded, DT, Budget);
}

// A profile guard may only specialize checks exposed by the caller or an
// inlined callee. Passing the value to an opaque call cannot use this fact.
static bool resolveArgumentNullProfiles(Function &F,
                                        FunctionAnalysisManager &FAM,
                                        bool IsJavaMethod) {
  Function *Profile =
      F.getParent()->getFunction("jeandle.argument.null.profile");
  if (!Profile)
    return false;

  // Index each forwarded argument once. Bound the remaining dominance
  // queries even if many call sites share many comparisons. Resolve all
  // markers before creating any new null comparisons of our own.
  DenseMap<Value *, SmallVector<Use *, 2>> Tests;
  SmallVector<std::pair<CallInst *, bool>, 8> Decisions;
  unsigned Budget = 16384;
  for (User *U : Profile->users()) {
    auto *Marker = dyn_cast<CallInst>(U);
    if (!Marker || Marker->getFunction() != &F)
      continue;
    Value *Arg = Marker->getArgOperand(0);
    Decisions.emplace_back(Marker, false);
    if (!Budget || isa<Constant>(Arg))
      continue;
    auto [It, Inserted] = Tests.try_emplace(Arg);
    if (Inserted) {
      for (User *User : Arg->users()) {
        if (!Budget)
          break;
        --Budget;
        auto *Cmp = dyn_cast<ICmpInst>(User);
        if (!Cmp || !Cmp->isEquality() ||
            !isa<ConstantPointerNull>(Cmp->getOperand(1)))
          continue;
        for (Use &UseOfTest : Cmp->uses()) {
          if (!Budget)
            break;
          if (hasProgramUse(UseOfTest, Budget))
            It->second.push_back(&UseOfTest);
        }
      }
    }
    auto &DT = FAM.getResult<DominatorTreeAnalysis>(F);
    for (Use *Test : It->second) {
      if (!Budget)
        break;
      --Budget;
      if (!DT.dominates(Marker, *Test))
        continue;
      auto *User = cast<Instruction>(Test->getUser());
      BasicBlock *UseBB = User->getParent();
      if (auto *Phi = dyn_cast<PHINode>(User))
        UseBB = Phi->getIncomingBlock(*Test);
      if (UseBB != Marker->getParent()) {
        // Do not speculate on every invocation for a cold inlined arm.
        auto &BFI = FAM.getResult<BlockFrequencyAnalysis>(F);
        if (BFI.getBlockFreq(UseBB) <
            BFI.getBlockFreq(Marker->getParent()) * BranchProbability(1, 16))
          continue;
      }
      Decisions.back().second = true;
      break;
    }
  }
  // Spend only the remaining search budget on profitability. Classify
  // each argument once, before any marker or comparison is rewritten.
  for (auto &[Marker, Consumed] : Decisions) {
    if (!IsJavaMethod || !Budget)
      break;
    if (Consumed && match(Marker->getArgOperand(1), m_One()) &&
        Tests.erase(Marker->getArgOperand(0)) &&
        hasOnlyColdFieldReads(*Marker, FAM.getResult<DominatorTreeAnalysis>(F),
                              Budget))
      Consumed = false;
  }
  for (auto [Marker, Consumed] : Decisions) {
    Value *Arg = Marker->getArgOperand(0);
    IRBuilder<> B(Marker);
    Value *Condition = B.getTrue();
    if (Consumed)
      Condition =
          B.CreateICmpEQ(B.CreateIsNotNull(Arg), Marker->getArgOperand(1));
    Marker->replaceAllUsesWith(Condition);
    Marker->eraseFromParent();
  }
  return !Decisions.empty();
}

PreservedAnalyses InitializedArrayLoads::run(Function &F,
                                             FunctionAnalysisManager &FAM) {
  if (!OptimizeChecks ||
      !F.getParent()->getNamedMetadata(
          jeandle::Metadata::JavaMethodCompilation) ||
      !markFullyInitializedArrayLoads(F, FAM))
    return PreservedAnalyses::all();
  PreservedAnalyses PA;
  PA.preserveSet<CFGAnalyses>();
  return PA;
}

static unsigned dropWideningPermissions(
    Function &F,
    function_ref<bool(Value *, BasicBlock &, CallInst &)> ShouldDrop) {
  unsigned Dropped = 0;
  for (BasicBlock &BB : F) {
    auto *BI = dyn_cast<BranchInst>(BB.getTerminator());
    Value *Condition, *WC;
    BasicBlock *Pass, *Fail;
    if (!BI || !parseWidenableBranch(BI, Condition, WC, Pass, Fail))
      continue;
    auto *Deopt = Fail->getTerminatingDeoptimizeCall();
    if (!Deopt || !ShouldDrop(Condition, *Pass, *Deopt))
      continue;
    Value *OldCondition = BI->getCondition();
    WeakTrackingVH Widenable(WC);
    BI->setCondition(Condition);
    RecursivelyDeleteTriviallyDeadInstructions(OldCondition);
    if (Widenable && Widenable->use_empty())
      cast<Instruction>(Widenable)->eraseFromParent();
    ++Dropped;
  }
  return Dropped;
}

// Drop widening permissions that have no useful check left or would prevent
// conditional virtual state from being represented by PEA. Keep permissions
// visible until here: adding them after frame-state simplification could
// invalidate facts used to simplify the original failure state.
PreservedAnalyses CheckPreparation::run(Function &F,
                                        FunctionAnalysisManager &FAM) {
  if (F.isDeclaration())
    return PreservedAnalyses::all();
  bool IsJavaMethod =
      F.getParent()->getNamedMetadata(jeandle::Metadata::JavaMethodCompilation);
  bool Changed = resolveArgumentNullProfiles(F, FAM, IsJavaMethod);
  if (IsJavaMethod) {
    auto ShouldDrop = [&](Value *Condition, BasicBlock &, CallInst &Deopt) {
      return Condition == ConstantInt::getTrue(F.getContext()) ||
             hasConditionalVirtualState(Deopt);
    };
    Changed |= dropWideningPermissions(F, ShouldDrop) != 0;
  }
  return Changed ? PreservedAnalyses::none() : PreservedAnalyses::all();
}

// The machine pass needs a direct comparison and a load through its non-null
// receiver. Stop at the first memory operation or call. Arraylength lowers to
// a load of the array header after check optimization.
static bool hasFaultingLoad(Value *Condition, BasicBlock &Pass) {
  auto *Cmp = dyn_cast<ICmpInst>(Condition);
  if (!Cmp || Cmp->getPredicate() != ICmpInst::ICMP_NE ||
      !isa<ConstantPointerNull>(Cmp->getOperand(1)) ||
      !Pass.getSinglePredecessor())
    return false;
  Value *Receiver = Cmp->getOperand(0);
  for (Instruction &I : Pass) {
    if (auto *Load = dyn_cast<LoadInst>(&I))
      return Load->isUnordered() &&
             addressesOopReference(Load->getPointerOperand(), Receiver,
                                   Pass.getDataLayout());
    if (auto *Call = dyn_cast<CallInst>(&I))
      return jeandle::pea::isJeandleArrayLength(Call) &&
             Call->arg_size() == 1 && Call->getArgOperand(0) == Receiver;
    if (I.mayReadOrWriteMemory() || I.mayHaveSideEffects())
      return false;
  }
  return false;
}

namespace {
// IRCE runs on the entire function and does not expose its cloned blocks.
// Reject loop-local alias declarations that would need remapping and reserve
// space for both a pre-loop and a post-loop at each level of nesting.
static bool canRunIRCE(Function &F, LoopInfo &LI) {
  if (LI.empty())
    return false;
  uint64_t AddedIR = 0, AddedState = 0;
  for (BasicBlock &BB : F) {
    Loop *L = LI.getLoopFor(&BB);
    if (!L)
      continue;
    if (BB.isEHPad() || BB.hasAddressTaken() ||
        isa<IndirectBrInst, CallBrInst>(BB.getTerminator()))
      return false;
    uint64_t Copies = 1;
    for (Loop *Parent = L; Parent; Parent = Parent->getParentLoop()) {
      Copies *= 3;
      if (Copies > jeandle::CheckGrowthBudget::MaxInstructions)
        return false;
    }
    // In addition to the body, each split needs dispatch blocks and PHIs
    // carrying the induction and live-out values across the new boundaries.
    if (&BB == L->getHeader())
      AddedIR += (Copies - 1) * (32 + 2 * llvm::range_size(BB.phis()));
    for (Instruction &I : BB) {
      AddedIR += Copies - 1;
      if (I.getType()->isTokenTy() || isa<NoAliasScopeDeclInst>(I))
        return false;
      if (auto *CB = dyn_cast<CallBase>(&I)) {
        if (!jeandle::canCloneCheckCall(*CB))
          return false;
        AddedState += (Copies - 1) * CB->getNumTotalBundleOperands();
      }
    }
  }
  return jeandle::CheckGrowthBudget(F).fits(AddedIR, AddedState);
}

// IRCE's constrainer can create both pre- and post-loops without exposing
// the cloned blocks. AssumptionCache survives ordinary invalidation, so let
// its next user discover the copies when IRCE changed the function.
struct CheckIRCE : PassInfoMixin<CheckIRCE> {
  PreservedAnalyses run(Function &F, FunctionAnalysisManager &FAM) {
    if (!canRunIRCE(F, FAM.getResult<LoopAnalysis>(F)))
      return PreservedAnalyses::all();
    PreservedAnalyses PA = IRCEPass().run(F, FAM);
    if (!PA.areAllPreserved()) {
      Function *Assume =
          Intrinsic::getDeclarationIfExists(F.getParent(), Intrinsic::assume);
      if (Assume && !Assume->use_empty())
        FAM.getResult<AssumptionAnalysis>(F).clear();
    }
    return PA;
  }
};

// Use the first successful iteration to make a conditional arraylength
// available to the rest of a poll-free batch. The original checks keep
// their exception order when the first iteration exits early.
struct PeelBatchLength : PassInfoMixin<PeelBatchLength> {
  PreservedAnalyses run(Function &F, FunctionAnalysisManager &FAM) {
    auto &LI = FAM.getResult<LoopAnalysis>(F);
    auto &DT = FAM.getResult<DominatorTreeAnalysis>(F);
    auto &SE = FAM.getResult<ScalarEvolutionAnalysis>(F);
    auto &AC = FAM.getResult<AssumptionAnalysis>(F);
    unsigned Budget = 128;
    bool Changed = false;
    for (Loop *L : LI.getLoopsInPreorder()) {
      if (!L->isInnermost() || !L->getParentLoop() ||
          !L->isLoopSimplifyForm() || !L->isLCSSAForm(DT))
        continue;
      unsigned PeelCount = 0;
      bool Safe = true;
      uint64_t Instructions = 0, StateOperands = 0;
      for (BasicBlock *BB : L->blocks()) {
        if (BB->isEHPad() || BB->hasAddressTaken() ||
            isa<IndirectBrInst, CallBrInst>(BB->getTerminator())) {
          Safe = false;
          break;
        }
        for (Instruction &I : *BB) {
          ++Instructions;
          if (auto *CB = dyn_cast<CallBase>(&I)) {
            StateOperands += CB->getNumTotalBundleOperands();
            Function *Callee = CB->getCalledFunction();
            if (Callee && Callee->getName() == "jeandle.arraylength" &&
                CB->arg_size() == 1 && DT.dominates(BB, L->getLoopLatch())) {
              Value *Receiver = CB->getArgOperand(0)->stripPointerCasts();
              if (L->isLoopInvariant(Receiver))
                PeelCount = std::max(PeelCount, 1u);
              // Rotation can carry a separate first-iteration receiver into
              // the batch. The second iteration then establishes the length
              // for the stable backedge receiver.
              else if (auto *Phi = dyn_cast<PHINode>(Receiver))
                if (Phi->getParent() == L->getHeader() &&
                    L->isLoopInvariant(
                        Phi->getIncomingValueForBlock(L->getLoopLatch())))
                  PeelCount = 2;
            }
            Safe &= jeandle::canCloneCheckCall(*CB);
          }
          Safe &= !I.mayWriteToMemory() && !I.getType()->isTokenTy();
        }
      }
      uint64_t Cost = Instructions + StateOperands;
      if (!Safe || !PeelCount || Cost > Budget / PeelCount || !canPeel(L))
        continue;
      // Reserve the split blocks and exit repair. Recompute the actual
      // function size after each peel before admitting another loop.
      SmallVector<BasicBlock *, 4> Exits;
      L->getUniqueExitBlocks(Exits);
      uint64_t Repair = 8 + 2 * llvm::range_size(L->getHeader()->phis());
      for (BasicBlock *Exit : Exits)
        Repair += 2 + 2 * llvm::range_size(Exit->phis());
      if (!jeandle::CheckGrowthBudget(F).fits(
              (Instructions + Repair) * PeelCount, StateOperands * PeelCount))
        continue;
      ValueToValueMapTy PeeledValues;
      if (peelLoop(L, PeelCount, false, &LI, &SE, DT, &AC, true,
                   PeeledValues)) {
        Budget -= Cost * PeelCount;
        Changed = true;
      }
    }
    return Changed ? PreservedAnalyses::none() : PreservedAnalyses::all();
  }
};
} // namespace

// Widening combines null tests into one predicate. Interleave the tests with
// consecutive array lengths so each can become a faulting load. A length now
// executes even if a later test fails, so require a declared array argument
// and a plain JavaOp without call-site assumptions on the newly reached path.
static bool splitArrayNullChecks(BranchInst &BI) {
  BasicBlock *Pass = BI.getSuccessor(0);
  BasicBlock *Fail = BI.getSuccessor(1);
  if (!Pass->getSinglePredecessor() || !Fail->phis().empty() ||
      !Fail->getTerminatingDeoptimizeCall())
    return false;
  DenseMap<Value *, ICmpInst *> Checks;
  SmallVector<Value *, 4> Work{BI.getCondition()};
  while (!Work.empty()) {
    Value *V = Work.pop_back_val();
    Value *L, *R;
    if (match(V, m_And(m_Value(L), m_Value(R)))) {
      Work.push_back(L);
      Work.push_back(R);
      continue;
    }
    auto *Cmp = dyn_cast<ICmpInst>(V);
    if (!Cmp || Cmp->getPredicate() != ICmpInst::ICMP_NE ||
        !isa<ConstantPointerNull>(Cmp->getOperand(1)) ||
        !Checks.try_emplace(Cmp->getOperand(0), Cmp).second)
      return false;
  }
  if (Checks.size() < 2)
    return false;
  SmallVector<std::pair<CallInst *, ICmpInst *>, 4> Reads;
  for (Instruction &I : *Pass) {
    auto *Length = dyn_cast<CallInst>(&I);
    if (!Length || !jeandle::pea::isJeandleArrayLength(Length) ||
        !Length->getType()->isIntegerTy(32) || Length->arg_size() != 1 ||
        Length->hasOperandBundles() ||
        Length->isPassPointeeByValueArgument(0) || !Length->onlyReadsMemory() ||
        !Length->doesNotThrow() || !Length->willReturn() ||
        Length->isConvergent() || !Length->getAttributes().isEmpty() ||
        Length->hasMetadata())
      return false;
    auto *Array = dyn_cast<Argument>(Length->getArgOperand(0));
    if (!Array || !jeandle::isWideOopType(Array->getType()) ||
        !Array->hasAttribute(Attribute::NoUndef))
      return false;
    Attribute Klass = BI.getFunction()->getAttributes().getParamAttr(
        Array->getArgNo(), jeandle::Attribute::JavaKlass);
    uintptr_t K = 0;
    auto *Cmp = Checks.lookup(Array);
    if (!Cmp || !Klass.isStringAttribute() ||
        Klass.getValueAsString().getAsInteger(10, K) ||
        jeandle::elementTypeForArrayKlass(K) == jeandle::JBasicType::Count)
      return false;
    Reads.emplace_back(Length, Cmp);
    Checks.erase(Array);
    if (Checks.empty())
      break;
  }
  if (!Checks.empty())
    return false;

  MDNode *Implicit = MDNode::get(BI.getContext(), {});
  Value *Old = BI.getCondition();
  BI.setCondition(Reads.front().second);
  BI.setMetadata(LLVMContext::MD_make_implicit, Implicit);
  for (auto [Length, Cmp] : drop_begin(Reads)) {
    BasicBlock *Next = SplitBlock(Pass, Length);
    Pass->getTerminator()->eraseFromParent();
    auto *Br = BranchInst::Create(Next, Fail, Cmp, Pass);
    Br->setMetadata(LLVMContext::MD_make_implicit, Implicit);
    Pass = Next;
  }
  RecursivelyDeleteTriviallyDeadInstructions(Old);
  for (auto [Length, Cmp] : drop_begin(Reads))
    if (Cmp->hasOneUse())
      Cmp->moveBefore(cast<BranchInst>(*Cmp->user_begin())->getIterator());
  return true;
}

PreservedAnalyses CheckOptimization::run(Function &F,
                                         FunctionAnalysisManager &FAM) {
  if (F.isDeclaration())
    return PreservedAnalyses::all();
  if (Late) {
    if (!OptimizeChecks || !LateCheckOptimization ||
        F.getInstructionCount() > jeandle::CheckGrowthBudget::MaxInstructions)
      return PreservedAnalyses::all();
    bool HasArrayEvidence = any_of(F, [&](BasicBlock &BB) {
      auto *BI = dyn_cast<BranchInst>(BB.getTerminator());
      if (BI && isJavaCheckBranch(*BI))
        return true;
      return any_of(BB, [](Instruction &I) {
        if (I.hasMetadata("jeandle.array.length") ||
            I.hasMetadata("jeandle.array.access"))
          return true;
        auto *CB = dyn_cast<CallBase>(&I);
        return CB && CB->getCalledFunction() &&
               CB->getCalledFunction()->getName() == "jeandle.arraylength";
      });
    });
    if (!HasArrayEvidence)
      return PreservedAnalyses::all();
    auto &LI = FAM.getResult<LoopAnalysis>(F);
    // Without an entry profile (including OSR), keep the canonicalization
    // of batch bounds that exposes the inner trip count to the unroller.
    bool Profiled = F.hasProfileData();
    bool HasLoopWork = false;
    for (BasicBlock &BB : F) {
      Loop *L = LI.getLoopFor(&BB);
      if (!L)
        continue;
      auto *BI = dyn_cast<BranchInst>(BB.getTerminator());
      if (!BI) {
        HasLoopWork = true;
        break;
      }
      if (BI->isConditional()) {
        BasicBlock *Latch = L->getLoopLatch();
        // A post-tested batch puts the poll alone on the continuing edge.
        // Recognize an ordered exit against an unconstrained int argument
        // as loop control. Retain IV simplification for constants and
        // range-bearing bounds (notably array lengths): they can expose
        // exact trip counts and simplify the unrolled remainder.
        auto *Cmp = dyn_cast<ICmpInst>(BI->getCondition());
        auto *Limit = Cmp ? dyn_cast<Argument>(Cmp->getOperand(1)) : nullptr;
        bool PollLatch = Profiled && Latch && !L->isInnermost() && Limit &&
                         Limit->getType()->isIntegerTy(32) &&
                         Limit->hasAttribute(Attribute::NoUndef) &&
                         !Limit->hasAttribute(Attribute::Range) &&
                         Cmp->getPredicate() == ICmpInst::ICMP_SLT &&
                         Latch->getSinglePredecessor() == &BB &&
                         Latch->size() == 2 &&
                         jeandle::isStripMinedPoll(Latch->front());
        bool LoopControl =
            &BB == Latch || (Profiled && (&BB == L->getHeader() || PollLatch) &&
                             L->getExitingBlock() == &BB);
        HasLoopWork = !LoopControl || !isa<ICmpInst>(BI->getCondition()) ||
                      isJavaCheckBranch(*BI);
      }
      for (Instruction &I : BB)
        if (auto *CB = dyn_cast<CallBase>(&I)) {
          if (isa<AssumeInst>(CB) ||
              (Profiled && isa<MinMaxIntrinsic, SaturatingInst>(CB)))
            continue;
          Function *Callee = CB->getCalledFunction();
          HasLoopWork |=
              !Callee || Callee->getName() != "jeandle.safepoint_poll";
        }
      if (HasLoopWork)
        break;
    }
    // Strip mining adds a header exit and arithmetic to clamp the batch.
    // Skip a second check pipeline for a profiled, unchecked main.
    // Revisit side exits, compound tests and calls after poll removal.
    if (!HasLoopWork)
      return PreservedAnalyses::all();
  }
  recordCheckProvenance(F);
  auto RecordOutcomes = make_scope_exit([&] { recordCheckOutcomes(F); });
  auto LowerAnchors = [&]() {
    FunctionPassManager Cleanup;
    Cleanup.addPass(LowerLoopCheckAnchors());
    addCleanup(Cleanup);
    return Cleanup.run(F, FAM);
  };
  if (!F.getParent()->getNamedMetadata(
          jeandle::Metadata::JavaMethodCompilation))
    return countLoopCheckAnchorScaffolding(F) ? LowerAnchors()
                                              : PreservedAnalyses::all();
  bool Changed =
      OptimizeChecks && !Late && markFullyInitializedArrayLoads(F, FAM);
  if (Changed)
    FAM.invalidate(F, PreservedAnalyses::none());
  if (OptimizeChecks && jeandle::foldResidualCheckFacts(F, FAM)) {
    FAM.invalidate(F, PreservedAnalyses::none());
    Changed = true;
  }
  if (OptimizeChecks && foldClampedRangeChecks(F, FAM)) {
    FAM.invalidate(F, PreservedAnalyses::none());
    Changed = true;
  }
  unsigned Guards = 0;
  bool HasCheck = false;
  bool HasArrayLength = false;
  bool HasIntegerCompare = false;
  for (BasicBlock &BB : F) {
    HasCheck |= BB.getTerminatingDeoptimizeCall() != nullptr &&
                !isExclusiveLoopCheckAnchorDeopt(BB);
    for (Instruction &I : BB) {
      if (auto *Cmp = dyn_cast<ICmpInst>(&I))
        HasIntegerCompare |= Cmp->getOperand(0)->getType()->isIntegerTy();
      if (auto *II = dyn_cast<IntrinsicInst>(&I))
        Guards +=
            II->getIntrinsicID() == Intrinsic::experimental_widenable_condition;
      if (auto *CB = dyn_cast<CallBase>(&I))
        if (Function *Callee = CB->getCalledFunction())
          HasArrayLength |= Callee->getName() == "jeandle.arraylength";
    }
  }
  unsigned AnchorScaffolding = countLoopCheckAnchorScaffolding(F);
  bool HasAnchors = AnchorScaffolding != 0;
  if (!Changed && !HasCheck && !HasArrayLength && !Guards &&
      (!OptimizeChecks || !HasIntegerCompare || F.size() == 1))
    return HasAnchors ? LowerAnchors() : PreservedAnalyses::all();
  auto &LI = FAM.getResult<LoopAnalysis>(F);
  bool HasLoops = !LI.empty();
  if (!Changed && !HasCheck && !HasArrayLength && !Guards &&
      (!OptimizeChecks || !HasLoops || !hasLoopCheck(F, LI)))
    return HasAnchors ? LowerAnchors() : PreservedAnalyses::all();

  unsigned AnchorRuns = 0;
  FunctionPassManager PM;
  addCleanup(PM);
  // GuardWidening has quadratic cost. Large functions retain inexpensive
  // scalar cleanup; LLVM's own loop profitability limits apply within this
  // additional method-size and guard-count budget.
  bool WithinBudget =
      Guards <= 256 && F.getInstructionCount() - AnchorScaffolding <=
                           jeandle::CheckGrowthBudget::MaxInstructions;
  if (OptimizeChecks && !WithinBudget) {
    FAM.getResult<OptimizationRemarkEmitterAnalysis>(F).emit([&]() {
      return OptimizationRemarkMissed("jeandle-check-optimization", "Budget",
                                      &F)
             << "skipping expensive check transforms: function or guard budget "
                "exceeded";
    });
  }
  if (OptimizeChecks && WithinBudget &&
      (HasLoops || HasArrayLength || Guards)) {
    // Keep independent straight-line loads available for implicit null checks.
    // In loops, widening can instead remove checks from every iteration.
    if (Guards > 1) {
      unsigned Dropped = dropWideningPermissions(
          F, [&](Value *Condition, BasicBlock &Pass, CallInst &Deopt) {
            return Deopt.hasFnAttr(jeandle::Metadata::ImplicitNullCheck) &&
                   !LI.getLoopFor(&Pass) && hasFaultingLoad(Condition, Pass);
          });
      if (Dropped) {
        Guards -= Dropped;
        Changed = true;
        FAM.invalidate(F, PreservedAnalyses::none());
      }
    }
    // Without pre-PEA rotation the first trip test is still in the header.
    // Expose the entering edge before the first checkpoint can absorb a
    // loop-invariant guard.
    if (HasAnchors && HasLoops)
      PM.addPass(createFunctionToLoopPassAdaptor(LoopRotatePass(true, false)));
    if (HasAnchors)
      PM.addPass(LoopCheckAnchorAbsorption(&AnchorRuns));
    if (HasLoops) {
      LoopPassManager Prepare;
      LICMOptions ConservativeLICM;
      ConservativeLICM.AllowSpeculation = false;
      Prepare.addPass(LICMPass(ConservativeLICM));
      if (!HasAnchors)
        Prepare.addPass(LoopRotatePass(true, false));
      Prepare.addPass(IndVarSimplifyPass(/*WidenIndVars=*/false));
      Prepare.addPass(SimpleLoopUnswitchPass(true));
      PM.addPass(createFunctionToLoopPassAdaptor(std::move(Prepare), true));
    }
    if (HasLoops) {
      PM.addPass(LoopSimplifyPass());
      PM.addPass(LCSSAPass());
    }
    if (HasArrayLength)
      PM.addPass(ArrayLengthOptimization());
    addCleanup(PM);
    if (HasAnchors)
      PM.addPass(LoopCheckAnchorAbsorption(&AnchorRuns, true, Guards != 0));
    else if (Guards)
      PM.addPass(GuardWideningPass());
    if (HasLoops) {
      PM.addPass(PrepareLoopCheckExits());
      LoopPassManager Predication;
      if (Guards)
        Predication.addPass(LoopPredicationPass());
      Predication.addPass(LICMPass(LICMOptions()));
      Predication.addPass(SimpleLoopUnswitchPass(true));
      PM.addPass(createFunctionToLoopPassAdaptor(std::move(Predication), true));
    }
    if (HasAnchors)
      PM.addPass(LoopCheckAnchorAbsorption(&AnchorRuns, false, Guards != 0));
    else if (Guards)
      PM.addPass(GuardWideningPass());
  }
  if (HasAnchors)
    PM.addPass(LowerLoopCheckAnchors());
  // Widenable conditions are temporary optimization permissions, never part
  // of the final loop checks or implicit-null-check recognition.
  if (Guards || HasAnchors) {
    if (Guards)
      PM.addPass(LowerWidenableConditionPass());
    addCleanup(PM);
  }
  if (OptimizeChecks && HasLoops &&
      F.getInstructionCount() - AnchorScaffolding <=
          jeandle::CheckGrowthBudget::MaxInstructions) {
    PM.addPass(LoopSimplifyPass());
    PM.addPass(LCSSAPass());
    if (WithinBudget)
      PM.addPass(InvariantTypeCheckOptimization());
    // Lowering and unswitching expose non-null loop entries that were still
    // guarded when array lengths were prepared above.
    if (HasArrayLength) {
      PM.addPass(ArrayLengthOptimization());
      if (Late && WithinBudget) {
        PM.addPass(PeelBatchLength());
        PM.addPass(InstSimplifyPass());
        PM.addPass(ArrayLengthOptimization());
      }
    }
    if (WithinBudget && (HasAnchors || Guards)) {
      PM.addPass(createFunctionToLoopPassAdaptor(RotateCheckedLoop()));
      // Rotation copies a length that is still read in the loop into the
      // entry guard. Reuse it there, so that range check elimination sees
      // the loop limit it needs.
      if (HasArrayLength)
        PM.addPass(ArrayLengthOptimization());
    } else {
      PM.addPass(LoopSimplifyPass());
      PM.addPass(LCSSAPass());
    }
    PM.addPass(CheckIRCE());
    if (WithinBudget)
      PM.addPass(ConstrainedMainChecks());
    addCleanup(PM);
    PM.addPass(LoopSimplifyPass());
    PM.addPass(LCSSAPass());
    if (HasArrayLength)
      PM.addPass(ArrayLengthOptimization());
    if (Late && WithinBudget)
      PM.addPass(FoldBatchLimits());
    PM.addPass(AffineCheckVersioning());
    addCleanup(PM);
  }
  if (HasLoops) {
    PM.addPass(LoopSimplifyPass());
    PM.addPass(LCSSAPass());
  }
  // A nested pass manager invalidates each child's analyses immediately.
  PreservedAnalyses PA = PM.run(F, FAM);

  for (BasicBlock &BB : F) {
    auto *BI = dyn_cast<BranchInst>(BB.getTerminator());
    if (!BI)
      continue;
    bool WasImplicit = BI->getMetadata(LLVMContext::MD_make_implicit);
    BI->setMetadata(LLVMContext::MD_make_implicit, nullptr);
    if (!BI->isConditional())
      continue;
    auto *Cmp = dyn_cast<ICmpInst>(BI->getCondition());
    if (!Cmp && WasImplicit && HasAnchors && splitArrayNullChecks(*BI)) {
      Changed = true;
      continue;
    }
    if (!Cmp || !Cmp->isEquality() ||
        !Cmp->getOperand(0)->getType()->isPointerTy())
      continue;
    if (!isa<ConstantPointerNull>(Cmp->getOperand(0)) &&
        !isa<ConstantPointerNull>(Cmp->getOperand(1)))
      continue;
    // Rebuilding a null branch must not grant a permission withheld by the
    // producer. The deopt carries positive permission across guard widening;
    // hot handlers and failures without feedback retain explicit branches.
    if (WasImplicit || deoptAllowsImplicitNullCheck(*BI))
      BI->setMetadata(LLVMContext::MD_make_implicit,
                      MDNode::get(F.getContext(), {}));
  }
  return Changed ? PreservedAnalyses::none() : PA;
}

// IndVars can make both a header guard and its deoptimization state invariant
// on the first iteration. Trivial unswitching moves this exit without cloning.
PreservedAnalyses UnswitchDeoptExit::run(Loop &L, LoopAnalysisManager &AM,
                                         LoopStandardAnalysisResults &AR,
                                         LPMUpdater &U) {
  auto *BI = dyn_cast<BranchInst>(L.getHeader()->getTerminator());
  if (BI && BI->isConditional() && L.isLoopInvariant(BI->getCondition()))
    for (BasicBlock *Succ : BI->successors())
      if (!L.contains(Succ) && Succ->getTerminatingDeoptimizeCall())
        return SimpleLoopUnswitchPass().run(L, AM, AR, U);
  return PreservedAnalyses::all();
}
