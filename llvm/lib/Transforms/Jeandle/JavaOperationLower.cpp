//===- JavaOperationLower.cpp - Lower Java Operations ---------------------===//
//
// Copyright (c) 2025, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "llvm/Transforms/Jeandle/JavaOperationLower.h"
#include "llvm/ADT/SetVector.h"
#include "llvm/Analysis/AliasAnalysis.h"
#include "llvm/Analysis/InlineAdvisor.h"
#include "llvm/Analysis/LoopInfo.h"
#include "llvm/Analysis/ProfileSummaryInfo.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/Jeandle/Attributes.h"
#include "llvm/IR/Jeandle/MemoryBarrier.h"
#include "llvm/IR/Jeandle/Metadata.h"
#include "llvm/IR/Module.h"
#include "llvm/Transforms/Jeandle/JeandleTransformUtils.h"
#include "llvm/Transforms/Jeandle/SafepointCoverageVerifier.h"
#include "llvm/Transforms/Jeandle/SafepointUtils.h"
#include "llvm/Transforms/Utils/Cloning.h"
#include "llvm/Transforms/Utils/LoopUtils.h"
#include "llvm/Transforms/Utils/ModuleUtils.h"

using namespace llvm;

#define DEBUG_TYPE "java-operation-lower"

namespace {

static bool
runImpl(Module &M, int Phase, FunctionAnalysisManager *FAM,
        function_ref<AAResults &(Function &)> GetAAR, ProfileSummaryInfo &PSI,
        function_ref<AssumptionCache &(Function &)> GetAssumptionCache) {
  bool Changed = false;
  SmallSetVector<CallBase *, 16> Calls;

  // Lower semantic ordering in every body, including JavaOps that are inlined
  // later. Collect first: target emission may add intrinsic declarations.
  if (Phase == 1) {
    for (Function &F : M)
      for (Instruction &I : instructions(F))
        if (auto *CB = dyn_cast<CallBase>(&I))
          if (Function *Callee = CB->getCalledFunction())
            if (jeandle::getMemoryBarrierKind(Callee->getName()) ||
                Callee->getName() == jeandle::ReplayPublicationBarrierName)
              Calls.insert(CB);
    for (CallBase *CB : Calls) {
      if (!jeandle::isMemoryBarrierCall(CB) &&
          !jeandle::isReplayPublicationBarrier(CB))
        report_fatal_error("invalid Jeandle memory barrier call");
      Function *Caller = CB->getCaller();
      IRBuilder<> B(CB);
      // Init and freeze currently share target strength. Keep every owner in
      // the semantic node; discharge their ordering once only at this phase.
      auto Kind =
          jeandle::getMemoryBarrierKind(CB->getCalledFunction()->getName());
      jeandle::emitMemoryBarrier(
          B, Kind.value_or(jeandle::MemoryBarrierKind::AllocationInit));
      CB->eraseFromParent();
      if (FAM)
        FAM->invalidate(*Caller, PreservedAnalyses::none());
      Changed = true;
    }
    Calls.clear();
  }

  auto shouldInline = [Phase](const Function &F) -> bool {
    if (jeandle::getMemoryBarrierKind(F.getName()) ||
        F.getName() == jeandle::ReplayPublicationBarrierName ||
        !F.hasFnAttribute(jeandle::Attribute::LowerPhase))
      return false;
    int V = 0;
    bool Failed = F.getFnAttribute(jeandle::Attribute::LowerPhase)
                      .getValueAsString()
                      .getAsInteger(10, V);
    assert(!Failed && "wrong value of LowerPhase attribute");
    return V == Phase;
  };

  for (Function &F : make_early_inc_range(M)) {
    if (!shouldInline(F))
      continue;

    // Already lowered by a prior JavaOperationLower run: it has no remaining
    // call sites to inline. Skip it so repeated in-driver invocations do not
    // re-iterate already-lowered JavaOps. The JavaOp definition itself is left
    // in the module for a later JavaOperationDeletion pass to erase.
    if (F.user_empty())
      continue;

    assert(!F.isPresplitCoroutine() &&
           "A presplit coroutine function should not be a JavaOp");
    assert(!F.isDeclaration() &&
           "A function declaration should not be a JavaOp");
    assert(isInlineViable(F).isSuccess() &&
           "Function should be viable for inlining");

    Calls.clear();
    for (User *U : F.users())
      if (auto *CB = dyn_cast<CallBase>(U)) {
        if (CB->getCalledFunction() == &F)
          Calls.insert(CB);
      }

    // Leaf JavaOps can introduce native loops after Java backedge polls have
    // been processed. The verifier proves their trip bounds after inlining,
    // where the maximum intrinsic input length is visible.
    if (Phase == 1 && FAM && !Calls.empty() &&
        jeandle::shouldVerifyLoweredSafepoints() &&
        !jeandle::isStripMiningEnabled() &&
        F.hasFnAttribute("gc-leaf-function")) {
      for (Loop *L : FAM->getResult<LoopAnalysis>(F).getLoopsInPreorder()) {
        if (L->isInnermost() &&
            !getIntLoopAttribute(L, jeandle::Metadata::LeafIntrinsicLoop)) {
          addStringMetadataToLoop(L, jeandle::Metadata::LeafIntrinsicLoop, 1);
          Changed = true;
        }
      }
    }

    for (CallBase *CB : Calls) {
      Function *Caller = CB->getCaller();
      InlineFunctionInfo IFI(GetAssumptionCache, &PSI, nullptr, nullptr);
      InlineResult Res = InlineFunction(*CB, IFI, /*MergeAttributes=*/true,
                                        &GetAAR(F), /*InsertLifetime=*/true);
      if (!Res.isSuccess()) {
        LLVM_DEBUG(dbgs() << "failed to inline: " << Caller->getName()
                          << " in lower phase: " << Phase << "\n");
        continue;
      }

      Changed = true;

      if (FAM)
        FAM->invalidate(*Caller, PreservedAnalyses::none());
    }
  }
  return Changed;
}

} // end anonymous namespace

namespace llvm {

PreservedAnalyses JavaOperationLower::run(Module &M,
                                          ModuleAnalysisManager &MAM) {
  FunctionAnalysisManager &FAM =
      MAM.getResult<FunctionAnalysisManagerModuleProxy>(M).getManager();
  auto GetAAR = [&](Function &F) -> AAResults & {
    return FAM.getResult<AAManager>(F);
  };
  auto GetAssumptionCache = [&](Function &F) -> AssumptionCache & {
    return FAM.getResult<AssumptionAnalysis>(F);
  };
  auto &PSI = MAM.getResult<ProfileSummaryAnalysis>(M);

  if (!runImpl(M, Phase, &FAM, GetAAR, PSI, GetAssumptionCache))
    return PreservedAnalyses::all();

  PreservedAnalyses PA;
  // runImpl eagerly invalidated every caller it inlined a JavaOp into, so keep
  // the FAM proxy alive (mirrors ModuleToFunctionPassAdaptor and the inline
  // round) instead of letting the outer module manager nuke all function
  // analyses. The proxy's deferred outer-invalidation still propagates any
  // module-analysis invalidation to dependent function analyses.
  PA.preserve<FunctionAnalysisManagerModuleProxy>();
  PA.preserveSet<AllAnalysesOn<Function>>();
  return PA;
}

} // end namespace llvm
