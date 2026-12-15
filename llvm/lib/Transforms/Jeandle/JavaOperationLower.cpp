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
#include "llvm/Analysis/ValueTracking.h"
#include "llvm/IR/ConstantRange.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/Jeandle/Attributes.h"
#include "llvm/IR/Jeandle/HashCodeIntrinsics.h"
#include "llvm/IR/Jeandle/JeandleUtils.h"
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

// Keep the semantic operation through PEA. At this point small constant
// ranges can still fold into the caller, but a dynamic range needs only one
// call to the VM's type-specialized leaf, regardless of the array length.
static bool lowerHashCodeToStub(CallBase &CB, bool SingleSite) {
  auto Kind = jeandle::decodeVectorizedHashCode(CB);
  if (!Kind || !isa<CallInst>(CB) || CB.isMustTailCall() ||
      CB.hasOperandBundles() || CB.getCallingConv() != CallingConv::Hotspot_JIT)
    return false;
  auto *Length = dyn_cast<ConstantInt>(CB.getArgOperand(2));
  if (jeandle::isInlineHashCodeLength(CB.getArgOperand(2)))
    return false;

  if (!Length && computeConstantRange(CB.getArgOperand(2), /*ForSigned=*/true)
                     .getSignedMax()
                     .sle(7))
    return false;

  // A single whole-array int hash can fold both the seed and starting
  // displacement throughout the vector tiers. Avoid duplicating the kernel
  // when the caller contains more than one hash operation.
  if (!Length && SingleSite && *Kind == 10 &&
      CB.getModule()->getTargetTriple().getArch() == Triple::x86_64 &&
      isa<ConstantInt>(CB.getArgOperand(1)) &&
      cast<ConstantInt>(CB.getArgOperand(1))->isZero() &&
      isa<ConstantInt>(CB.getArgOperand(3)) &&
      cast<ConstantInt>(CB.getArgOperand(3))->isOne())
    return false;

  // Older template modules and standalone IR may have no installed stubs.
  Attribute Entry = CB.getCalledFunction()->getFnAttribute(
      "jeandle.hashcode-stub." + std::to_string(*Kind));
  if (!Entry.isStringAttribute() || Entry.getValueAsString().empty())
    return false;
  StringRef Name = Entry.getValueAsString();
  Module &M = *CB.getModule();
  auto *Ty = FunctionType::get(
      CB.getType(), CB.getFunctionType()->params().drop_back(), false);
  auto Effects = MemoryEffects::argMemOnly(ModRefInfo::Ref);
  Function *Stub = M.getFunction(Name);
  if (!Stub) {
    if (M.getNamedValue(Name))
      return false;
    Stub = Function::Create(Ty, Function::ExternalLinkage, Name, M);
    Stub->setCallingConv(CallingConv::Hotspot_JIT);
    Stub->addFnAttr("gc-leaf-function");
    Stub->setDoesNotThrow();
    Stub->setMemoryEffects(Effects);
    Stub->addParamAttr(0, Attribute::ReadOnly);
    Stub->addParamAttr(
        0, Attribute::getWithCaptureInfo(M.getContext(), CaptureInfo::none()));
  } else if (Stub->getFunctionType() != Ty || !Stub->isDeclaration() ||
             Stub->getCallingConv() != CallingConv::Hotspot_JIT ||
             !Stub->hasFnAttribute("gc-leaf-function") ||
             !Stub->doesNotThrow() || Stub->getMemoryEffects() != Effects ||
             !Stub->getArg(0)->hasNoCaptureAttr()) {
    return false;
  }

  IRBuilder<> B(&CB);
  auto *Call = B.CreateCall(Stub, {CB.getArgOperand(0), CB.getArgOperand(1),
                                   CB.getArgOperand(2), CB.getArgOperand(3)});
  Call->setCallingConv(Stub->getCallingConv());
  Call->takeName(&CB);
  CB.replaceAllUsesWith(Call);
  CB.eraseFromParent();
  return true;
}

static bool isLateOopHelper(const Function &F) {
  return F.getName() == "jeandle.encode_heap_oop" ||
         F.getName() == "jeandle.decode_heap_oop" ||
         F.getName() == "jeandle.g1_pre_barrier_loaded_narrow";
}

static InlineResult checkJavaOpDefinition(Function &F) {
  if (F.isDeclaration())
    return InlineResult::failure("declaration without a definition");
  if (F.isPresplitCoroutine())
    return InlineResult::failure("presplit coroutine");
  return isInlineViable(F);
}

static void reportOopInlineFailure(Function &Caller, Function &Callee,
                                   InlineResult Failure,
                                   std::string *Diagnostic) {
  std::string Message = ("@" + Caller.getName() + ": cannot inline @" +
                         Callee.getName() + ": " + Failure.getFailureReason())
                            .str();
  if (Diagnostic)
    *Diagnostic = std::move(Message);
  else
    Caller.getContext().emitError(Message);
}

// SimplifyCFG may merge an unmarked Java backedge with a native scan's
// exit and leave the scan's loop ID on the caller after full unrolling.
// Give Java latches their own nonempty ID before inlining. Preserve any
// existing directives, even on loops with differently annotated latches.
static bool preserveJavaLoopIDs(Function &F, LoopInfo &LI) {
  LLVMContext &C = F.getContext();
  auto *Java = MDNode::get(
      C, {MDString::get(C, jeandle::Metadata::NativeIntrinsicLoop),
          ConstantAsMetadata::get(ConstantInt::get(Type::getInt32Ty(C), 0))});
  bool Changed = false;
  for (Loop *L : LI.getLoopsInPreorder()) {
    MDNode *ID = nullptr;
    SmallVector<BasicBlock *, 4> Latches;
    L->getLoopLatches(Latches);
    for (BasicBlock *BB : Latches) {
      Instruction *Br = BB->getTerminator();
      MDNode *Old = Br->getMetadata(LLVMContext::MD_loop);
      if (Old && Old->getNumOperands() > 1)
        continue;
      if (!ID)
        ID = makePostTransformationMetadata(C, nullptr, {}, {Java});
      Br->setMetadata(LLVMContext::MD_loop, ID);
      Changed = true;
    }
  }
  return Changed;
}

static bool
runImpl(Module &M, int Phase, std::string *Diagnostic,
        FunctionAnalysisManager *FAM,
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

    if (FAM && jeandle::shouldVerifyLoweredSafepoints())
      for (Function &F : M)
        if (jeandle::isRootJavaMethodFunction(F))
          Changed |= preserveJavaLoopIDs(F, FAM->getResult<LoopAnalysis>(F));
  }

  auto shouldInline = [Phase](const Function &F) -> bool {
    if (jeandle::getMemoryBarrierKind(F.getName()) ||
        F.getName() == jeandle::ReplayPublicationBarrierName ||
        !F.hasFnAttribute(jeandle::Attribute::LowerPhase))
      return false;
    // Ordinary oop conversions and the narrow SATB helper belong after GC
    // relocation. Let the checked expansion boundary diagnose an incompatible
    // conversion in a replay, even when the template requests earlier lowering.
    if (isLateOopHelper(F))
      return Phase == 9 && F.getFnAttribute(jeandle::Attribute::LowerPhase)
                                   .getValueAsString() == "9";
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

    Calls.clear();
    for (User *U : F.users())
      if (auto *CB = dyn_cast<CallBase>(U))
        if (CB->getCalledFunction() == &F)
          Calls.insert(CB);

    // llvm.used can retain an optional helper declaration even when the
    // method has no calls to lower.
    if (Calls.empty())
      continue;
    bool CheckedOop = Phase == 9 && isLateOopHelper(F);
    if (CheckedOop) {
      InlineResult Viable = checkJavaOpDefinition(F);
      if (!Viable.isSuccess()) {
        reportOopInlineFailure(*Calls.front()->getCaller(), F, Viable,
                               Diagnostic);
        return Changed;
      }
    } else {
      assert(checkJavaOpDefinition(F).isSuccess() &&
             "JavaOp definition must be viable for inlining");
    }

    // Leaf JavaOps can introduce native loops after Java backedge polls have
    // been processed. The verifier proves their trip bounds after inlining,
    // where the maximum intrinsic input length is visible.
    if (Phase == 1 && FAM && jeandle::shouldVerifyLoweredSafepoints() &&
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
      if (Phase == 1 && F.getName() == "jeandle.vectorized_hashcode" &&
          lowerHashCodeToStub(*CB, Calls.size() == 1)) {
        Changed = true;
        if (FAM)
          FAM->invalidate(*Caller, PreservedAnalyses::none());
        continue;
      }
      InlineFunctionInfo IFI(GetAssumptionCache, &PSI, nullptr, nullptr);
      InlineResult Res = InlineFunction(*CB, IFI, /*MergeAttributes=*/true,
                                        &GetAAR(F), /*InsertLifetime=*/true);
      if (!Res.isSuccess()) {
        if (CheckedOop) {
          reportOopInlineFailure(*Caller, F, Res, Diagnostic);
          return Changed;
        }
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

  if (!runImpl(M, Phase, Diagnostic, &FAM, GetAAR, PSI, GetAssumptionCache))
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
