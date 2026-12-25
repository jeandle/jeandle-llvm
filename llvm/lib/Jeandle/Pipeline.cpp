//===- Pipeline.cpp - Jeandle Pipeline ------------------------------------===//
//
// Copyright (c) 2025, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "llvm/Jeandle/Pipeline.h"
#include "llvm/Analysis/Jeandle/JeandleRuntimeMemoryAA.h"
#include "llvm/IR/PassManager.h"
#include "llvm/Support/CommandLine.h"
#include "llvm/Transforms/IPO/GlobalDCE.h"
#include "llvm/Transforms/InstCombine/InstCombine.h"
#include "llvm/Transforms/Jeandle/ArrayLengthOptimization.h"
#include "llvm/Transforms/Jeandle/BitShuffleFolding.h"
#include "llvm/Transforms/Jeandle/CHADevirtualization.h"
#include "llvm/Transforms/Jeandle/CharacterIntrinsicSpecialization.h"
#include "llvm/Transforms/Jeandle/CheckOptimization.h"
#include "llvm/Transforms/Jeandle/CheckReadiness.h"
#include "llvm/Transforms/Jeandle/CopySignStoreLowering.h"
#include "llvm/Transforms/Jeandle/CopySpecialization.h"
#include "llvm/Transforms/Jeandle/ExpandNarrowOopCast.h"
#include "llvm/Transforms/Jeandle/InsertGCBarriers.h"
#include "llvm/Transforms/Jeandle/JavaOpLengthFolding.h"
#include "llvm/Transforms/Jeandle/JavaOperationDeletion.h"
#include "llvm/Transforms/Jeandle/JavaOperationLower.h"
#include "llvm/Transforms/Jeandle/JeandleInliner.h"
#include "llvm/Transforms/Jeandle/JeandleNarrowOopMarker.h"
#include "llvm/Transforms/Jeandle/JeandleTransformUtils.h"
#include "llvm/Transforms/Jeandle/LibmIdentityFolding.h"
#include "llvm/Transforms/Jeandle/LoopCheckAnchors.h"
#include "llvm/Transforms/Jeandle/LowerAtomicOops.h"
#include "llvm/Transforms/Jeandle/NumericIntrinsicFolding.h"
#include "llvm/Transforms/Jeandle/OopComparisons.h"
#include "llvm/Transforms/Jeandle/PartialEscapeIterative.h"
#include "llvm/Transforms/Jeandle/PartialEscapeTransform.h"
#include "llvm/Transforms/Jeandle/PrePEAAllocationUnrollHints.h"
#include "llvm/Transforms/Jeandle/ProfileDevirtualization.h"
#include "llvm/Transforms/Jeandle/RecoverTypeInfo.h"
#include "llvm/Transforms/Jeandle/RepeatedConstantFolding.h"
#include "llvm/Transforms/Jeandle/SafepointBudgetStripMining.h"
#include "llvm/Transforms/Jeandle/SafepointPollElimination.h"
#include "llvm/Transforms/Jeandle/SafepointStripMining.h"
#include "llvm/Transforms/Jeandle/SafepointUtils.h"
#include "llvm/Transforms/Jeandle/StringIntrinsicSpecialization.h"
#include "llvm/Transforms/Jeandle/TLSPointerRewrite.h"
#include "llvm/Transforms/Jeandle/TypeCheckElimination.h"
#include "llvm/Transforms/Scalar/ADCE.h"
#include "llvm/Transforms/Scalar/CorrelatedValuePropagation.h"
#include "llvm/Transforms/Scalar/EarlyCSE.h"
#include "llvm/Transforms/Scalar/GVN.h"
#include "llvm/Transforms/Scalar/IndVarSimplify.h"
#include "llvm/Transforms/Scalar/InstSimplifyPass.h"
#include "llvm/Transforms/Scalar/LICM.h"
#include "llvm/Transforms/Scalar/LoopDeletion.h"
#include "llvm/Transforms/Scalar/LoopPassManager.h"
#include "llvm/Transforms/Scalar/LoopRotation.h"
#include "llvm/Transforms/Scalar/LoopUnrollPass.h"
#include "llvm/Transforms/Scalar/RewriteStatepointsForGC.h"
#include "llvm/Transforms/Scalar/SimpleLoopUnswitch.h"
#include "llvm/Transforms/Scalar/SimplifyCFG.h"
#include "llvm/Transforms/Utils/BreakCriticalEdges.h"
#include "llvm/Transforms/Utils/LCSSA.h"
#include "llvm/Transforms/Utils/LoopSimplify.h"

namespace llvm::jeandle {

namespace {

// Inlining policy for Java method compilation.
enum class InlinePolicy { Off, Default, AccessorsOnly };

} // namespace

// The JDK derives this from the Inline/InlineAccessors VM flags. Stub
// compilation never inlines regardless of this setting.
static cl::opt<InlinePolicy> JeandleInlinePolicy(
    "jeandle-inline", cl::init(InlinePolicy::Default), cl::Hidden,
    cl::desc("Inlining policy for Jeandle Java method compilation."),
    cl::values(clEnumValN(InlinePolicy::Default, "default", "Inline normally"),
               clEnumValN(InlinePolicy::AccessorsOnly, "accessors-only",
                          "Inline accessor methods only"),
               clEnumValN(InlinePolicy::Off, "off", "Disable inlining")));

Pipeline::Pipeline(OptimizationLevel Level, LLVMContext &Ctx, TargetMachine *TM,
                   PipelineMode Mode)
    : SI(Ctx, /*DebugLogging=*/false) {
  SI.registerCallbacks(PIC, &MAM);

  PipelineTuningOptions Tuning;
  // HotSpot installs one function per object and handles its code cache layout.
  Tuning.CallGraphProfile = false;
  Tuning.SLPVectorization =
      Level.getSpeedupLevel() > 1 && Level != OptimizationLevel::Oz;
  PassBuilder PB(TM, Tuning, std::nullopt, &PIC);

  // Register all the basic analyses with the managers.
  PB.registerModuleAnalyses(MAM);
  PB.registerCGSCCAnalyses(CGAM);
  // Extend AA only for production Jeandle compilation. The generic LLVM
  // default pipeline retains its existing analyses.
  FAM.registerPass([&] {
    AAManager AA = PB.buildDefaultAAPipeline();
    AA.registerFunctionAnalysis<JeandleRuntimeMemoryAA>();
    return AA;
  });
  PB.registerFunctionAnalyses(FAM);
  PB.registerLoopAnalyses(LAM);
  PB.crossRegisterProxies(LAM, FAM, CGAM, MAM);

  PM = buildJeandlePipeline(PB, Level, Mode, &Diagnostic);
}

// TODO: The pass selection/ordering is not optimal. We need to improve it.

// Prepare strip-mining candidates by exposing array-length exits and scalar
// comparisons, then hoisting guaranteed invariant header work before rotation
// applies its duplication budget. The second, speculative LICM cleans up the
// rotated loop. FunctionToLoopPassAdaptor establishes LoopSimplify and LCSSA
// form before running the loop pipeline.
static void addPreparationForStripMining(ModulePassManager &PM) {
  PM.addPass(createModuleToFunctionPassAdaptor(EarlyCSEPass()));
  PM.addPass(createModuleToFunctionPassAdaptor(InstCombinePass()));
  PM.addPass(createModuleToFunctionPassAdaptor(SimplifyCFGPass()));
  LoopPassManager LPM;
  LICMOptions PreRotateLICMOptions;
  PreRotateLICMOptions.AllowSpeculation = false;
  LPM.addPass(LICMPass(PreRotateLICMOptions));
  LPM.addPass(LoopRotatePass(true, false));
  LPM.addPass(LICMPass(LICMOptions()));
  // IndVarSimplify canonicalizes the IV and strengthens SCEV no-wrap flags (via
  // SimplifyIndVar's getStrengthenedNoWrapFlagsFromBinOp), so the strip-mining
  // no-wrap proofs can rely on SCEV flags instead of hand-derived bounds.
  LPM.addPass(IndVarSimplifyPass(/*WidenIndVars=*/false));
  PM.addPass(createModuleToFunctionPassAdaptor(
      createFunctionToLoopPassAdaptor(std::move(LPM), true)));
}

// Inclusive loop versioning clones runtime-risk inclusive loops behind a
// no-wrap guard. Strip mining then relocates each candidate's backedge poll
// to an outer backedge.
static void addStripMiningPasses(ModulePassManager &PM,
                                 bool DeferEmptyLoopDeletion) {
  if (isInclusiveLoopVersioningEnabled())
    PM.addPass(createModuleToFunctionPassAdaptor(
        SafepointStripMining(SafepointStripMiningMode::InclusiveLoopVersioning,
                             DeferEmptyLoopDeletion)));
  PM.addPass(createModuleToFunctionPassAdaptor(SafepointStripMining(
      SafepointStripMiningMode::StripMining, DeferEmptyLoopDeletion)));
  PM.addPass(createModuleToFunctionPassAdaptor(
      SafepointBudgetStripMining(DeferEmptyLoopDeletion)));
  PM.addPass(createModuleToFunctionPassAdaptor(SafepointPollElimination(
      SafepointPollEliminationMode::AfterStripMining, DeferEmptyLoopDeletion)));
}

namespace {
// LLVM module passes cannot return an Error. Keep the two fallible boundaries
// with their continuations so both hosts stop before GC rewriting on failure.
class CheckedOopPipeline : public PassInfoMixin<CheckedOopPipeline> {
  ModulePassManager BeforeStatepoints;
  ModulePassManager StatepointsAndLowering;
  std::string *Diagnostic;

public:
  CheckedOopPipeline(ModulePassManager Before, ModulePassManager After,
                     std::string *Diagnostic)
      : BeforeStatepoints(std::move(Before)),
        StatepointsAndLowering(std::move(After)), Diagnostic(Diagnostic) {}

  PreservedAnalyses run(Module &M, ModuleAnalysisManager &AM) {
    for (bool VerifyOnly : {false, true}) {
      std::string Message;
      ModulePassManager Boundary;
      if (VerifyOnly)
        Boundary.addPass(VerifyJeandleOopCasts(&Message));
      else
        Boundary.addPass(ExpandNarrowOopCast(&Message));
      Boundary.run(M, AM);
      if (!Message.empty()) {
        if (Diagnostic)
          *Diagnostic = std::move(Message);
        else
          M.getContext().emitError(Message);
        return PreservedAnalyses::none();
      }
      (VerifyOnly ? StatepointsAndLowering : BeforeStatepoints).run(M, AM);
    }
    restrictImplicitNullChecks(M);
    return PreservedAnalyses::none();
  }

  void printPipeline(raw_ostream &OS, function_ref<StringRef(StringRef)> Map) {
    OS << "expand-narrow-oop-cast,";
    BeforeStatepoints.printPipeline(OS, Map);
    OS << ",verify-jeandle-oop-casts,";
    StatepointsAndLowering.printPipeline(OS, Map);
  }
  static bool isRequired() { return true; }
};
} // namespace

ModulePassManager Pipeline::buildJeandlePipeline(PassBuilder &PB,
                                                 OptimizationLevel Level,
                                                 PipelineMode Mode,
                                                 std::string *Diagnostic) {
  ModulePassManager PM;
  const bool CanInline = Mode == PipelineMode::MethodCompilation &&
                         JeandleInlinePolicy != InlinePolicy::Off;
  PM.addPass(JavaOperationLower(0));
  PM.addPass(JavaOperationDeletion(CanInline
                                       ? JavaOperationDeletion::BeforeInline
                                       : JavaOperationDeletion::AfterInline));
  FunctionPassManager PreCHACleanup;
  // RecoverTypeInfo runs first so that oop loads (including array element
  // loads, which the frontend deliberately leaves untyped) carry !java-klass
  // metadata before any consumer or metadata-stripping pass. It must run
  // after JavaOperationLower(0): only then do the inlined instanceof/checkcast
  // bodies expose the jeandle.check_instanceof calls that its context-sensitive
  // type queries rely on.
  PreCHACleanup.addPass(RecoverTypeInfo());
  PreCHACleanup.addPass(InstSimplifyPass());
  PreCHACleanup.addPass(TypeCheckElimination());
  PreCHACleanup.addPass(RepeatedConstantFolding());
  PreCHACleanup.addPass(EarlyCSEPass());
  PreCHACleanup.addPass(InstCombinePass());
  PreCHACleanup.addPass(SimplifyCFGPass());
  PreCHACleanup.addPass(ADCEPass());
  PM.addPass(createModuleToFunctionPassAdaptor(std::move(PreCHACleanup)));
  PM.addPass(createModuleToFunctionPassAdaptor(RecoverTypeInfo()));
  PM.addPass(createModuleToFunctionPassAdaptor(CHADevirtualization()));
  PM.addPass(createModuleToFunctionPassAdaptor(ProfileDevirtualization()));
  // JeandleInlineDriver owns the inline fixpoint: inline rounds alternate
  // with devirtualization, and whenever both are idle the driver runs a
  // single-round light PEA refinement of the root so an exact receiver type
  // exposed by a folded field load can devirtualize another call site. The
  // loop, its devirtualization steps and the refinement step live inside the
  // driver so inline-scope state is preserved across IR rewrites. Stub
  // compilation never inlines.
  if (Mode == PipelineMode::MethodCompilation) {
    switch (JeandleInlinePolicy) {
    case InlinePolicy::Off:
      break;
    case InlinePolicy::Default:
      PM.addPass(JeandleInlineDriver());
      break;
    case InlinePolicy::AccessorsOnly:
      PM.addPass(JeandleInlineDriver(/*InlineAccessorsOnly=*/true));
      break;
    }
  }
  if (CanInline)
    PM.addPass(JavaOperationDeletion(JavaOperationDeletion::AfterInline));
  FunctionPassManager PostInlineCleanup;
  // Release dead check frame states before length folding decides whether
  // newly inlined nonnull allocations have any remaining object uses.
  PostInlineCleanup.addPass(InstCombinePass());
  PostInlineCleanup.addPass(CheckPreparation());
  PostInlineCleanup.addPass(SimplifyCFGPass());
  PM.addPass(createModuleToFunctionPassAdaptor(std::move(PostInlineCleanup)));
  // Specialize constant-exponent runtime dpow calls here and again after O3.
  // Exact identities and guarded fast paths for one/half feed the high-tier
  // pipeline: literal exponents and exponents revealed by the inline driver
  // are visible at this point, so the specialized values feed the
  // high-tier loop cluster and everything below; the second run catches
  // exponents the O3 SCCP/instcombine rounds reveal. The pass itself does
  // not look through selects/PHIs -- that division of labor is what keeps
  // the frontend free of constant-exponent checks. See LibmIdentityFolding.h.
  PM.addPass(createModuleToFunctionPassAdaptor(NumericIntrinsicFoldingPass()));
  PM.addPass(createModuleToFunctionPassAdaptor(LibmIdentityFolding()));
  // Inline exposes bitshuffle compositions before loop optimization. Revisit
  // after O3 for masks and compositions revealed by scalar simplification.
  PM.addPass(createModuleToFunctionPassAdaptor(BitShuffleFoldingPass()));
  // Primitive stores are already native here. Lower before loop transforms
  // insert LCSSA PHIs between copySign results and their deopt-state uses.
  PM.addPass(createModuleToFunctionPassAdaptor(CopySignStoreLoweringPass()));
  PM.addPass(
      createModuleToFunctionPassAdaptor(StringIntrinsicSpecialization()));
  PM.addPass(createModuleToFunctionPassAdaptor(
      CharacterIntrinsicSpecialization(/*ExpandLargeArrays=*/false)));
  PM.addPass(createModuleToFunctionPassAdaptor(RepeatedConstantFolding()));
  // ==== PEA segment ====
  PM.addPass(createModuleToFunctionPassAdaptor(JavaOpLengthFolding()));
  PM.addPass(createModuleToFunctionPassAdaptor(LoopCheckAnchorMaintenance()));
  PM.addPass(createModuleToFunctionPassAdaptor(ArrayLengthOptimization()));
  // Record full coverage before rotation and peeling split a fill into
  // several loops and straight-line stores.
  PM.addPass(createModuleToFunctionPassAdaptor(InitializedArrayLoads()));
  // Everything below up to InsertGCBarriers exists to serve PEA: the
  // high-tier loop-optimization cluster that exposes virtualization
  // opportunities, the pre-PEA cleanup that PEA's correctness depends on,
  // PEA itself, and the post-PEA cleanup. The whole segment is gated on
  // -jeandle-pea and the configured rounds (-jeandle-pea-iterations).
  if (jeandle::isPEAEnabled()) {
    // ---- Pre-PEA high-tier cluster ----
    // Fold jeandle.arraylength(new_array(...)) to the new_array length
    // argument first: the frontend emits jeandle.arraylength both for the
    // arraylength bytecode and for every bounds check, and it is the only
    // pre-lowering reader of the array length field. The folded (possibly
    // constant) length feeds the loop transforms below. Then canonicalize
    // and fully unroll short constant-trip-count loops so PEA sees
    // straight-line, constant-offset array element accesses (Graal runs
    // LoopFullUnroll/LoopPeel/LoopUnswitch before PEA for the same reason;
    // partial/runtime unrolling deliberately stays in the O3 pipeline
    // after PEA — it bloats the analysed loop body without giving PEA any
    // new precision).
    FunctionPassManager PrePEAHighTier;
    PrePEAHighTier.addPass(JavaOpLengthFolding());
    // Newly folded array lengths expose bounded String operations involving
    // a local array and a material operand. Expand them before PEA decides
    // whether the local array escapes.
    PrePEAHighTier.addPass(StringIntrinsicSpecialization());
    PrePEAHighTier.addPass(
        CharacterIntrinsicSpecialization(/*ExpandLargeArrays=*/false));
    // Fold the comparisons exposed by known lengths before the unroller
    // estimates body cost; dead bounds-check blocks can otherwise hide a
    // profitable full unroll from the high-tier cluster.
    PrePEAHighTier.addPass(InstCombinePass());
    PrePEAHighTier.addPass(LoopCheckAnchorMaintenance());
    PrePEAHighTier.addPass(CheckPreparation());
    PrePEAHighTier.addPass(SimplifyCFGPass());
    // Re-establish the canonical loop form; the inline driver may have
    // introduced loops that are not in simplified form.
    PrePEAHighTier.addPass(LoopSimplifyPass());
    // Separate invoke backedges from multi-predecessor headers so rotation
    // exposes ordinary branch latches to the full unroller.
    PrePEAHighTier.addPass(BreakCriticalEdgesPass());
    {
      // Loop-canonicalization pipeline: rotation makes loops do-while
      // shaped, indvars rewrites induction variables into a form SCEV can
      // compute trip counts for, deletion removes side-effect-free loops.
      LoopPassManager CanonicalizeLPM;
      CanonicalizeLPM.addPass(LoopRotatePass());
      // Keep modular index math narrow until the general O3 pipeline.
      // Early widening can hide the outer SSA values used by versioning.
      CanonicalizeLPM.addPass(IndVarSimplifyPass(/*WidenIndVars=*/false));

      PrePEAHighTier.addPass(
          createFunctionToLoopPassAdaptor(std::move(CanonicalizeLPM)));
    }
    PrePEAHighTier.addPass(LoopCheckAnchorMaintenance());
    PrePEAHighTier.addPass(SimplifyCFGPass());
    PrePEAHighTier.addPass(LoopSimplifyPass());
    PrePEAHighTier.addPass(LCSSAPass());
    PrePEAHighTier.addPass(ArrayLengthOptimization());
    PrePEAHighTier.addPass(createFunctionToLoopPassAdaptor(LoopDeletionPass()));
    // Aggressive full-unroll-only: OptLevel=3 raises the cost threshold to
    // unroll-threshold-aggressive (300, boostable to 400%). Partial,
    // runtime, and upper-bound unrolling are disabled; peeling stays at the
    // default policy (it peels a few iterations off loops that resist full
    // unrolling, exposing straight-line allocations to PEA).
    PrePEAHighTier.addPass(PrePEAFullUnroll());
    PrePEAHighTier.addPass(createFunctionToLoopPassAdaptor(
        SimpleLoopUnswitchPass(/*NonTrivial=*/true)));
    PrePEAHighTier.addPass(InstCombinePass());
    PrePEAHighTier.addPass(GVNPass());
    PrePEAHighTier.addPass(LoopCheckAnchorMaintenance());
    PrePEAHighTier.addPass(CheckPreparation());
    PrePEAHighTier.addPass(SimplifyCFGPass());
    // Decide long character expansion after full unrolling exposes constant
    // element accesses. A surviving symbolic access requires materialization
    // and cannot justify replacing the vector operation with scalar accesses.
    PrePEAHighTier.addPass(CharacterIntrinsicSpecialization());
    PM.addPass(createModuleToFunctionPassAdaptor(std::move(PrePEAHighTier)));
    // Pre-PEA cleanup. PEA's correctness depends on the CFG containing no
    // statically-unreachable edges: a constant-condition branch's dead arm
    // would otherwise feed merges and PHIs with no-op contributions and (for
    // edges into blocks with side-effecting calls) cause spurious
    // materialisations of virtuals on paths that never execute. We delegate
    // this to upstream LLVM: SimplifyCFG folds constant-cond branches and
    // deletes blocks unreachable from entry (via removeUnreachableBlocks);
    // ADCE drops the now-dead instructions that fed the folded conditions;
    // InstCombine exposes any further foldable conditions for the next
    // iteration. LoopSimplify runs after SimplifyCFG so it restores the
    // unique-preheader / single-backedge canonical form that SimplifyCFG
    // may have dismantled — processLoop relies on it for every natural
    // loop, and falls back gracefully for irreducible or indirectbr-entered
    // loops that LoopSimplify cannot recover. This mirrors the
    // inter-iteration canonicalisation that PartialEscapeIterative runs
    // between rounds.
    PM.addPass(createModuleToFunctionPassAdaptor(ADCEPass()));
    PM.addPass(createModuleToFunctionPassAdaptor(SimplifyCFGPass()));
    PM.addPass(createModuleToFunctionPassAdaptor(LoopSimplifyPass()));
    // Propagate branch facts into nullable selects and their deopt uses before
    // PEA treats the conditional virtual identity as an observation.
    PM.addPass(
        createModuleToFunctionPassAdaptor(CorrelatedValuePropagationPass()));
    PM.addPass(createModuleToFunctionPassAdaptor(InstCombinePass()));
    // Outer fixpoint. PartialEscapeIterative wraps the
    // analyze+transform pair in a bounded loop with InstCombine/SimplifyCFG/
    // ADCE between rounds. The iteration cap is controlled by
    // `-jeandle-pea-iterations=N` (default 2).
    //
    // Pipeline position decision.
    //   Jeandle runs PEA at TWO positions. JavaOperationLower(0) is hoisted
    //   above the inline driver (so phase-0 helpers like instanceof/idiv are
    //   inlined before inlining runs).
    //     1. Inside the inline driver (JeandleInlineDriver): a single-round
    //        light refinement of the root at every idle point of the
    //        inline/devirtualization loop, after a light cleanup (ADCE,
    //        SimplifyCFG, LoopSimplify, CorrelatedValuePropagation,
    //        InstCombine). Its purpose is devirtualization and inlining
    //        feedback: a folded field load exposes the exact type of a
    //        receiver, which lets CHA tag a call site that the next inline
    //        round inlines. It is budgeted by `-jeandle-inline-pea-rounds=N`
    //        (default 2 productive rounds, 0 disables it) and runs without
    //        the loop transforms below, so nested merges that need a second
    //        round are left to the full PEA.
    //     2. After the driver and the pre-PEA cleanup above, before
    //        InstSimplify, TypeCheckElimination, and the standard O2
    //        pipeline: the full PartialEscapeIterative, preceded by the loop
    //        transforms (full unroll, unswitch, GVN) that expose
    //        straight-line allocations to it.
    //   Ops that PEA can fold — allocations, monitors, and helpers whose
    //   expanded body would expose a raw header/klass load that kills
    //   virtualization (load_klass / arraylength / array_store_check /
    //   check_if_value_based) — carry `"lower-phase"="1"` and are left
    //   untouched by JavaOperationLower(0) (phase-0 only) and by every pass
    //   downstream of PEA, surviving until JavaOperationLower(1) below.
    //   addrspace(1) survives until RewriteStatepointsForGC rewrites it to
    //   gc-managed pointers.
    //
    //   Considered and rejected: a third `PartialEscapeIterative` after the
    //   O2 pipeline. The named intrinsics and addrspace(1) survive through
    //   O2 + GC barriers, so it would be technically feasible. However:
    //     - O2's stock passes create no allocations, so every allocation
    //       visible after O2 was already visible to the post-driver PEA. The
    //       driver's refinement step runs before the post-driver PEA and
    //       feeds it, so nothing the inline rounds expose is left for a
    //       third pass to pick up.
    //     - O2's stock passes (InstCombine, SimplifyCFG, GVN, SROA, LICM,
    //       loop unroll) cannot SROA or fold addrspace(1) loads — they have
    //       no Java semantic model for the heap — so they neither destroy
    //       PEA invariants nor expose meaningful new escape decisions.
    //     - Intra-PEA fixpoint already iterates through any re-foldable
    //       materializations exposed by InstCombine+SimplifyCFG+ADCE between
    //       rounds.
    PM.addPass(createModuleToFunctionPassAdaptor(PartialEscapeIterative()));
  }
  // Post-inline type recovery + TCE — unconditional. Runs for both PEA-on
  // (cleans up PEA's materializations) and PEA-off configurations so
  // RecoverTypeInfo re-attaches !java-klass metadata stripped by the inline
  // driver's load CSE (EarlyCSE/InstCombine) before each TypeCheckElimination
  // round and TCE sees the recovered declared field types.
  PM.addPass(createModuleToFunctionPassAdaptor(InstSimplifyPass()));
  PM.addPass(createModuleToFunctionPassAdaptor(RecoverTypeInfo()));
  PM.addPass(createModuleToFunctionPassAdaptor(TypeCheckElimination()));
  PM.addPass(createModuleToFunctionPassAdaptor(RepeatedConstantFolding()));
  // PEA can expose stable array references whose lengths become constant only
  // in the cleanup above. Specialize their String operations before lowering,
  // then let the VM-authorized folder consume any newly exposed cells.
  PM.addPass(
      createModuleToFunctionPassAdaptor(StringIntrinsicSpecialization()));
  PM.addPass(createModuleToFunctionPassAdaptor(
      CharacterIntrinsicSpecialization(/*ExpandLargeArrays=*/false)));
  PM.addPass(createModuleToFunctionPassAdaptor(RepeatedConstantFolding()));
  PM.addPass(createModuleToFunctionPassAdaptor(CopySpecialization()));
  PM.addPass(createModuleToFunctionPassAdaptor(TypeCheckElimination()));

  const bool StripMiningEnabled = isStripMiningEnabled();
  PM.addPass(createModuleToFunctionPassAdaptor(JavaOpLengthFolding()));
  PM.addPass(createModuleToFunctionPassAdaptor(ArrayLengthOptimization()));
  PM.addPass(createModuleToFunctionPassAdaptor(CheckOptimization()));
  const bool DeferEmptyLoopDeletion = (Level == OptimizationLevel::O3);

  // Canonical latch tests expose the counter, limit and update for both
  // counted-loop elimination and strip mining.
  addPreparationForStripMining(PM);
  if (!StripMiningEnabled) {
    PM.addPass(
        createModuleToFunctionPassAdaptor(SafepointLoopLimitVersioning()));
    PM.addPass(createModuleToFunctionPassAdaptor(LongCountedLoop()));
  }

  // With strip mining enabled, Early handles only non-loop blocks. Loop polls
  // remain available to strip mining, then AfterStripMining performs the full
  // loop-tree deletion. Without strip mining, Early also performs that loop
  // deletion directly.
  PM.addPass(createModuleToFunctionPassAdaptor(SafepointPollElimination(
      SafepointPollEliminationMode::Early, DeferEmptyLoopDeletion)));

  if (StripMiningEnabled)
    addStripMiningPasses(PM, DeferEmptyLoopDeletion);

  // TODO: InsertGCBarriers currently inserts high-level barrier calls before
  // O3 because it cannot handle O3 generated memory intrinsics and vector
  // instructions. But the uninlined barrier calls can still block useful
  // optimizations.
  PM.addPass(createModuleToFunctionPassAdaptor(InsertGCBarriers()));

  if (DeferEmptyLoopDeletion) {
    // Re-form LCSSA independently of strip mining, then atomically delete
    // finite empty loops and the polls that prevent their deletion.
    PM.addPass(createModuleToFunctionPassAdaptor(LCSSAPass()));
    PM.addPass(createModuleToFunctionPassAdaptor(SafepointPollElimination(
        SafepointPollEliminationMode::LoopDeletionPrep)));
  }

  // Poll removal can make a reloaded array receiver invariant. Revisit its
  // length after the final poll transformation, before rotating the loops.
  PM.addPass(createModuleToFunctionPassAdaptor(CheckOptimization(true)));

  // High-tier passes resolve runtime declarations and layout constants by
  // name. Once those passes finish, prune unused private kernels before
  // expanding their bodies; late GC operations remain rooted by llvm.used.
  PM.addPass(GlobalDCEPass());
  // Keep round semantic until inlining and high-tier propagation have exposed
  // exact integer inputs; unfold the remaining calls before general O3.
  PM.addPass(createModuleToFunctionPassAdaptor(NumericIntrinsicFoldingPass()));
  PM.addPass(createModuleToFunctionPassAdaptor(CheckLoopUnrollPolicy()));
  // Keep short runtime loops out of PEA and the high-tier fixpoint. Their
  // unsigned length guard bounds execution to at most seven iterations.
  PM.addPass(createModuleToFunctionPassAdaptor(CharacterIntrinsicSpecialization(
      /*ExpandLargeArrays=*/false, /*ExpandDynamic=*/true)));
  PM.addPass(JavaOperationLower(1));
  PM.addPass(JavaOperationDeletion(JavaOperationDeletion::BeforeO3));
  // TODO: Investigate aliasing, barrier memory effects and unroll costs that
  // inhibit field-load hoisting and profitable unrolling in cache setter loops.
  // Preserve safepoint coverage and lower raw oop-derived barrier addresses
  // only after O3/RS4GC.
  // Keep the extension local when opt builds multiple pipelines with one PB.
  PassBuilder JavaPB = PB;
  JavaPB.registerLateLoopOptimizationsEPCallback(
      [](LoopPassManager &LPM, OptimizationLevel) {
        LPM.addPass(UnswitchDeoptExit());
      });
  PM.addPass(JavaPB.buildPerModuleDefaultPipeline(Level));
  // Second LibmIdentityFolding run: catch dpow exponents the O3 pipeline
  // revealed as constants (see the first run above).
  PM.addPass(createModuleToFunctionPassAdaptor(NumericIntrinsicFoldingPass()));
  PM.addPass(createModuleToFunctionPassAdaptor(LibmIdentityFolding()));
  PM.addPass(createModuleToFunctionPassAdaptor(BitShuffleFoldingPass()));
  // Second CopySignStoreLowering run: O3 can expose store-fed copySign
  // results that were hidden behind selects or merges at the first run. The
  // GPR-resident gate keeps this from fighting the O3 canonicalization of
  // FP-computed operands back to llvm.copysign (see CopySignStoreLowering).
  PM.addPass(createModuleToFunctionPassAdaptor(CopySignStoreLoweringPass()));
  PM.addPass(OopComparisons());
  ModulePassManager BeforeStatepoints;
  // GVN PRE can split identical IV truncations between a poll's slow path
  // and its bypass edge. Hoist them before statepoint rewriting makes the
  // deopt uses opaque, then fold the resulting single-value PHIs below.
  BeforeStatepoints.addPass(createModuleToFunctionPassAdaptor(GVNHoistPass()));
  BeforeStatepoints.addPass(
      createModuleToFunctionPassAdaptor(NullCheckElimination()));
  BeforeStatepoints.addPass(
      createModuleToFunctionPassAdaptor(InstSimplifyPass()));
  BeforeStatepoints.addPass(
      createModuleToFunctionPassAdaptor(SimplifyCFGPass()));
  BeforeStatepoints.addPass(
      createModuleToFunctionPassAdaptor(CheckReadiness()));
  BeforeStatepoints.addPass(
      createModuleToFunctionPassAdaptor(LowerAtomicOops()));
  ModulePassManager StatepointsAndLowering;
  StatepointsAndLowering.addPass(RewriteStatepointsForGC());
  StatepointsAndLowering.addPass(
      createModuleToFunctionPassAdaptor(JeandleNarrowOopMarker()));
  // Phase 9 is reserved for JavaOps that must be lowered after O3/RS4GC.
  //
  // JavaOperationLower(9) lowers GC barriers only after O3/RS4GC. Lowered G1
  // barriers may compute raw addresses derived from oops, such as card-table
  // addresses. Those raw derived addresses are not oops, are not tracked by
  // RS4GC, and the JVM has no mechanism to update them if a safepoint moves
  // the source oop.
  //
  // The required invariant is that the def-use range of each such raw derived
  // address must not contain a safepoint. Lowering barriers too early exposes
  // the raw address computations to O3, which may extend or reuse them across
  // safepoints and break that invariant. Delaying only the lowering preserves
  // optimization opportunities while keeping raw derived addresses local to the
  // final barrier code.
  StatepointsAndLowering.addPass(JavaOperationLower(9, Diagnostic));
  StatepointsAndLowering.addPass(JavaOperationDeletion());
  StatepointsAndLowering.addPass(
      createModuleToFunctionPassAdaptor(TLSPointerRewrite()));
  StatepointsAndLowering.addPass(
      createModuleToFunctionPassAdaptor(InstSimplifyPass()));
  StatepointsAndLowering.addPass(DropLoweredRangeAssumes());
  PM.addPass(CheckedOopPipeline(std::move(BeforeStatepoints),
                                std::move(StatepointsAndLowering), Diagnostic));
  return PM;
}

std::string Pipeline::run(Module &M) {
  Diagnostic.clear();
  PM.run(M, MAM);
  return std::move(Diagnostic);
}

} // end namespace llvm::jeandle
