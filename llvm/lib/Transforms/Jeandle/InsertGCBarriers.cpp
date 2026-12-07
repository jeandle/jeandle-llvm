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
#include "llvm/Analysis/LoopInfo.h"
#include "llvm/IR/DerivedTypes.h"
#include "llvm/IR/Dominators.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/Instruction.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/Jeandle/Metadata.h"
#include "llvm/IR/Module.h"
#include "llvm/Support/Debug.h"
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
};

Value *wideOop(IRBuilder<> &Builder, Value *Oop) {
  Type *OopTy = PointerType::get(Builder.getContext(),
                                 jeandle::AddrSpace::JavaHeapAddrSpace);
  return Builder.CreateAddrSpaceCast(Oop, OopTy);
}

} // end anonymous namespace

PreservedAnalyses InsertGCBarriers::run(Function &F,
                                        FunctionAnalysisManager &FAM) {
  bool Changed = false;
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
  SmallVector<ReferenceWrite> JavaHeapWrites;
  for (auto &I : instructions(F)) {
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
    if (StoredValue && isJavaHeapReferenceWrite(StoredValue, Address))
      JavaHeapWrites.push_back({&I, Address, StoredValue});
  }

  for (auto [I, DerivedPointer, StoredValue] : JavaHeapWrites) {
    IRBuilder<> PreBuilder(I);
    IRBuilder<> PostBuilder(I->getNextNode());

    if (auto *SI = dyn_cast<StoreInst>(I)) {
      assert(SI->isAtomic() && "store in java heap is expected to be atomic");
      CallInst *PreCall = PreBuilder.CreateCall(PreBarrierFunc, DerivedPointer);
      PreCall->setCallingConv(CallingConv::Hotspot_JIT);
    } else {
      Function *LoadedPreBarrier = M->getFunction("jeandle.pre_barrier_loaded");
      assert(LoadedPreBarrier && "jeandle.pre_barrier_loaded must exist");
      // A successful CAS overwrites expected. Xchg supplies the actual old
      // value; keep its loaded-value barrier adjacent with no safepoint.
      auto *CX = dyn_cast<AtomicCmpXchgInst>(I);
      IRBuilder<> &Builder = CX ? PreBuilder : PostBuilder;
      Value *OldValue = CX ? CX->getCompareOperand() : I;
      // A CAS with null expected either overwrites null or leaves the slot
      // unchanged, so neither outcome contributes a SATB entry.
      if (!isa<ConstantPointerNull>(OldValue)) {
        CallInst *PreCall =
            Builder.CreateCall(LoadedPreBarrier, wideOop(Builder, OldValue));
        PreCall->setCallingConv(CallingConv::Hotspot_JIT);
      }
    }

    // Insert post-barrier after the store.
    if (!isa<ConstantPointerNull>(StoredValue)) {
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
    Changed = true;
  }

  if (!Changed) {
    return PreservedAnalyses::all();
  }
  if (ChangedCFG)
    return PreservedAnalyses::none();

  PreservedAnalyses PA;
  PA.preserveSet<CFGAnalyses>();
  PA.preserve<LoopAnalysis>();

  return PA;
}
