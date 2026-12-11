//===- NarrowOopDeopt.cpp - Narrow Java frame-state slots -----------------===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "llvm/Transforms/Jeandle/NarrowOopDeopt.h"
#include "llvm/Analysis/Jeandle/PartialEscapeUtils.h"
#include "llvm/IR/Constants.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/Jeandle/JeandleUtils.h"

using namespace llvm;
using namespace llvm::jeandle;

bool NarrowOopDeoptSlots::contains(const Use &U) {
  const auto *CB = dyn_cast<CallBase>(U.getUser());
  // Only a wide reference in a local or expression-stack slot has a narrow
  // encoding. Monitor owners, virtual-object references and scalar values
  // keep their location and payload.
  if (!CB || !isWideOopType(U.get()->getType()) ||
      !CB->isOperandBundleOfType(LLVMContext::OB_deopt, U.getOperandNo()) ||
      !CB->getFunction()->hasFnAttribute(jeandle::Attribute::UseCompressedOops))
    return false;

  if (ParsedCalls.insert(CB).second) {
    auto Parsed = pea::parseDeoptBundle(*CB);
    if (Parsed.Bundle) {
      OperandBundleUse Bundle = *CB->getOperandBundle(LLVMContext::OB_deopt);
      ArrayRef<Use> Inputs = Bundle.Inputs;
      unsigned BundleBegin = Inputs.begin() - CB->op_begin();
      auto Record = [&](const pea::ParsedDeoptScopeValue &Slot) {
        const auto &Enc = Slot.Encoding;
        if (Slot.TargetWireID || Enc.BasicType != T_OBJECT)
          return;
        const Use &Value = Inputs[Slot.ValueCell.OperandIndex];
        if (!isWideOopType(Value.get()->getType()))
          return;
        // Parsed cells count from the start of the bundle.
        NarrowEncodings[&Value] = {
            DeoptValueEncoding(Enc.Index, Enc.ValueType, T_NARROWOOP).encode(),
            BundleBegin + Slot.EncodingCell.OperandIndex};
      };
      for (const auto &Scope : Parsed.Bundle->Scopes) {
        llvm::for_each(Scope.Locals, Record);
        llvm::for_each(Scope.Stack, Record);
      }
    }
  }
  return NarrowEncodings.contains(&U);
}

void NarrowOopDeoptSlots::narrow(Use &U, Value *Narrow) const {
  auto It = NarrowEncodings.find(&U);
  assert(It != NarrowEncodings.end() && isNarrowOopType(Narrow->getType()));
  auto *CB = cast<CallBase>(U.getUser());
  // The slot's representation and its payload change together. An ordinary
  // call argument can reference the same decode and still use the wide ABI.
  assert(It->second.EncodingOperand + 1 == U.getOperandNo() &&
         "the encoding precedes its value");
  CB->setOperand(It->second.EncodingOperand,
                 ConstantInt::get(Type::getInt64Ty(CB->getContext()),
                                  It->second.Encoding));
  U.set(Narrow);
}
