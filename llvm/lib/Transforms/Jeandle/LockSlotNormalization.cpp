//===- LockSlotNormalization.cpp - Retain one Java BasicLock slot ---------===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "llvm/Transforms/Jeandle/LockSlotNormalization.h"
#include "llvm/ADT/DenseSet.h"
#include "llvm/Analysis/Jeandle/LockAnalysis.h"
#include "llvm/IR/Constants.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/IntrinsicInst.h"
#include "llvm/IR/Jeandle/Deoptimization.h"

using namespace llvm;
using namespace llvm::jeandle::lock;

LockSlotNormalization llvm::jeandle::lock::planLockSlotNormalization(
    const MonitorRegion &Region,
    ArrayRef<EliminatedMonitorRecord> RecordsToEliminate,
    ArrayRef<RemovedMonitorRecord> RecordsToRemove) {
  LockSlotNormalization Plan;
  Plan.RetainedLock = Region.RetainedEnter.Lock->stripPointerCastsAndAliases();
  Plan.RecordsToEliminate.assign(RecordsToEliminate.begin(),
                                 RecordsToEliminate.end());
  Plan.RecordsToRemove.assign(RecordsToRemove.begin(), RecordsToRemove.end());
  auto AddDiscarded = [&](Value *Lock) {
    if (!Lock)
      return;
    Value *Slot = Lock->stripPointerCastsAndAliases();
    if (Slot != Plan.RetainedLock &&
        !llvm::is_contained(Plan.DiscardedLocks, Slot))
      Plan.DiscardedLocks.push_back(Slot);
  };
  for (const MonitorOp &Op : Region.RemovedMonitorOps)
    AddDiscarded(Op.Lock);
  for (const MonitorOp &Exit : Region.RetainedExits)
    AddDiscarded(Exit.Lock);
  if (!Region.RetainedExits.empty())
    Plan.ExitTemplate = Region.RetainedExits.front().Call;
  return Plan;
}

/// Return true when U is one of the exact bundle cells that must stay on its
/// discarded lock slot.
static bool isEliminatedLockUse(const Use &U,
                                ArrayRef<EliminatedMonitorRecord> Records) {
  auto *CB = dyn_cast<CallBase>(U.getUser());
  if (!CB)
    return false;
  return llvm::any_of(Records, [&](const EliminatedMonitorRecord &Record) {
    if (Record.Call != CB)
      return false;
    auto Deopt = CB->getOperandBundle(LLVMContext::OB_deopt);
    return Deopt && &Deopt->Inputs[Record.LockOperandIndex] == &U;
  });
}

/// Rewrite all requested monitor records of one deopt call to the coarsened
/// recursive encoding while keeping their own BasicLock slots.  Each record's
/// owner remains the real oop, and index=2 tells the VM to replay one
/// eliminated monitor enter.  The encoding cell is replaced in place so no
/// instruction held by the verified region becomes stale.
static void
eliminateDeoptMonitorRecords(CallBase *CB,
                             ArrayRef<EliminatedMonitorRecord> Records) {
  auto Deopt = CB->getOperandBundle(LLVMContext::OB_deopt);
  assert(Deopt && "eliminated record must belong to a deopt bundle");

  for (const EliminatedMonitorRecord &Record : Records) {
    if (Record.Call != CB || Record.AlreadyEliminated)
      continue;
    unsigned EncodingOperandIndex = Record.EncodingOperandIndex;
    const Use &EncodingUse = Deopt->Inputs[EncodingOperandIndex];
    auto *Encoding = dyn_cast<ConstantInt>(EncodingUse.get());
    assert(Encoding && Encoding->getBitWidth() == 64 &&
           "monitor encoding must be an i64 constant");
    jeandle::DeoptValueEncoding Decoded =
        jeandle::DeoptValueEncoding::decode(Encoding->getZExtValue());
    assert(Decoded.valueType() == jeandle::DeoptValueEncoding::MonitorType &&
           Decoded.index() == 0 &&
           "only a real monitor record can become a coarsened recursive "
           "record");
    CB->setOperand(
        EncodingUse.getOperandNo(),
        ConstantInt::get(Encoding->getType(),
                         jeandle::DeoptValueEncoding(
                             2, jeandle::DeoptValueEncoding::MonitorType,
                             Decoded.basicType())
                             .encode()));
  }
}

/// Delete the exact encoding/owner/lock triplets named by RecordsToRemove.
/// Rebuilding the call preserves every other operand bundle and shifts the
/// remaining operand indices consistently.
static void removeDeoptMonitorRecords(ArrayRef<RemovedMonitorRecord> Records) {
  SmallVector<CallBase *, 4> Calls;
  for (const RemovedMonitorRecord &Record : Records)
    if (!llvm::is_contained(Calls, Record.Call))
      Calls.push_back(Record.Call);

  for (CallBase *CB : Calls) {
    auto Deopt = CB->getOperandBundle(LLVMContext::OB_deopt);
    assert(Deopt && "removed monitor record must belong to a deopt bundle");

    SmallDenseSet<unsigned, 8> RemovedIndices;
    for (const RemovedMonitorRecord &Record : Records) {
      if (Record.Call != CB)
        continue;
      RemovedIndices.insert(Record.EncodingOperandIndex);
      RemovedIndices.insert(Record.OwnerOperandIndex);
      RemovedIndices.insert(Record.LockOperandIndex);
    }

    SmallVector<Value *, 16> Inputs;
    for (unsigned I = 0; I != Deopt->Inputs.size(); ++I)
      if (!RemovedIndices.contains(I))
        Inputs.push_back(Deopt->Inputs[I].get());

    SmallVector<OperandBundleDef, 4> Bundles;
    CB->getOperandBundlesAsDefs(Bundles);
    auto DeoptBundle =
        llvm::find_if(Bundles, [](const OperandBundleDef &Bundle) {
          return Bundle.getTag() == "deopt";
        });
    assert(DeoptBundle != Bundles.end() &&
           "deopt bundle disappeared during normalization");
    if (DeoptBundle != Bundles.end())
      *DeoptBundle = OperandBundleDef("deopt", Inputs);

    CallBase *NewCB = CallBase::Create(CB, Bundles, CB->getIterator());
    NewCB->takeName(CB);
    NewCB->copyMetadata(*CB);
    CB->replaceAllUsesWith(NewCB);
    CB->eraseFromParent();
  }
}

void llvm::jeandle::lock::applyLockSlotNormalization(
    MonitorRegion &Region, const LockSlotNormalization &Plan) {
  for (Instruction *I : Region.LifetimeMarkersToErase)
    if (I && I->getParent())
      I->eraseFromParent();

  for (Value *Lock : Plan.DiscardedLocks) {
    if (!Lock || Lock == Plan.RetainedLock ||
        Lock->getType() != Plan.RetainedLock->getType())
      continue;
    Lock->replaceUsesWithIf(Plan.RetainedLock, [&](Use &U) {
      return !isEliminatedLockUse(U, Plan.RecordsToEliminate);
    });
  }

  SmallVector<CallBase *, 4> Calls;
  for (const EliminatedMonitorRecord &Record : Plan.RecordsToEliminate)
    if (!llvm::is_contained(Calls, Record.Call))
      Calls.push_back(Record.Call);
  for (CallBase *CB : Calls) {
    SmallVector<EliminatedMonitorRecord, 4> Records;
    for (const EliminatedMonitorRecord &Record : Plan.RecordsToEliminate)
      if (Record.Call == CB)
        Records.push_back(Record);
    eliminateDeoptMonitorRecords(CB, Records);
  }

  // A path may leave the coarsened region before the retained exit, typically
  // through a deopt or exceptional return.  Clone the retained unlock onto
  // every such edge before erasing the original region operations.
  assert((Region.EarlyExitPoints.empty() || Plan.ExitTemplate) &&
         "early exit requires an unlock template");
  for (const MonitorRegion::EarlyExit &Early : Region.EarlyExitPoints) {
    Instruction *Point = Early.Point;
    if (!Point || !Point->getParent())
      continue;
    CallInst::Create(Plan.ExitTemplate, ArrayRef<OperandBundleDef>(),
                     Point->getIterator());
  }

  // This recreation must follow all index-based encoding edits and early-exit
  // cloning, because it changes every later operand index and invalidates the
  // original call pointers held by the plan.
  removeDeoptMonitorRecords(Plan.RecordsToRemove);

  for (const MonitorOp &Op : Region.RemovedMonitorOps)
    if (Op.Call && Op.Call->getParent())
      Op.Call->eraseFromParent();

  for (Value *Lock : Plan.DiscardedLocks) {
    auto *AI = dyn_cast_or_null<AllocaInst>(Lock);
    if (AI && AI->use_empty() && AI->getParent())
      AI->eraseFromParent();
  }
}
