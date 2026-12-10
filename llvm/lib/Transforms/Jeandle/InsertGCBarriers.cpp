//===- InsertGCBarriers.cpp - Insert GC Barriers --------------------------===//
//
// Copyright (c) 2025, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "llvm/Transforms/Jeandle/InsertGCBarriers.h"
#include "llvm/Analysis/AssumptionCache.h"
#include "llvm/Analysis/InlineCost.h"
#include "llvm/Analysis/LoopInfo.h"
#include "llvm/IR/DerivedTypes.h"
#include "llvm/IR/Dominators.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/Instruction.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/Jeandle/Metadata.h"
#include "llvm/IR/Jeandle/OopCast.h"
#include "llvm/IR/Module.h"
#include "llvm/Support/Debug.h"
#include "llvm/Transforms/Jeandle/CheckFacts.h"
#include "llvm/Transforms/Jeandle/ExpandNarrowOopCast.h"
#include "llvm/Transforms/Utils/BasicBlockUtils.h"

using namespace llvm;

#define DEBUG_TYPE "insert-gc-barriers"

namespace {

bool isJavaHeapReferenceWrite(Value *StoredValue, Value *StoreAddress) {
  if (!StoredValue->getType()->isPointerTy() ||
      !StoreAddress->getType()->isPointerTy()) {
    return false;
  }

  PointerType *StoredValueTy = dyn_cast<PointerType>(StoredValue->getType());
  PointerType *StoreAddressTy = dyn_cast<PointerType>(StoreAddress->getType());

  if ((StoredValueTy->getAddressSpace() !=
           jeandle::AddrSpace::JavaHeapAddrSpace &&
       StoredValueTy->getAddressSpace() !=
           jeandle::AddrSpace::NarrowOopAddrSpace) ||
      StoreAddressTy->getAddressSpace() !=
          jeandle::AddrSpace::JavaHeapAddrSpace) {
    return false;
  }

  return true;
}

struct ReferenceWrite {
  Instruction *Inst;
  Value *Address;
  Value *ValueToStore;
  bool ExpectedIsNull;
  bool NewIsNull;
};

Value *wideOop(IRBuilder<> &Builder, Value *Oop) {
  Type *OopTy = PointerType::get(Builder.getContext(),
                                 jeandle::AddrSpace::JavaHeapAddrSpace);
  return jeandle::createOopCast(Builder, Oop, OopTy);
}

// Keep the old value narrow when its only wide uses compare it to null.
// This also exposes strong cmpxchg witness == expected to InstCombine before
// O3. A weak cmpxchg retains separate witness and success values.
void narrowAtomicNullTests(AddrSpaceCastInst &Decode,
                           const SmallPtrSetImpl<Value *> &ImplicitChecks) {
  SmallVector<ICmpInst *, 4> Tests;
  for (User *U : Decode.users()) {
    auto *Cmp = dyn_cast<ICmpInst>(U);
    if (!Cmp || !Cmp->isEquality() || ImplicitChecks.contains(Cmp) ||
        (!isa<ConstantPointerNull>(Cmp->getOperand(0)) &&
         !isa<ConstantPointerNull>(Cmp->getOperand(1))))
      return;
    Tests.push_back(Cmp);
  }
  Value *Old = Decode.getOperand(0);
  Constant *Null = ConstantPointerNull::get(cast<PointerType>(Old->getType()));
  for (ICmpInst *Cmp : Tests) {
    Cmp->setOperand(0, Old);
    Cmp->setOperand(1, Null);
    Cmp->setSameSign(false);
  }
  Decode.eraseFromParent();
}

Function *getNarrowLoadedPreBarrier(Module &M) {
  Function *F = M.getFunction("jeandle.g1_pre_barrier_loaded_narrow");
  if (!F || F->isDeclaration() || F->isPresplitCoroutine() ||
      F->getCallingConv() != CallingConv::Hotspot_JIT || F->arg_size() != 1 ||
      F->isVarArg() || !F->getReturnType()->isVoidTy() ||
      !jeandle::isNarrowOopType(F->getArg(0)->getType()) ||
      !jeandle::hasNullableOopParameter(*F) || !F->doesNotThrow() ||
      !F->hasFnAttribute("gc-leaf-function") ||
      F->getFnAttribute(jeandle::Attribute::LowerPhase).getValueAsString() !=
          "9" ||
      !isInlineViable(*F).isSuccess())
    return nullptr;
  return F;
}

} // end anonymous namespace

PreservedAnalyses InsertGCBarriers::run(Function &F,
                                        FunctionAnalysisManager &FAM) {
  bool ChangedCFG = false;

  Module *M = F.getParent();

  // Only java method compilations need gc barriers.
  if (!M->getNamedMetadata(jeandle::Metadata::JavaMethodCompilation)) {
    return PreservedAnalyses::all();
  }

  Function *PreBarrierFunc = M->getFunction("jeandle.pre_barrier");
  assert(PreBarrierFunc != nullptr && "jeandle.pre_barrier must exist");

  Function *PostBarrierFunc = M->getFunction("jeandle.post_barrier");
  assert(PostBarrierFunc != nullptr && "jeandle.post_barrier must exist");

  LLVM_DEBUG(dbgs() << "Inserting GC barriers in " << F.getName() << "\n");
  std::optional<jeandle::OopCheckFacts> Facts;
  SmallVector<ReferenceWrite> JavaHeapWrites;
  SmallVector<AddrSpaceCastInst *, 4> AtomicDecodes;
  for (auto &I : instructions(F)) {
    if (auto *Cast = dyn_cast<AddrSpaceCastInst>(&I)) {
      if (jeandle::isWideOopType(Cast->getType()) &&
          jeandle::isNarrowOopType(Cast->getSrcTy()) &&
          jeandle::isJavaHeapAtomicOop(Cast->getOperand(0)) &&
          !Cast->use_empty() && isa<ICmpInst>(*Cast->user_begin()))
        AtomicDecodes.push_back(Cast);
      continue;
    }
    Value *Address = nullptr;
    Value *StoredValue = nullptr;
    if (auto *SI = dyn_cast<StoreInst>(&I)) {
      Address = SI->getPointerOperand();
      StoredValue = SI->getValueOperand();
    } else if (auto *CX = dyn_cast<AtomicCmpXchgInst>(&I)) {
      Address = CX->getPointerOperand();
      StoredValue = CX->getNewValOperand();
    } else if (auto *RMW = dyn_cast<AtomicRMWInst>(&I)) {
      if (RMW->getOperation() != AtomicRMWInst::Xchg)
        continue;
      Address = RMW->getPointerOperand();
      StoredValue = RMW->getValOperand();
    }
    if (!StoredValue || !isJavaHeapReferenceWrite(StoredValue, Address))
      continue;

    // Prove both operands on the original CFG. Splitting a CAS success edge
    // invalidates the analyses even for subsequent writes in the same block.
    if (!Facts)
      Facts.emplace(FAM.getResult<DominatorTreeAnalysis>(F),
                    FAM.getResult<AssumptionAnalysis>(F));
    auto *CX = dyn_cast<AtomicCmpXchgInst>(&I);
    bool ExpectedIsNull =
        CX && Facts->isKnownNull(CX->getCompareOperand(), &I);
    bool NewIsNull = Facts->isKnownNull(StoredValue, &I);
    JavaHeapWrites.push_back(
        {&I, Address, StoredValue, ExpectedIsNull, NewIsNull});
  }

  if (JavaHeapWrites.empty())
    return PreservedAnalyses::all();

  if (!AtomicDecodes.empty() && Facts->usesCompressedOops()) {
    SmallPtrSet<Value *, 16> ImplicitChecks;
    collectImplicitOopChecks(F, ImplicitChecks);
    for (AddrSpaceCastInst *Decode : AtomicDecodes)
      narrowAtomicNullTests(*Decode, ImplicitChecks);
  }

  Function *LoadedPreBarrier = M->getFunction("jeandle.pre_barrier_loaded");
  Function *NarrowLoadedPreBarrier = getNarrowLoadedPreBarrier(*M);
  for (auto [I, DerivedPointer, StoredValue, ExpectedIsNull, NewIsNull] :
       JavaHeapWrites) {
    IRBuilder<> PreBuilder(I);
    IRBuilder<> PostBuilder(I->getNextNode());

    if (auto *SI = dyn_cast<StoreInst>(I)) {
      assert(SI->isAtomic() && "store in java heap is expected to be atomic");
      CallInst *PreCall = PreBuilder.CreateCall(PreBarrierFunc, DerivedPointer);
      PreCall->setCallingConv(CallingConv::Hotspot_JIT);
    } else if (!ExpectedIsNull) {
      // A successful CAS overwrites expected. Xchg supplies the actual old
      // value; keep its loaded-value barrier adjacent with no safepoint.
      auto *CX = dyn_cast<AtomicCmpXchgInst>(I);
      IRBuilder<> &Builder = CX ? PreBuilder : PostBuilder;
      Value *OldValue = CX ? CX->getCompareOperand() : I;
      Function *Barrier = LoadedPreBarrier;
      // A live decode immediately following xchg is already required on the
      // marking-disabled path. Share that witness with the SATB barrier.
      auto *Witness = dyn_cast<AddrSpaceCastInst>(I->getNextNode());
      if (!CX && Witness && Witness->getOperand(0) == I &&
          jeandle::isWideOopType(Witness->getType()) && !Witness->use_empty()) {
        OldValue = Witness;
        Builder.SetInsertPoint(Witness->getNextNode());
      } else if (NarrowLoadedPreBarrier &&
                 jeandle::isNarrowOopType(OldValue->getType())) {
        Barrier = NarrowLoadedPreBarrier;
      } else {
        OldValue = wideOop(Builder, OldValue);
      }
      assert(Barrier && "loaded pre-barrier must exist");
      CallInst *PreCall = Builder.CreateCall(Barrier, OldValue);
      PreCall->setCallingConv(CallingConv::Hotspot_JIT);
    }

    // Insert post-barrier after the store.
    if (!NewIsNull) {
      if (auto *CX = dyn_cast<AtomicCmpXchgInst>(I)) {
        // Witness equality does not imply success for weak cmpxchg.
        Value *Succeeded = PostBuilder.CreateExtractValue(CX, 1);
        Instruction *ThenTerm = SplitBlockAndInsertIfThen(
            Succeeded, PostBuilder.GetInsertPoint(), false);
        PostBuilder.SetInsertPoint(ThenTerm);
        ChangedCFG = true;
      }

      CallInst *PostCall = PostBuilder.CreateCall(
          PostBarrierFunc, {DerivedPointer, wideOop(PostBuilder, StoredValue)});
      PostCall->setCallingConv(CallingConv::Hotspot_JIT);
    }
  }

  if (ChangedCFG)
    return PreservedAnalyses::none();

  PreservedAnalyses PA;
  PA.preserveSet<CFGAnalyses>();
  PA.preserve<LoopAnalysis>();

  return PA;
}
