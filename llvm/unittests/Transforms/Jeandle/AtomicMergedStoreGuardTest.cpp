//===- AtomicMergedStoreGuardTest.cpp - Atomic merged store guard tests ----===//
//
// Copyright (c) 2026, The Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "llvm/Jeandle/AtomicMergedStoreGuard.h"

#include "llvm/AsmParser/Parser.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/Module.h"
#include "llvm/Passes/PassBuilder.h"
#include "llvm/Support/SourceMgr.h"
#include "gtest/gtest.h"

using namespace llvm;

namespace {

std::unique_ptr<Module> parseModule(const char *IR, LLVMContext &Context) {
  SMDiagnostic Error;
  auto M = parseAssemblyString(IR, Error, Context);
  if (!M)
    Error.print("AtomicMergedStoreGuardTest", errs());
  return M;
}

void runGuard(Function &F) {
  PassBuilder PB;
  LoopAnalysisManager LAM;
  FunctionAnalysisManager FAM;
  CGSCCAnalysisManager CGAM;
  ModuleAnalysisManager MAM;
  PB.registerModuleAnalyses(MAM);
  PB.registerCGSCCAnalyses(CGAM);
  PB.registerFunctionAnalyses(FAM);
  PB.registerLoopAnalyses(LAM);
  PB.crossRegisterProxies(LAM, FAM, CGAM, MAM);

  FunctionPassManager FPM;
  FPM.addPass(AtomicMergedStoreGuardPass());
  FPM.run(F, FAM);
}

StoreInst *findStore(Module &M, StringRef FunctionName) {
  Function *F = M.getFunction(FunctionName);
  if (!F)
    return nullptr;
  for (Instruction &I : instructions(*F)) {
    if (auto *SI = dyn_cast<StoreInst>(&I))
      return SI;
  }
  return nullptr;
}

TEST(AtomicMergedStoreGuardTest, MarksMergedAtomicStoreVolatile) {
  LLVMContext Context;
  auto M = parseModule(R"(
    define void @test(ptr %p, i32 %low, i32 %high) {
      %low64 = zext i32 %low to i64
      %high64 = zext i32 %high to i64
      %shifted = shl i64 %high64, 32
      %merged = or i64 %low64, %shifted
      store atomic i64 %merged, ptr %p release, align 8
      ret void
    }
  )", Context);
  ASSERT_TRUE(M);

  auto *SI = findStore(*M, "test");
  ASSERT_TRUE(SI);
  ASSERT_TRUE(SI->isAtomic());
  ASSERT_FALSE(SI->isVolatile());

  runGuard(*M->getFunction("test"));

  EXPECT_TRUE(SI->isAtomic());
  EXPECT_TRUE(SI->isVolatile());
  EXPECT_EQ(SI->getOrdering(), AtomicOrdering::Release);
  EXPECT_EQ(SI->getAlign(), Align(8));
}

TEST(AtomicMergedStoreGuardTest, KeepsPlainMergedStoreUnchanged) {
  LLVMContext Context;
  auto M = parseModule(R"(
    define void @test(ptr %p, i32 %low, i32 %high) {
      %low64 = zext i32 %low to i64
      %high64 = zext i32 %high to i64
      %shifted = shl i64 %high64, 32
      %merged = or i64 %low64, %shifted
      store i64 %merged, ptr %p, align 8
      ret void
    }
  )", Context);
  ASSERT_TRUE(M);

  auto *SI = findStore(*M, "test");
  ASSERT_TRUE(SI);
  ASSERT_FALSE(SI->isAtomic());
  ASSERT_FALSE(SI->isVolatile());

  runGuard(*M->getFunction("test"));

  EXPECT_FALSE(SI->isAtomic());
  EXPECT_FALSE(SI->isVolatile());
}

TEST(AtomicMergedStoreGuardTest, KeepsDirectAtomicStoreUnchanged) {
  LLVMContext Context;
  auto M = parseModule(R"(
    define void @test(ptr %p, i64 %value) {
      store atomic i64 %value, ptr %p release, align 8
      ret void
    }
  )", Context);
  ASSERT_TRUE(M);

  auto *SI = findStore(*M, "test");
  ASSERT_TRUE(SI);
  ASSERT_TRUE(SI->isAtomic());
  ASSERT_FALSE(SI->isVolatile());

  runGuard(*M->getFunction("test"));

  EXPECT_TRUE(SI->isAtomic());
  EXPECT_FALSE(SI->isVolatile());
}

} // namespace
