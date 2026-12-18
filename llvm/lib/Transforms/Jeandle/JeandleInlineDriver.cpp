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
// pass-manager-like wrapper around single-round inlining and future
// devirtualization refinement. It follows the same shape as
// DevirtSCCRepeatedPass: run one step, invalidate analyses for that step,
// intersect the preserved analyses, and iterate while the driver-specific
// progress condition holds.
//
// This is intentionally not a plain ModulePassManager. The driver must consume
// step-specific inline results, such as ExposedNewCallSites, to decide when the
// repeat loop has reached a fixed point. Standard pass managers only propagate
// PreservedAnalyses, so the repeat policy has to live in this wrapper.
//
//===----------------------------------------------------------------------===//

#include "llvm/Transforms/Jeandle/JeandleInliner.h"

#include "llvm/ADT/SmallVector.h"
#include "llvm/Analysis/Jeandle/PartialEscapeUtils.h"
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
#include "llvm/Transforms/Scalar/EarlyCSE.h"
#include "llvm/Transforms/Scalar/InstSimplifyPass.h"
#include "llvm/Transforms/Scalar/SimplifyCFG.h"
#include "llvm/Transforms/Utils/Local.h"
#include "llvm/Transforms/Utils/LoopSimplify.h"

#include <chrono>
#include <utility>

#define DEBUG_TYPE "jeandle-inline-driver"

using namespace llvm;

using llvm::jeandle::getRootJavaMethodFunction;
using llvm::jeandle::isJeandleJavaMethod;
using llvm::jeandle::isRootJavaMethodFunction;

namespace {
enum class InlinePEAMode { Off, Converged };
cl::opt<InlinePEAMode> InlinePEA(
    "jeandle-inline-pea", cl::init(InlinePEAMode::Converged),
    cl::desc("Experimental PEA feedback into Java inline"),
    cl::values(clEnumValN(InlinePEAMode::Off, "off", "Original schedule"),
               clEnumValN(InlinePEAMode::Converged, "converged",
                          "Bounded PEA feedback before devirtualization")));
cl::opt<unsigned> InlinePEABudget("jeandle-inline-pea-budget", cl::init(4));
cl::opt<bool> TraceInlinePEA("jeandle-inline-pea-trace", cl::init(false));
} // namespace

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
// level, plus whether devirtualization exposes new monomorphic call sites or
// bounded early PEA has more iterations to run.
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

static PreservedAnalyses runRootEarlyPEA(Module &M, ModuleAnalysisManager &MAM,
                                         bool &ReachedIterationLimit) {
  ReachedIterationLimit = false;
  Function *Root = getRootJavaMethodFunction(M);
  if (!Root)
    return PreservedAnalyses::all();
  auto &FAM = MAM.getResult<FunctionAnalysisManagerModuleProxy>(M).getManager();
  FunctionPassManager FPM;
  // Inline cleanup has already simplified the root. Only restore loop form
  // before analysis; PEA canonicalizes again after each transform round.
  FPM.addPass(LoopSimplifyPass());
  FPM.addPass(PartialEscapeIterative(&ReachedIterationLimit));
  auto PA = FPM.run(*Root, FAM);
  PA.preserve<FunctionAnalysisManagerModuleProxy>();
  PA.preserveSet<AllAnalysesOn<Function>>();
  return PA;
}

static bool hasInlinePEAOpportunity(Function &F) {
  bool HasAllocation = false;
  bool HasInvocation = false;
  for (Instruction &I : instructions(F)) {
    auto *CB = dyn_cast<CallBase>(&I);
    if (!CB)
      continue;
    HasAllocation |= jeandle::pea::isJeandleAllocation(CB);
    if (auto *II = dyn_cast<InvokeInst>(CB)) {
      // Method-handle invokes can already be marked monomorphic while their
      // actual target still depends on a stored MethodHandle or MemberName.
      HasInvocation |= II->hasFnAttr(jeandle::Attribute::MhIntrinsicName) ||
                       (!II->hasFnAttr(jeandle::Attribute::MonomorphicTarget) &&
                        getJavaVirtualCallSite(*II).has_value());
    }
    if (HasAllocation && HasInvocation)
      return true;
  }
  // Scalar replacement without another Java target belongs to late PEA,
  // after the high-tier loop optimizations have exposed all allocations.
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

  // The driver owns the inline/devirtualization loop. Keeping InlineScopes here
  // lets future devirtualization steps preserve JVM callback scope IDs across
  // IR rewrites instead of trying to infer scope from a freshly scanned root
  // body.
  //
  // Loop shape:
  //   1. Run one inline round. The round tags every newly exposed call site
  //      with inline-scope-id metadata.
  //   2. Per-round cleanup: lower the phase-0 JavaOp
  //      calls exposed by this round and simplify the root. Runs even when the
  //      round exposed no new *monomorphic* call sites, so a callee body that
  //      only brought in phase-0 JavaOp calls still gets them lowered.
  //   3. In converged mode, expose virtual field values with bounded PEA
  //      before static CHA, then clean up and refine CHA targets.
  //   4. Run profile refinement after the PEA/CHA feedback. The next round
  //      admits static and profile targets together in root IR order under
  //      the VM's inline budgets. Rewrites retain inline-scope-id and
  //      deopt/BCI information for that round.
  //   5. Continue when refinement changes an invocation or early PEA hits
  //      its inner cap with feedback budget and opportunities remaining;
  //      rescan the root IR in the next inline round.
  unsigned EarlyPEARuns = 0;
  auto Refine = [&](auto &Pass) {
    auto &FAM =
        MAM.getResult<FunctionAnalysisManagerModuleProxy>(M).getManager();
    PreservedAnalyses PA = Pass.run(*RootFunction, FAM);
    bool Targets = !PA.areAllPreserved();
    FAM.invalidate(*RootFunction, PA);
    PA.preserveSet<AllAnalysesOn<Function>>();
    PA.preserve<FunctionAnalysisManagerModuleProxy>();
    updateDriverPreservedAnalyses(M, MAM, DriverPA, std::move(PA));
    Changed |= Targets;
    return Targets;
  };
  auto TryEarlyPEA = [&](unsigned Iteration) {
    if (!RootFunction || InlinePEA == InlinePEAMode::Off ||
        !jeandle::isPEAEnabled() ||
        EarlyPEARuns >= std::min(InlinePEABudget.getValue(), 16u) ||
        !hasInlinePEAOpportunity(*RootFunction))
      return false;
    ++EarlyPEARuns;
    auto Start = std::chrono::steady_clock::now();
    if (TraceInlinePEA)
      errs() << "INLINE-PEA begin function=" << RootFunction->getName()
             << " iteration=" << Iteration << " run=" << EarlyPEARuns << "\n";
    bool ReachedIterationLimit = false;
    auto PA = runRootEarlyPEA(M, MAM, ReachedIterationLimit);
    bool PEAChanged = !PA.areAllPreserved();
    Changed |= PEAChanged;
    updateDriverPreservedAnalyses(M, MAM, DriverPA, std::move(PA));
    if (PEAChanged) {
      auto CleanupPA = runRootInstSimplify(M, MAM);
      Changed |= !CleanupPA.areAllPreserved();
      updateDriverPreservedAnalyses(M, MAM, DriverPA, std::move(CleanupPA));
    }
    if (TraceInlinePEA)
      errs() << "INLINE-PEA end function=" << RootFunction->getName()
             << " iteration=" << Iteration << " changed=" << PEAChanged
             << " scopes=" << InlineScopes.size() << " us="
             << std::chrono::duration_cast<std::chrono::microseconds>(
                    std::chrono::steady_clock::now() - Start)
                    .count()
             << "\n";
    return ReachedIterationLimit &&
           EarlyPEARuns < std::min(InlinePEABudget.getValue(), 16u) &&
           hasInlinePEAOpportunity(*RootFunction);
  };
  bool HitIterationLimit = true;
  for (unsigned Iteration = 0; Iteration < MaxInlineDriverIterations;
       ++Iteration) {

    // Inline one round.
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
      FunctionAnalysisManager &FAM =
          MAM.getResult<FunctionAnalysisManagerModuleProxy>(M).getManager();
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

    if (RootFunction && TraceInlinePEA && InlinePEA != InlinePEAMode::Off)
      errs() << "INLINE-PEA round function=" << RootFunction->getName()
             << " iteration=" << Iteration << " scopes=" << InlineScopes.size()
             << " changed=" << RoundChanged << "\n";

    bool AddedMonomorphicTargets = false;
    bool NeedsMorePEA = false;
    if (RootFunction && InlinePEA == InlinePEAMode::Converged &&
        jeandle::getVMCallbacks()) {
      // Refine even if the inlinee exposed no calls: replacing an existing
      // receiver or a guard from the previous round can reveal another target.
      NeedsMorePEA = TryEarlyPEA(Iteration);
      AddedMonomorphicTargets = Refine(Devirtualization);
      AddedMonomorphicTargets |= Refine(ProfileDevirt);
    } else if (InlineResult.ExposedNewCallSites) {
      AddedMonomorphicTargets = Refine(Devirtualization);
      AddedMonomorphicTargets |= Refine(ProfileDevirt);
    }
    if (!AddedMonomorphicTargets && !NeedsMorePEA) {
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

  FunctionAnalysisManager &FAM =
      MAM.getResult<FunctionAnalysisManagerModuleProxy>(M).getManager();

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
