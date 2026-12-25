//===- JeandleInlineDriver.cpp - Jeandle inline driver --------------------===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// This file implements the Jeandle inline driver. The driver is a
// pass-manager-like wrapper around single-round inlining, devirtualization
// refinement and a single-round partial escape analysis (PEA) refinement,
// run to a fixpoint. It follows the same shape as DevirtSCCRepeatedPass: run
// one step, invalidate analyses for that step, intersect the preserved
// analyses, and iterate while the driver-specific progress condition holds.
//
// Each iteration has three steps:
//   A. One inline round plus the per-round root cleanup.
//   B. Devirtualization (CHA, then profile-guided) whenever step A changed
//      IR. A newly tagged monomorphic call site is picked up by the next
//      inline round.
//   C. PEA refinement, only when inlining and devirtualization are idle:
//      a light cleanup followed by one PEA round on the root. PEA can
//      replace a field load with the value stored into a virtual object,
//      which exposes the exact type of a receiver and lets step B
//      devirtualize a call site that neither step could resolve before.
//
// This is intentionally not a plain ModulePassManager. The driver must
// consume step-specific results, such as the PEA transform's own progress
// report, to decide when the repeat loop has reached a fixed point. Standard
// pass managers only propagate PreservedAnalyses, so the repeat policy has
// to live in this wrapper.
//
//===----------------------------------------------------------------------===//

#include "llvm/Transforms/Jeandle/JeandleInliner.h"

#include "llvm/ADT/SmallVector.h"
#include "llvm/ADT/Statistic.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/Jeandle/Attributes.h"
#include "llvm/IR/Jeandle/JeandleUtils.h"
#include "llvm/IR/Jeandle/Metadata.h"
#include "llvm/IR/Jeandle/VMCallback.h"
#include "llvm/IR/Jeandle/VMCallbackLog.h"
#include "llvm/IR/Module.h"
#include "llvm/IR/PassManager.h"
#include "llvm/Support/CommandLine.h"
#include "llvm/Support/Debug.h"
#include "llvm/Support/ErrorHandling.h"
#include "llvm/Support/raw_ostream.h"
#include "llvm/Transforms/InstCombine/InstCombine.h"
#include "llvm/Transforms/Jeandle/CHADevirtualization.h"
#include "llvm/Transforms/Jeandle/JavaOperationDeletion.h"
#include "llvm/Transforms/Jeandle/JavaOperationLower.h"
#include "llvm/Transforms/Jeandle/JeandleTransformUtils.h"
#include "llvm/Transforms/Jeandle/PartialEscapeIterative.h"
#include "llvm/Transforms/Jeandle/ProfileDevirtualization.h"
#include "llvm/Transforms/Jeandle/RecoverTypeInfo.h"
#include "llvm/Transforms/Jeandle/RepeatedConstantFolding.h"
#include "llvm/Transforms/Jeandle/TypeCheckElimination.h"
#include "llvm/Transforms/Scalar/ADCE.h"
#include "llvm/Transforms/Scalar/CorrelatedValuePropagation.h"
#include "llvm/Transforms/Scalar/EarlyCSE.h"
#include "llvm/Transforms/Scalar/InstSimplifyPass.h"
#include "llvm/Transforms/Scalar/SimplifyCFG.h"
#include "llvm/Transforms/Utils/Local.h"
#include "llvm/Transforms/Utils/LoopSimplify.h"

#include <algorithm>
#include <utility>

#define DEBUG_TYPE "jeandle-inline-driver"

using namespace llvm;

using llvm::jeandle::getRootJavaMethodFunction;
using llvm::jeandle::isJeandleJavaMethod;
using llvm::jeandle::isRootJavaMethodFunction;

STATISTIC(NumInlineDriverPEARounds,
          "Number of PEA refinement rounds run by the inline driver");
STATISTIC(NumInlineDriverPEAProductive,
          "Number of productive PEA refinement rounds in the inline driver");
STATISTIC(
    NumInlineDriverDevirtAfterPEA,
    "Number of call sites devirtualized after a PEA refinement round");

// Maximum number of productive PEA refinement rounds of one driver run. Only
// rounds in which the PEA transform itself changed IR consume the budget; a
// round whose IR change comes from canonicalization alone is free. 0 disables
// the refinement step.
static cl::opt<unsigned> JeandleInlinePEARounds(
    "jeandle-inline-pea-rounds", cl::init(2), cl::Hidden,
    cl::desc(
        "Jeandle inline driver: maximum number of productive PEA refinement "
        "rounds. 0 disables the refinement step."));

static void eraseInlineScopeIDs(Function &RootFunction) {
  // inline-scope-id is private scheduling metadata produced and consumed only
  // by this driver. Removing it before returning does not change the program IR
  // seen by later passes, so it is intentionally not reported through
  // PreservedAnalyses.
  for (Instruction &I : instructions(RootFunction)) {
    auto *CB = dyn_cast<CallBase>(&I);
    if (!CB || !CB->getMetadata(jeandle::Metadata::InlineScopeID))
      continue;
    CB->setMetadata(jeandle::Metadata::InlineScopeID, nullptr);
  }
}

static bool specializeCallerClass(Function &RootFunction,
                                  ArrayRef<JeandleInlineScope> InlineScopes) {
  Module &M = *RootFunction.getParent();
  const jeandle::VMCallbacks *VC = jeandle::getVMCallbacks();
  if (!M.getNamedMetadata(jeandle::Metadata::JavaMethodCompilation) || !VC ||
      !VC->GetCallerClass || !VC->GetOopHandleName)
    return false;

  SmallVector<CallBase *, 8> Candidates;
  for (Instruction &I : instructions(RootFunction)) {
    auto *CB = dyn_cast<CallBase>(&I);
    if (!CB || !CB->hasFnAttr("jeandle-caller-class") ||
        !isa<CallInst, InvokeInst>(CB) || !CB->getCalledFunction() ||
        !CB->arg_empty() || CB->getFunctionType()->isVarArg() ||
        !jeandle::isWideOopType(CB->getType()) ||
        CB->getCallingConv() != CallingConv::Hotspot_JIT ||
        CB->hasOperandBundlesOtherThan({LLVMContext::OB_deopt}))
      continue;
    if (auto *CI = dyn_cast<CallInst>(CB); CI && CI->isMustTailCall())
      continue;
    Candidates.push_back(CB);
  }

  bool Changed = false;
  for (CallBase *CB : Candidates) {
    int ScopeID = -1;
    if (MDNode *MD = CB->getMetadata(jeandle::Metadata::InlineScopeID)) {
      if (MD->getNumOperands() != 1)
        continue;
      auto *Scope =
          mdconst::dyn_extract_or_null<ConstantInt>(MD->getOperand(0));
      if (!Scope || !Scope->getType()->isIntegerTy(32))
        continue;
      ScopeID = static_cast<int>(Scope->getSExtValue());
      if (ScopeID < -1 ||
          (ScopeID >= 0 && unsigned(ScopeID) >= InlineScopes.size()))
        continue;
    }

    int MirrorID = VC->GetCallerClass(ScopeID);
    if (MirrorID < 0)
      continue;

    IRBuilder<> Builder(CB);
    LoadInst *Mirror = createConstOopLoad(M, Builder, MirrorID);
    CB->replaceAllUsesWith(Mirror);
    // The VM proved that this stack query has a constant result and cannot
    // throw. Convert invokes with LLVM's EH utility so unwind PHIs lose the
    // removed edge before the now-redundant call is erased.
    if (auto *II = dyn_cast<InvokeInst>(CB))
      CB = changeToCall(II);
    CB->eraseFromParent();
    Changed = true;
  }
  return Changed;
}

static bool eraseAvailableExternallyJavaMethods(Module &M,
                                                Function *RootFunction,
                                                FunctionAnalysisManager &FAM) {
  SmallVector<Function *, 16> Candidates;
  bool Changed = false;

  for (Function &F : M) {
    if (&F == RootFunction || !isJeandleJavaMethod(F) ||
        !F.hasAvailableExternallyLinkage())
      continue;
    Candidates.push_back(&F);
  }

  for (Function *F : Candidates) {
    if (F->isDeclaration())
      continue;
    FAM.clear(*F, F->getName());
    F->deleteBody();
    Changed = true;
  }

  for (Function *F : Candidates) {
    if (!F->use_empty())
      continue;
    FAM.clear(*F, F->getName());
    F->eraseFromParent();
    Changed = true;
  }

  return Changed;
}

static void updateDriverPreservedAnalyses(Module &M, ModuleAnalysisManager &MAM,
                                          PreservedAnalyses &DriverPA,
                                          PreservedAnalyses StepPA) {
  MAM.invalidate(M, StepPA);
  DriverPA.intersect(std::move(StepPA));
}

// Normal termination is controlled by VM inline policy, such as max inline
// level, plus whether devirtualization exposes new monomorphic call sites.
// Keep a large hard cap here only as a last-resort guard against future
// refinement passes accidentally creating a non-converging driver loop. It is
// not a normal compile-time or inline-aggressiveness tuning knob; those should
// stay in the VM policy layer.
static constexpr unsigned MaxInlineDriverIterations = 512;

static PreservedAnalyses runRootInstSimplify(Module &M,
                                             ModuleAnalysisManager &MAM) {
  bool Changed = false;
  Function *RootFunction = getRootJavaMethodFunction(M);
  if (!RootFunction) {
    return PreservedAnalyses::all();
  }

  FunctionAnalysisManager &FAM =
      MAM.getResult<FunctionAnalysisManagerModuleProxy>(M).getManager();

  // Per-round root cleanup, mirroring the O3 "simplify after inline" cleanup.
  //   - InstSimplify: cheap local instruction folding, no CFG rewrite.
  //   - RecoverTypeInfo: re-attach !java-klass metadata that the previous
  //     round's EarlyCSE/InstCombine load CSE stripped, so this round's
  //     TypeCheckElimination still sees declared field types.
  //   - TypeCheckElimination: fold jeandle.check_instanceof to constants,
  //     exposing monomorphic call sites for the next devirtualization round.
  //   - RepeatedConstantFolding: fold constant fields to a fixed point,
  //     pruning newly dead paths between iterations.
  //   - EarlyCSE: common-subexpression elimination (also load CSE), removes
  //     redundant computation.
  //   - InstCombine: instruction simplification + constant folding/
  //     propagation, and removal of dead instructions.
  //   - SimplifyCFG: remove unreachable blocks, merge blocks, fold branches.
  //   - ADCE: aggressive dead-code elimination.
  FunctionPassManager FPM;
  FPM.addPass(InstSimplifyPass());
  FPM.addPass(RecoverTypeInfo());
  FPM.addPass(TypeCheckElimination());
  FPM.addPass(RepeatedConstantFolding());
  FPM.addPass(EarlyCSEPass());
  FPM.addPass(InstCombinePass());
  FPM.addPass(SimplifyCFGPass());
  FPM.addPass(ADCEPass());
  FPM.addPass(RecoverTypeInfo()); // Recover type information in the end.

  PreservedAnalyses RootPA = FPM.run(*RootFunction, FAM);
  Changed |= !RootPA.areAllPreserved();

  if (!Changed)
    return PreservedAnalyses::all();

  RootPA.preserve<FunctionAnalysisManagerModuleProxy>();
  return RootPA;
}

static unsigned countMonomorphicTargetCallSites(const Function &F) {
  unsigned Count = 0;
  for (const Instruction &I : instructions(F)) {
    auto *CB = dyn_cast<CallBase>(&I);
    if (CB && CB->hasFnAttr(jeandle::Attribute::MonomorphicTarget))
      ++Count;
  }
  return Count;
}

// CHA and profile-guided devirtualization of the root's Java call sites. Each
// pass sees analyses invalidated by the previous one. Returns whether either
// pass changed IR, i.e. whether a call site gained a monomorphic target.
static bool runDevirt(Function &Root, FunctionAnalysisManager &FAM,
                      CHADevirtualization &Devirtualization,
                      ProfileDevirtualization &ProfileDevirt) {
  PreservedAnalyses CHAPA = Devirtualization.run(Root, FAM);
  FAM.invalidate(Root, CHAPA);
  PreservedAnalyses ProfileDevirtPA = ProfileDevirt.run(Root, FAM);
  FAM.invalidate(Root, ProfileDevirtPA);
  return !CHAPA.areAllPreserved() || !ProfileDevirtPA.areAllPreserved();
}

// Outcome of one PEA refinement round on the root.
//   IRChanged: the PEA round changed IR, through the transform or through its
//     canonicalization. Devirtualization gets another chance either way.
//   TransformChanged: the PEA transform itself changed IR. Only this consumes
//     the refinement budget.
//   AnyChanged: any sub-pass of the round changed IR, including the cleanup
//     before PEA and the type recovery after it. The loop control ignores it;
//     the driver's exit PreservedAnalyses must not.
struct RootPEAResult {
  bool IRChanged = false;
  bool TransformChanged = false;
  bool AnyChanged = false;
};

// One single-round PEA refinement of the root. PEA runs on the root directly:
// PartialEscapeAnalysis and PartialEscapeTransform are gated only on the
// module-level java-method-compilation metadata, so no adaptor is needed.
static RootPEAResult runRootPEA(Function &Root, FunctionAnalysisManager &FAM) {
  bool AnyChanged = false;
  // Run a sub-pass directly and invalidate the function analyses with its
  // PreservedAnalyses, mirroring FunctionPassManager between adjacent passes
  // so cached analyses stay fresh for the next sub-pass.
  auto runAndInvalidate = [&](auto &&Pass) {
    PreservedAnalyses PA = Pass.run(Root, FAM);
    FAM.invalidate(Root, PA);
    AnyChanged |= !PA.areAllPreserved();
  };

  // Light pre-PEA cleanup, the correctness-relevant subset of the pre-PEA
  // pipeline cleanup (Pipeline.cpp), without the loop cluster:
  //   - ADCE + SimplifyCFG: PEA's merges and PHIs must not see statically
  //     unreachable edges; a dead arm would otherwise contribute no-op
  //     values and cause spurious materializations.
  //   - LoopSimplify: PEA's loop processing relies on canonical loops and
  //     bails conservatively on irreducible ones.
  //   - CorrelatedValuePropagation: carries branch facts into nullable
  //     selects and their deopt uses, so PEA does not treat a conditional
  //     virtual identity as an observation.
  //   - InstCombine: exposes further foldable conditions.
  // The refinement may run right after a devirtualization that changed IR but
  // whose target the VM declined to inline, so the root has not necessarily
  // been cleaned up by the per-round root cleanup.
  runAndInvalidate(ADCEPass());
  runAndInvalidate(SimplifyCFGPass());
  runAndInvalidate(LoopSimplifyPass());
  runAndInvalidate(CorrelatedValuePropagationPass());
  runAndInvalidate(InstCombinePass());

  // A single round: for type resolution the first round's load-to-store
  // replacement is sufficient. Nested merges that need a second round are
  // left to the full PEA after the driver.
  bool TransformChanged = false;
  PartialEscapeIterative PEA(/*MaxRounds=*/1);
  PreservedAnalyses PEAPA = PEA.run(Root, FAM, &TransformChanged);
  FAM.invalidate(Root, PEAPA);
  const bool IRChanged = !PEAPA.areAllPreserved();
  AnyChanged |= IRChanged;

  // PEA's canonicalization includes InstCombine, which strips !java-klass
  // from surviving loads. Recover it so the following devirtualization sees
  // complete type seeds.
  runAndInvalidate(RecoverTypeInfo());

  return {IRChanged, TransformChanged, AnyChanged};
}

// PEA refinement can only pay off when the root has an allocation to
// virtualize and a Java call that the exposed type could help devirtualize
// or inline. One pass over the root's instructions answers both.
static bool rootHasAllocationAndJavaCall(const Function &Root) {
  bool HasAlloc = false;
  bool HasJavaCall = false;
  for (const Instruction &I : instructions(Root)) {
    auto *CB = dyn_cast<CallBase>(&I);
    if (!CB)
      continue;
    const Function *Callee = CB->getCalledFunction();
    if (!Callee)
      continue;
    if (Callee->getName() == "jeandle.new_instance" ||
        Callee->getName() == "jeandle.new_array")
      HasAlloc = true;
    if (isJeandleJavaMethod(*Callee))
      HasJavaCall = true;
    if (HasAlloc && HasJavaCall)
      return true;
  }
  return false;
}

PreservedAnalyses JeandleInlineDriver::run(Module &M,
                                           ModuleAnalysisManager &MAM) {
  jeandle::registerInlineCalleeIRReplayMaterializer(
      &jeandle::detail::materializeInlineCalleeIRForReplay);
  // ReplayM is parsed into M's LLVMContext, so context-uniqued constants may
  // share use-lists with M. Keep the replay state scoped to this driver run so
  // later passes cannot leave cross-module uses in thread-local replay state.
  struct InlineCalleeReplayScope {
    explicit InlineCalleeReplayScope(Module &M) : ReplayModuleScope(M) {}
    ~InlineCalleeReplayScope() {
      jeandle::detail::clearInlineCalleeReplayState();
    }

    jeandle::VMCallbackReplayModuleScope ReplayModuleScope;
  } ReplayScope(M);

  JeandleInliner Inliner(InlineAccessorsOnly);
  CHADevirtualization Devirtualization;
  ProfileDevirtualization ProfileDevirt;
  SmallVector<JeandleInlineScope, 16> InlineScopes;
  PreservedAnalyses DriverPA = PreservedAnalyses::all();
  Function *RootFunction = getRootJavaMethodFunction(M);
  bool Changed = false;

  FunctionAnalysisManager &FAM =
      MAM.getResult<FunctionAnalysisManagerModuleProxy>(M).getManager();

  // The driver owns the inline/devirtualization/PEA fixpoint. Keeping
  // InlineScopes here lets the devirtualization and PEA steps preserve JVM
  // callback scope IDs across IR rewrites instead of trying to infer scope
  // from a freshly scanned root body.
  //
  // Loop shape, per iteration:
  //   A. Run one inline round. The round tags every newly exposed call site
  //      with inline-scope-id metadata. When the round (or caller-class
  //      specialization) changed IR, run the per-round cleanup
  //      (runRootInstSimplify): lower the phase-0 JavaOp calls exposed by
  //      this round and simplify the root. The cleanup runs even when the
  //      round exposed no new *monomorphic* call sites, so a callee body that
  //      only brought in phase-0 JavaOp calls still gets them lowered.
  //   B. When step A changed IR, run devirtualization. It must propagate
  //      inline-scope-id and deopt/BCI information when it clones or replaces
  //      calls. A call site that gains a monomorphic target is inlined by
  //      the next iteration's step A, so the loop continues.
  //   C. Only when steps A and B are idle, run one PEA refinement round. PEA
  //      is the most expensive step, so it never interleaves with the inline
  //      rounds: it runs at an idle point, and only if the IR changed since
  //      the previous refinement (DirtyForPEA) and the budget of productive
  //      rounds is not exhausted. A round that changes IR is followed by
  //      another devirtualization attempt; the loop then continues so the
  //      inline round re-asks the VM with the new targets.
  // The loop stops when an iteration makes no progress at all.
  //
  // PEA refinement is enabled only with a root, PEA switched on
  // (-jeandle-pea and a nonzero -jeandle-pea-iterations), VM callbacks (the
  // step runs RecoverTypeInfo, which requires them, so a callback-less
  // `opt -passes=jeandle-inline-driver` run skips the step) and a nonzero
  // round budget; a zero budget is the single disabled signal for step C.
  bool PEAEnabled = RootFunction && jeandle::isPEAEnabled() &&
                    jeandle::getVMCallbacks() != nullptr;
  unsigned PEABudget = PEAEnabled ? JeandleInlinePEARounds : 0;
  // Set initially so the first idle point probes PEA even when no inline
  // round ever changes IR, and set again whenever an inline round changes
  // IR or a devirtualization after PEA tags a new call site.
  bool DirtyForPEA = PEABudget > 0;

  // Devirtualization shared by steps B and C. Each pass invalidates the
  // analyses it changed eagerly, so only the module-level bookkeeping remains:
  // preserve the proxy and the remaining function analyses so the module
  // manager does not discard unrelated function-analysis caches.
  auto runDevirtStep = [&](unsigned Iteration, const char *Step) {
    bool AddedMonomorphicTargets =
        runDevirt(*RootFunction, FAM, Devirtualization, ProfileDevirt);
    if (AddedMonomorphicTargets) {
      Changed = true;
      PreservedAnalyses DevirtModulePA;
      DevirtModulePA.preserveSet<AllAnalysesOn<Function>>();
      DevirtModulePA.preserve<FunctionAnalysisManagerModuleProxy>();
      updateDriverPreservedAnalyses(M, MAM, DriverPA,
                                    std::move(DevirtModulePA));
    }
    LLVM_DEBUG(dbgs() << "JeandleInlineDriver: iteration " << Iteration
                      << " step " << Step << " devirtualization "
                      << (AddedMonomorphicTargets ? "changed IR" : "idle")
                      << "\n");
    return AddedMonomorphicTargets;
  };

  bool HitIterationLimit = true;
  for (unsigned Iteration = 0; Iteration < MaxInlineDriverIterations;
       ++Iteration) {

    // Step A: inline one round, then clean up when the round changed IR.
    InlineRoundResult InlineResult =
        Inliner.runInlineRound(M, MAM, InlineScopes);
    bool RoundChanged = !InlineResult.PA.areAllPreserved();
    Changed |= RoundChanged;

    if (RoundChanged) {
      updateDriverPreservedAnalyses(M, MAM, DriverPA,
                                    std::move(InlineResult.PA));
    }

    // Only root copies have committed caller scopes. Keep cached inlinee
    // definitions unchanged so another caller can reuse their stack query.
    bool SpecializedCaller =
        RootFunction && specializeCallerClass(*RootFunction, InlineScopes);
    if (SpecializedCaller) {
      FAM.invalidate(*RootFunction, PreservedAnalyses::none());
      PreservedAnalyses CallerPA;
      CallerPA.preserve<FunctionAnalysisManagerModuleProxy>();
      CallerPA.preserveSet<AllAnalysesOn<Function>>();
      updateDriverPreservedAnalyses(M, MAM, DriverPA, std::move(CallerPA));
      Changed = true;
    }

    if (RoundChanged || SpecializedCaller) {
      // Lower phase-0 JavaOp call sites exposed by the previous inline round's
      // inlining.
      PreservedAnalyses JavaOpLowerPA = JavaOperationLower(0).run(M, MAM);
      Changed |= !JavaOpLowerPA.areAllPreserved();
      updateDriverPreservedAnalyses(M, MAM, DriverPA, std::move(JavaOpLowerPA));

      auto PrunePA = JavaOperationDeletion(JavaOperationDeletion::BeforeInline)
                         .run(M, MAM);
      Changed |= !PrunePA.areAllPreserved();
      updateDriverPreservedAnalyses(M, MAM, DriverPA, std::move(PrunePA));

      // Per-round cleanup.
      PreservedAnalyses CleanupPA = runRootInstSimplify(M, MAM);
      Changed |= !CleanupPA.areAllPreserved();
      updateDriverPreservedAnalyses(M, MAM, DriverPA, std::move(CleanupPA));
    }

    LLVM_DEBUG(dbgs() << "JeandleInlineDriver: iteration " << Iteration
                      << " step A: inline round "
                      << (RoundChanged ? "changed IR" : "idle")
                      << " (exposed new call sites: "
                      << InlineResult.ExposedNewCallSites << "), budget "
                      << PEABudget << "\n");

    // Step B: devirtualize whenever step A changed IR. Devirtualization may
    // rewrite the root IR and replace CallBase objects exposed by the inline
    // round. Do not carry a cross-step worklist through this point; the next
    // inline round rescans the root function and reads the preserved
    // inline-scope-id metadata from surviving/generated call sites.
    bool Progress = RoundChanged || SpecializedCaller;
    if (Progress) {
      DirtyForPEA = true;
      runDevirtStep(Iteration, "B");
    }

    // Step C: PEA refinement at an idle point. PEABudget > 0 is a hard gate:
    // once the budget is exhausted step B may still mark the IR dirty, but
    // the refinement never runs again and the budget never decrements below
    // zero.
    if (!Progress && DirtyForPEA && PEABudget > 0 &&
        rootHasAllocationAndJavaCall(*RootFunction)) {
      LLVM_DEBUG(dbgs() << "JeandleInlineDriver: iteration " << Iteration
                        << " step C: running PEA refinement, budget "
                        << PEABudget << "\n");
      RootPEAResult PEAResult = runRootPEA(*RootFunction, FAM);
      ++NumInlineDriverPEARounds;
      // Only the PEA transform's own output is productive and consumes the
      // budget; a round that only canonicalized the IR is a free probe that
      // still lets devirtualization look at the simplified IR.
      if (PEAResult.TransformChanged) {
        --PEABudget;
        ++NumInlineDriverPEAProductive;
      }

      // Any change by the round's sub-passes, the cleanup before PEA and the
      // type recovery after it included, must reach the driver's exit
      // PreservedAnalyses: module analyses derived from the root IR are
      // invalidated through it, even when PEA itself was idle and the loop
      // does not continue. Function analyses were invalidated eagerly by the
      // sub-passes, so preserve them and the proxy.
      if (PEAResult.AnyChanged) {
        Changed = true;
        PreservedAnalyses PEAModulePA;
        PEAModulePA.preserveSet<AllAnalysesOn<Function>>();
        PEAModulePA.preserve<FunctionAnalysisManagerModuleProxy>();
        updateDriverPreservedAnalyses(M, MAM, DriverPA,
                                      std::move(PEAModulePA));
      }

      if (PEAResult.IRChanged) {
        unsigned MonomorphicBefore =
            countMonomorphicTargetCallSites(*RootFunction);
        bool DevirtChanged = runDevirtStep(Iteration, "C");
        int MonomorphicDelta =
            static_cast<int>(countMonomorphicTargetCallSites(*RootFunction)) -
            static_cast<int>(MonomorphicBefore);
        // A rewrite may consume more tagged sites than it adds. The statistic
        // takes an unsigned count, so a negative delta saturates at zero.
        NumInlineDriverDevirtAfterPEA += std::max(MonomorphicDelta, 0);
        // Only new devirtualization results make the IR dirty for PEA again;
        // otherwise PEA has reached its fixpoint on the current IR.
        DirtyForPEA = DevirtChanged;
        // Let the next inline round re-ask the VM: devirtualization may have
        // produced a new target, or the VM may relax its inlining policy on
        // the simplified IR.
        Progress = true;
        LLVM_DEBUG(dbgs() << "JeandleInlineDriver: iteration " << Iteration
                          << " step C: PEA changed IR (transform productive: "
                          << PEAResult.TransformChanged << "), budget left "
                          << PEABudget << "\n");
      } else {
        DirtyForPEA = false;
        // PEA itself changed nothing (transform and canonicalization alike);
        // the pre-PEA cleanup or RecoverTypeInfo may still have, which
        // AnyChanged records for the driver's exit PreservedAnalyses.
        LLVM_DEBUG(dbgs() << "JeandleInlineDriver: iteration " << Iteration
                          << " step C: PEA left the IR unchanged (PEA changed: "
                          << PEAResult.IRChanged
                          << ", transform changed: "
                          << PEAResult.TransformChanged
                          << ", any sub-pass changed: "
                          << PEAResult.AnyChanged << "), budget "
                          << PEABudget << "\n");
      }
    }

    if (!Progress) {
      HitIterationLimit = false;
      break;
    }
  }

  if (HitIterationLimit) {
    LLVM_DEBUG(dbgs() << "JeandleInlineDriver: inline loop reached "
                      << MaxInlineDriverIterations
                      << " iterations; this indicates an abnormal long inline "
                         "loop, stopping inline early. Please investigate the "
                         "inline/devirtualization convergence.\n");
  }

  // inline-scope-id is driver-local scheduling state. It is only needed while
  // the driver loop is active so devirtualization rewrites can preserve scope
  // IDs for the next inline round. Drop it before leaving the driver to avoid
  // leaking stale scope IDs into later optimizations or a future driver
  // invocation.
  if (RootFunction)
    eraseInlineScopeIDs(*RootFunction);

  if (!Changed)
    return PreservedAnalyses::all();

  // Notify the VM before available_externally callee bodies are removed. The
  // JVM uses this point to snapshot a replay side module containing the IR
  // materialized through GetInlineCalleeIR during this inline driver run.
  const jeandle::VMCallbacks *VC = jeandle::getVMCallbacks();
  if (VC && VC->RecordInliningComplete) {
    bool Recorded = VC->RecordInliningComplete();
    assert(Recorded && "RecordInliningComplete must succeed or be handled by "
                       "the JVM before returning");
    (void)Recorded;
  }

  // Callee IR requested from the JVM is available_externally: it is useful for
  // optimization, but should not remain as a definition after the inline driver
  // is done. If such a method still has uses, delete only its body so existing
  // references stay valid as declarations; otherwise erase the function.
  bool RemovedCalleeIR =
      eraseAvailableExternallyJavaMethods(M, RootFunction, FAM);

  if (RemovedCalleeIR) {
    PreservedAnalyses CleanupPA;
    // eraseAvailableExternallyJavaMethods clears FAM entries for every callee
    // it mutates or erases. Preserve the proxy and remaining function analyses
    // so the module manager does not discard unrelated function-analysis
    // caches.
    CleanupPA.preserve<FunctionAnalysisManagerModuleProxy>();
    CleanupPA.preserveSet<AllAnalysesOn<Function>>();
    updateDriverPreservedAnalyses(M, MAM, DriverPA, std::move(CleanupPA));
  }

  // Like PassManagerImpl.h, invalidation for the current module has already
  // been performed after each driver step. Preserve the remaining cached module
  // analyses for the outer pass manager.
  DriverPA.preserveSet<AllAnalysesOn<Module>>();
  return DriverPA;
}
