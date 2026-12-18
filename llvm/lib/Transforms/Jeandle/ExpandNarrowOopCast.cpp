//===- ExpandNarrowOopCast.cpp - Expand narrow oop casts -----------------===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "llvm/Transforms/Jeandle/ExpandNarrowOopCast.h"
#include "llvm/ADT/DenseMap.h"
#include "llvm/Analysis/InlineCost.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/Jeandle/Attributes.h"
#include "llvm/IR/Jeandle/OopCast.h"
#include "llvm/IR/Module.h"
#include "llvm/Support/Error.h"
#include "llvm/Transforms/Utils/Cloning.h"

using namespace llvm;

namespace {

class OopCastLowering {
  Module &M;
  bool VerifyOnly;
  bool RequireDefinition;
  DenseMap<Constant *, Constant *> Rebuilt;
  Function *Encode = nullptr;
  Function *Decode = nullptr;
  bool Changed = false;

  Expected<Function *> helper(Type *Src, Type *Dst) {
    bool Encoding =
        Src->getPointerAddressSpace() == jeandle::AddrSpace::JavaHeapAddrSpace;
    Function *&F = Encoding ? Encode : Decode;
    if (F)
      return F;
    StringRef Name =
        Encoding ? "jeandle.encode_heap_oop" : "jeandle.decode_heap_oop";
    F = M.getFunction(Name);
    if (!F)
      return createStringError("missing @" + Name);
    if (F->getFunctionType() != FunctionType::get(Dst, {Src}, false) ||
        F->getCallingConv() != CallingConv::Hotspot_JIT ||
        !jeandle::hasNullableOopParameter(*F) ||
        F->hasRetAttribute(Attribute::NonNull) ||
        F->getAttributes().getRetDereferenceableBytes() ||
        !F->hasFnAttribute("gc-leaf-function") || !F->doesNotThrow())
      return createStringError("invalid signature or leaf contract for @" +
                               Name);
    if (RequireDefinition &&
        (F->isDeclaration() || F->isPresplitCoroutine() ||
         F->getFnAttribute(jeandle::Attribute::LowerPhase).getValueAsString() !=
             "9" ||
         !isInlineViable(*F).isSuccess()))
      return createStringError("expected inlineable phase-9 definition for @" +
                               Name);
    return F;
  }

  Expected<Constant *> rebuild(Constant *C) {
    if (isa<GlobalValue, BlockAddress>(C) || !C->getNumOperands())
      return C;
    auto It = Rebuilt.find(C);
    if (It != Rebuilt.end())
      return It->second;

    SmallVector<Constant *, 4> Ops;
    bool Different = false;
    for (Value *V : C->operands()) {
      auto R = rebuild(cast<Constant>(V));
      if (!R)
        return R.takeError();
      Ops.push_back(*R);
      Different |= V != *R;
    }
    Constant *Result = C;
    auto *CE = dyn_cast<ConstantExpr>(C);
    if (CE && CE->getOpcode() == Instruction::AddrSpaceCast &&
        jeandle::isOopCast(Ops[0]->getType()->getScalarType(),
                           CE->getType()->getScalarType())) {
      if (VerifyOnly || !isa<ConstantPointerNull>(Ops[0]))
        return createStringError("cannot lower constant oop addrspacecast");
      Result = ConstantPointerNull::get(cast<PointerType>(C->getType()));
    } else if (Different) {
      if (CE)
        Result = CE->getWithOperands(Ops);
      else if (auto *S = dyn_cast<ConstantStruct>(C))
        Result = ConstantStruct::get(S->getType(), Ops);
      else if (auto *A = dyn_cast<ConstantArray>(C))
        Result = ConstantArray::get(A->getType(), Ops);
      else if (isa<ConstantVector>(C))
        Result = ConstantVector::get(Ops);
      else
        return createStringError(
            "unsupported constant containing oop addrspacecast");
    }
    Rebuilt[C] = Result;
    return Result;
  }

  Error visitOperands(User &U) {
    for (Use &Op : U.operands()) {
      auto *C = dyn_cast_or_null<Constant>(Op.get());
      if (!C)
        continue;
      auto R = rebuild(C);
      if (!R)
        return R.takeError();
      if (*R != C) {
        Op.set(*R);
        Changed = true;
      }
    }
    return Error::success();
  }

  Error visitInstruction(Instruction &I) {
    if (Error E = visitOperands(I))
      return E;
    if (auto *CB = dyn_cast<CallBase>(&I)) {
      if (!VerifyOnly)
        return Error::success();
      // getCalledFunction() returns null for an ABI-mismatched direct call.
      auto *F = dyn_cast<Function>(
          CB->getCalledOperand()->stripPointerCastsAndAliases());
      if (!F || (F->getName() != "jeandle.encode_heap_oop" &&
                 F->getName() != "jeandle.decode_heap_oop"))
        return Error::success();
      Value *Input = jeandle::getOopConversionInput(*CB);
      if (!Input)
        return createStringError("invalid oop conversion call to @" +
                                 F->getName());
      auto H = helper(Input->getType(), CB->getType());
      if (!H)
        return H.takeError();
      // The callee body can be viable while its GC or personality is
      // incompatible with this caller. Use the same check as InlineFunction.
      InlineFunctionInfo IFI;
      InlineResult CanInline = CanInlineCallSite(*CB, IFI);
      if (!CanInline.isSuccess())
        return createStringError("cannot inline @" + F->getName() + ": " +
                                 CanInline.getFailureReason());
      return Error::success();
    }
    auto *Cast = dyn_cast<AddrSpaceCastInst>(&I);
    if (!Cast || !jeandle::isOopCast(Cast->getSrcTy()->getScalarType(),
                                     Cast->getDestTy()->getScalarType()))
      return Error::success();
    // JavaOp helpers and the GC representation contract are scalar.
    if (Cast->getType()->isVectorTy())
      return createStringError("unsupported vector oop addrspacecast");
    if (VerifyOnly)
      return createStringError(
          "residual scalar oop addrspacecast before statepoints");
    Value *Input = Cast->getOperand(0);
    Value *Result;
    if (isa<ConstantPointerNull>(Input)) {
      Result = ConstantPointerNull::get(cast<PointerType>(Cast->getType()));
    } else {
      auto H = helper(Input->getType(), Cast->getType());
      if (!H)
        return H.takeError();
      IRBuilder<> B(Cast);
      auto *Call = B.CreateCall(*H, {Input});
      Call->setCallingConv((*H)->getCallingConv());
      Result = Call;
    }
    Cast->replaceAllUsesWith(Result);
    Cast->eraseFromParent();
    Changed = true;
    return Error::success();
  }

public:
  OopCastLowering(Module &M, bool VerifyOnly, bool RequireDefinition)
      : M(M), VerifyOnly(VerifyOnly), RequireDefinition(RequireDefinition) {}

  Expected<PreservedAnalyses> run() {
    if (!jeandle::moduleUsesCompressedOops(M))
      return PreservedAnalyses::all();
    // Each GlobalValue is its own root. Recursion into immutable constants
    // stops at global references, including cycles in global initializers.
    for (GlobalValue &G : M.global_values()) {
      if (Error E = visitOperands(G))
        return createStringError("@" + G.getName() + ": " +
                                 toString(std::move(E)));
      if (auto *F = dyn_cast<Function>(&G))
        for (BasicBlock &BB : *F)
          for (Instruction &I : make_early_inc_range(BB))
            if (Error E = visitInstruction(I))
              return createStringError("@" + F->getName() + ": " +
                                       toString(std::move(E)));
    }
    if (!Changed)
      return PreservedAnalyses::all();
    PreservedAnalyses PA;
    PA.preserve<FunctionAnalysisManagerModuleProxy>();
    PA.preserveSet<CFGAnalyses>();
    return PA;
  }
};

PreservedAnalyses runOopCasts(Module &M, bool VerifyOnly,
                              std::string *Diagnostic) {
  auto Result = OopCastLowering(M, VerifyOnly, VerifyOnly || Diagnostic).run();
  if (Result)
    return *Result;
  std::string Message = toString(Result.takeError());
  if (Diagnostic)
    *Diagnostic = std::move(Message);
  else
    M.getContext().emitError(Message);
  return PreservedAnalyses::none();
}
} // namespace

PreservedAnalyses ExpandNarrowOopCast::run(Module &M, ModuleAnalysisManager &) {
  return runOopCasts(M, /*VerifyOnly=*/false, Diagnostic);
}

PreservedAnalyses VerifyJeandleOopCasts::run(Module &M,
                                             ModuleAnalysisManager &) {
  return runOopCasts(M, /*VerifyOnly=*/true, Diagnostic);
}
