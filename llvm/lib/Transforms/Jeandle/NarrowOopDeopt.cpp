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
  if (!CB ||
      !CB->isOperandBundleOfType(LLVMContext::OB_deopt, U.getOperandNo()) ||
      !CB->getFunction()->hasFnAttribute(jeandle::Attribute::UseCompressedOops))
    return false;

  if (ParsedCalls.insert(CB).second) {
    auto Parsed = pea::parseDeoptBundle(*CB);
    if (Parsed.Bundle) {
      ArrayRef<Use> Inputs =
          CB->getOperandBundle(LLVMContext::OB_deopt)->Inputs;
      for (const auto &Scope : Parsed.Bundle->Scopes) {
        auto Record = [&](const pea::ParsedDeoptScopeValue &Slot) {
          const auto &Enc = Slot.Encoding;
          if (!Slot.TargetWireID && Enc.BasicType == T_OBJECT)
            NarrowEncodings[&Inputs[Slot.ValueCell.OperandIndex]] =
                DeoptValueEncoding(Enc.Index, Enc.ValueType, T_NARROWOOP)
                    .encode();
        };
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
  CB->setOperand(
      U.getOperandNo() - 1,
      ConstantInt::get(Type::getInt64Ty(CB->getContext()), It->second));
  U.set(Narrow);
}
