//===- LoopInduction.h - Induction updates and exits -----------*- C++ -*-===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#ifndef LLVM_LIB_TRANSFORMS_JEANDLE_LOOPINDUCTION_H
#define LLVM_LIB_TRANSFORMS_JEANDLE_LOOPINDUCTION_H

#include "llvm/Analysis/LoopInfo.h"
#include "llvm/IR/Instructions.h"
#include <optional>

namespace llvm::jeandle {

// Keep subtraction explicit. Negating a signed minimum in the source type
// would change the direction of the mathematical recurrence.
struct InductionStep {
  Value *Operand;
  bool Subtract;

  static std::optional<InductionStep> match(BinaryOperator *Update,
                                            PHINode *Phi) {
    if (Update->getOpcode() == Instruction::Add) {
      if (Update->getOperand(0) == Phi)
        return InductionStep{Update->getOperand(1), false};
      if (Update->getOperand(1) == Phi)
        return InductionStep{Update->getOperand(0), false};
    }
    if (Update->getOpcode() == Instruction::Sub && Update->getOperand(0) == Phi)
      return InductionStep{Update->getOperand(1), true};
    return std::nullopt;
  }
};

// Normalize the condition to "checked IV predicate limit" on the
// continuation edge. This describes one exit, without assuming a trip
// count, progress or even that the exit is visited on every iteration.
struct InductionExit {
  PHINode *IV;
  BinaryOperator *Next;
  InductionStep Step;
  Value *Limit;
  ICmpInst::Predicate Predicate;
  bool TestsCurrent;

  static std::optional<InductionExit> match(Loop &L, BranchInst &Exit,
                                            BasicBlock *Continue) {
    if (!Exit.isConditional())
      return std::nullopt;
    auto *Cmp = dyn_cast<ICmpInst>(Exit.getCondition());
    unsigned Edge = Exit.getSuccessor(0) != Continue;
    if (!Cmp || Exit.getSuccessor(Edge) != Continue ||
        L.contains(Exit.getSuccessor(!Edge)))
      return std::nullopt;
    auto Pred = Edge ? Cmp->getInversePredicate() : Cmp->getPredicate();
    Value *Checked = Cmp->getOperand(0), *Limit = Cmp->getOperand(1);
    if (L.isLoopInvariant(Checked)) {
      std::swap(Checked, Limit);
      Pred = ICmpInst::getSwappedPredicate(Pred);
    }
    if (!Checked->getType()->isIntegerTy() || !L.isLoopInvariant(Limit))
      return std::nullopt;
    auto *IV = dyn_cast<PHINode>(Checked);
    if (!IV) {
      auto *Op = dyn_cast<BinaryOperator>(Checked);
      if (!Op)
        return std::nullopt;
      IV = dyn_cast<PHINode>(Op->getOperand(0));
      if (!IV || IV->getParent() != L.getHeader())
        IV = dyn_cast<PHINode>(Op->getOperand(1));
    }
    BasicBlock *Latch = L.getLoopLatch();
    if (!IV || IV->getParent() != L.getHeader() || !Latch)
      return std::nullopt;
    auto *Next = dyn_cast<BinaryOperator>(IV->getIncomingValueForBlock(Latch));
    if (!Next || (Checked != IV && Checked != Next))
      return std::nullopt;
    auto Step = InductionStep::match(Next, IV);
    if (!Step || !L.isLoopInvariant(Step->Operand))
      return std::nullopt;
    return InductionExit{IV, Next, *Step, Limit, Pred, Checked == IV};
  }
};
} // namespace llvm::jeandle

#endif // LLVM_LIB_TRANSFORMS_JEANDLE_LOOPINDUCTION_H
