//===- LowerAtomicOops.cpp - Prepare atomic oops for statepoints
//-----------===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "llvm/Transforms/Jeandle/LowerAtomicOops.h"
#include "llvm/ADT/ArrayRef.h"
#include "llvm/ADT/DenseMap.h"
#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/ADT/SmallVector.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/Jeandle/Metadata.h"
#include "llvm/IR/Module.h"
#include "llvm/IR/ValueHandle.h"
#include <array>

using namespace llvm;

namespace {

// O3 can merge cmpxchg results before extracting their components. Scalarize
// that use graph so only tracked scalar oops, including loop PHIs, reach RS4GC.
class AtomicOopLowering {
  // Inserted components may themselves be extracts from this graph. Keep
  // their scalar replacements current while the extracts are eliminated.
  using Components = std::array<WeakTrackingVH, 2>;
  DenseMap<Value *, Components> Scalars;

public:
  void lowerAggregates(ArrayRef<Instruction *> Aggregates) {
    // Every cycle in valid SSA passes through a PHI. Install all scalar PHIs
    // before expanding any operands so each non-PHI is expanded exactly once.
    for (Instruction *I : Aggregates) {
      auto *PN = dyn_cast<PHINode>(I);
      if (!PN)
        continue;
      auto *Ty = cast<StructType>(PN->getType());
      auto *Old =
          PHINode::Create(Ty->getElementType(0), PN->getNumIncomingValues(),
                          PN->getName() + ".old", PN->getIterator());
      auto *OK =
          PHINode::Create(Ty->getElementType(1), PN->getNumIncomingValues(),
                          PN->getName() + ".success", PN->getIterator());
      Old->setDebugLoc(PN->getDebugLoc());
      OK->setDebugLoc(PN->getDebugLoc());
      Scalars[PN] = {Old, OK};
    }

    for (Instruction *I : Aggregates)
      lower(I);

    // Backedges can now refer to the unique scalar expansion of each value.
    for (Instruction *I : Aggregates) {
      auto *PN = dyn_cast<PHINode>(I);
      if (!PN)
        continue;
      Components Result = Scalars.lookup(PN);
      for (unsigned N = 0; N != PN->getNumIncomingValues(); ++N) {
        Components Incoming = lower(PN->getIncomingValue(N));
        cast<PHINode>(Result[0])->addIncoming(Incoming[0],
                                              PN->getIncomingBlock(N));
        cast<PHINode>(Result[1])->addIncoming(Incoming[1],
                                              PN->getIncomingBlock(N));
      }
    }
  }

  Components lower(Value *V) {
    auto It = Scalars.find(V);
    if (It != Scalars.end())
      return It->second;
    if (auto *C = dyn_cast<Constant>(V))
      return {C->getAggregateElement(0U), C->getAggregateElement(1U)};

    auto *I = cast<Instruction>(V);
    assert(!isa<PHINode>(I) && "scalar PHIs must already exist");

    IRBuilder<> Builder(I);
    Components Result;
    if (auto *CX = dyn_cast<AtomicCmpXchgInst>(I)) {
      Type *OopTy = CX->getCompareOperand()->getType();
      Type *BitsTy = I->getDataLayout().getIntPtrType(OopTy);
      Value *Expected = Builder.CreatePtrToInt(CX->getCompareOperand(), BitsTy);
      Value *NewValue = Builder.CreatePtrToInt(CX->getNewValOperand(), BitsTy);
      auto *BitsCX = Builder.CreateAtomicCmpXchg(
          CX->getPointerOperand(), Expected, NewValue, CX->getAlign(),
          CX->getSuccessOrdering(), CX->getFailureOrdering(),
          CX->getSyncScopeID());
      BitsCX->setWeak(CX->isWeak());
      BitsCX->setVolatile(CX->isVolatile());
      BitsCX->copyMetadata(*CX);
      BitsCX->setDebugLoc(CX->getDebugLoc());
      // No safepoint or optimizing pass separates the integer witness from
      // its oop conversion. RS4GC treats this inttoptr as a base.
      Result = {
          Builder.CreateIntToPtr(Builder.CreateExtractValue(BitsCX, 0), OopTy),
          Builder.CreateExtractValue(BitsCX, 1)};
    } else if (auto *SI = dyn_cast<SelectInst>(I)) {
      Components True = lower(SI->getTrueValue());
      Components False = lower(SI->getFalseValue());
      Result = {Builder.CreateSelect(SI->getCondition(), True[0], False[0]),
                Builder.CreateSelect(SI->getCondition(), True[1], False[1])};
    } else if (auto *FI = dyn_cast<FreezeInst>(I)) {
      Components Input = lower(FI->getOperand(0));
      Result = {Builder.CreateFreeze(Input[0]), Builder.CreateFreeze(Input[1])};
    } else {
      auto *IV = cast<InsertValueInst>(I);
      assert(IV->getNumIndices() == 1 && "scalar cmpxchg component");
      Result = lower(IV->getAggregateOperand());
      Result[IV->getIndices()[0]] = IV->getInsertedValueOperand();
    }
    Scalars[V] = Result;
    return Result;
  }
};

} // namespace

PreservedAnalyses LowerAtomicOops::run(Function &F, FunctionAnalysisManager &) {
  if (!F.hasGC() || F.getGC() != "hotspotgc")
    return PreservedAnalyses::all();

  SmallVector<Instruction *> Aggregates;
  SmallPtrSet<Instruction *, 16> Seen;
  for (Instruction &I : instructions(F)) {
    auto *CX = dyn_cast<AtomicCmpXchgInst>(&I);
    if (!CX)
      continue;
    auto *Ty = dyn_cast<PointerType>(CX->getCompareOperand()->getType());
    if (Ty &&
        (Ty->getAddressSpace() == jeandle::AddrSpace::JavaHeapAddrSpace ||
         Ty->getAddressSpace() == jeandle::AddrSpace::NarrowOopAddrSpace)) {
      Aggregates.push_back(CX);
      Seen.insert(CX);
    }
  }
  if (Aggregates.empty())
    return PreservedAnalyses::all();

  SmallVector<ExtractValueInst *> Extracts;
  for (unsigned N = 0; N != Aggregates.size(); ++N) {
    for (Value *Operand : Aggregates[N]->operand_values()) {
      if (Operand->getType() == Aggregates[N]->getType()) {
        if (auto *I = dyn_cast<Instruction>(Operand))
          if (Seen.insert(I).second)
            Aggregates.push_back(I);
      }
    }
    for (User *U : Aggregates[N]->users()) {
      if (auto *EV = dyn_cast<ExtractValueInst>(U)) {
        Extracts.push_back(EV);
      } else {
        auto *I = cast<Instruction>(U);
        // Java has no aggregate arguments, fields or return values. Only
        // component selection and merging can follow the atomic result.
        assert((isa<PHINode>(I) || isa<SelectInst>(I) || isa<FreezeInst>(I) ||
                isa<InsertValueInst>(I)) &&
               "unexpected atomic aggregate use");
        if (Seen.insert(I).second)
          Aggregates.push_back(I);
      }
    }
  }

  AtomicOopLowering Lowering;
  Lowering.lowerAggregates(Aggregates);
  for (ExtractValueInst *EV : Extracts) {
    assert(EV->getNumIndices() == 1 && "scalar cmpxchg component");
    EV->replaceAllUsesWith(
        Lowering.lower(EV->getAggregateOperand())[EV->getIndices()[0]]);
    EV->eraseFromParent();
  }
  // Drop the whole graph together: aggregate PHIs can form cycles.
  for (Instruction *I : Aggregates)
    I->dropAllReferences();
  for (Instruction *I : Aggregates)
    I->eraseFromParent();

  PreservedAnalyses PA;
  PA.preserveSet<CFGAnalyses>();
  return PA;
}
