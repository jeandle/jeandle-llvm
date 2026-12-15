//===- JavaOperationDeletion.cpp - Erase lowered JavaOps ------------------===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "llvm/Transforms/Jeandle/JavaOperationDeletion.h"
#include "llvm/ADT/DenseMap.h"
#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/Jeandle/JeandleUtils.h"
#include "llvm/Transforms/Utils/ModuleUtils.h"

using namespace llvm;

void JavaOperationDeletion::printPipeline(
    raw_ostream &OS, function_ref<StringRef(StringRef)> MapClassName2PassName) {
  PassInfoMixin::printPipeline(OS, MapClassName2PassName);
  switch (S) {
  case BeforeInline:
    OS << "<before-inline>";
    break;
  case AfterInline:
    OS << "<after-inline>";
    break;
  case BeforeO3:
    OS << "<before-o3>";
    break;
  case Final:
    break;
  }
}

static bool mayParseInlinee(Module &M) {
  Function *Root = jeandle::getRootJavaMethodFunction(M);
  if (!Root)
    return false;
  for (Instruction &I : instructions(Root)) {
    auto *CB = dyn_cast<CallBase>(&I);
    if (!CB)
      continue;
    Function *F = CB->getCalledFunction();
    if (!F || jeandle::isJeandleJavaMethod(*F) ||
        CB->hasFnAttr(jeandle::Attribute::MhIntrinsicName) ||
        CB->hasFnAttr(jeandle::Attribute::Bytecode) ||
        CB->hasFnAttr(jeandle::Attribute::MonomorphicTarget))
      return true;
  }
  return false;
}

// Barrier insertion is the last pass to look these templates up by name.
// After it runs, keep only the barriers reachable through real IR uses.
// Oop encode/decode still need their roots for expansion after O3.
static bool isBarrierTemplate(const Function &F) {
  StringRef Name = F.getName();
  return Name == "jeandle.pre_barrier" || Name == "jeandle.post_barrier" ||
         Name == "jeandle.pre_barrier_loaded" ||
         Name == "jeandle.card_table_barrier" ||
         Name == "jeandle.g1_pre_barrier" ||
         Name == "jeandle.g1_pre_barrier_loaded" ||
         Name == "jeandle.g1_pre_barrier_loaded_narrow" ||
         Name == "jeandle.g1_post_barrier";
}

PreservedAnalyses JavaOperationDeletion::run(Module &M,
                                             ModuleAnalysisManager &MAM) {
  // Parsing or replaying a new inlinee resolves template operations by name.
  bool KeepParserEntries = S == BeforeInline && mayParseInlinee(M);

  SmallPtrSet<Function *, 32> Candidates;
  SmallPtrSet<Function *, 32> Unpin;
  for (Function &F : M) {
    auto Attr = F.getFnAttribute(jeandle::Attribute::LowerPhase);
    unsigned Phase;
    if ((KeepParserEntries && !F.hasFnAttribute("jeandle.template-helper")) ||
        F.isDeclaration() || !Attr.isStringAttribute() ||
        Attr.getValueAsString().getAsInteger(10, Phase))
      continue;
    if (S == Final || Phase <= (S == BeforeO3 ? 1u : 0u)) {
      Candidates.insert(&F);
      Unpin.insert(&F);
    } else if (F.hasLocalLinkage()) {
      // High-tier passes can synthesize calls to exported templates. A
      // private entry point needed by name must be rooted in llvm.used.
      Candidates.insert(&F);
      if (S == BeforeO3 && Phase == 9 && isBarrierTemplate(F))
        Unpin.insert(&F);
    }
  }

  bool Changed = false;
  SmallVector<GlobalValue *> Used;
  collectUsedGlobalVariables(M, Used, false);
  collectUsedGlobalVariables(M, Used, true);
  if (any_of(Used, [&](GlobalValue *GV) {
        return Unpin.contains(dyn_cast<Function>(GV));
      })) {
    removeFromUsedLists(
        M, [&](Constant *C) { return Unpin.contains(dyn_cast<Function>(C)); });
    Changed = true;
  }

  // Mark callers outside the candidate set as roots. Propagate over template
  // calls before erasing, including chains in arbitrary definition order.
  DenseMap<Function *, SmallVector<Function *, 4>> Dependencies;
  SmallVector<Function *, 32> Live;
  for (Function *F : Candidates) {
    bool HasRoot = false;
    for (User *U : F->users()) {
      auto *I = dyn_cast<Instruction>(U);
      if (I && Candidates.contains(I->getFunction()))
        Dependencies[I->getFunction()].push_back(F);
      else if (auto *C = dyn_cast<Constant>(U))
        HasRoot |= isa<GlobalValue>(C) || C->isConstantUsed();
      else
        HasRoot = true;
    }
    if (HasRoot)
      Live.push_back(F);
  }
  while (!Live.empty()) {
    Function *F = Live.pop_back_val();
    if (Candidates.erase(F))
      append_range(Live, Dependencies[F]);
  }
  if (!Candidates.empty()) {
    auto &FAM =
        MAM.getResult<FunctionAnalysisManagerModuleProxy>(M).getManager();
    for (Function *F : Candidates) {
      FAM.clear(*F, F->getName());
      F->dropAllReferences();
    }
    for (Function *F : Candidates) {
      F->removeDeadConstantUsers();
      F->eraseFromParent();
    }
    Changed = true;
  }
  if (!Changed)
    return PreservedAnalyses::all();
  PreservedAnalyses PA;
  PA.preserve<FunctionAnalysisManagerModuleProxy>();
  // Erasing callers and llvm.used entries can change a surviving function's
  // use count. Its blocks and edges remain intact.
  PA.preserveSet<CFGAnalyses>();
  return PA;
}
