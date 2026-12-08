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
#include "llvm/Analysis/Jeandle/LockAnalysis.h"
#include "llvm/IR/Constants.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/IntrinsicInst.h"
#include "llvm/IR/Jeandle/Deoptimization.h"

using namespace llvm;
using namespace llvm::jeandle::lock;

LockSlotNormalization llvm::jeandle::lock::planLockSlotNormalization(
    const MonitorRegion &Region,
    ArrayRef<EliminatedMonitorRecord> RecordsToEliminate) {
  LockSlotNormalization Plan;
  Plan.RetainedLock = Region.RetainedEnter.Lock->stripPointerCastsAndAliases();
  Plan.RecordsToEliminate.assign(RecordsToEliminate.begin(),
                                 RecordsToEliminate.end());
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
  auto *CB = dyn_cast<CallInst>(U.getUser());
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
eliminateDeoptMonitorRecords(CallInst *CB,
                             ArrayRef<unsigned> EncodingOperandIndices) {
  auto Deopt = CB->getOperandBundle(LLVMContext::OB_deopt);
  assert(Deopt && "eliminated record must belong to a deopt bundle");

  for (unsigned EncodingOperandIndex : EncodingOperandIndices) {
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

  SmallVector<CallInst *, 4> Calls;
  for (const EliminatedMonitorRecord &Record : Plan.RecordsToEliminate)
    if (!llvm::is_contained(Calls, Record.Call))
      Calls.push_back(Record.Call);
  for (CallInst *CB : Calls) {
    SmallVector<unsigned, 4> EncodingOperandIndices;
    for (const EliminatedMonitorRecord &Record : Plan.RecordsToEliminate)
      if (Record.Call == CB)
        EncodingOperandIndices.push_back(Record.EncodingOperandIndex);
    eliminateDeoptMonitorRecords(CB, EncodingOperandIndices);
  }

  // A path may leave the coarsened region before the retained exit, typically
  // through a deopt or exceptional return.  Clone the retained unlock onto
  // every such edge before erasing the original region operations.
  assert(!Region.EarlyExitPoints.empty() || !Plan.ExitTemplate ||
         "retained exit must exist when no early exit is introduced");
  for (const MonitorRegion::EarlyExit &Early : Region.EarlyExitPoints) {
    Instruction *Point = Early.Point;
    if (!Point || !Point->getParent())
      continue;
    CallInst *Exit = cast<CallInst>(Plan.ExitTemplate->clone());
    Exit->insertBefore(Point->getIterator());
  }

  for (const MonitorOp &Op : Region.RemovedMonitorOps)
    if (Op.Call && Op.Call->getParent())
      Op.Call->eraseFromParent();

  for (Value *Lock : Plan.DiscardedLocks) {
    auto *AI = dyn_cast_or_null<AllocaInst>(Lock);
    if (AI && AI->use_empty() && AI->getParent())
      AI->eraseFromParent();
  }
}
