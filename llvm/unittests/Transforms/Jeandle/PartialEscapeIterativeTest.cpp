//===- PartialEscapeIterativeTest.cpp - PEA fixpoint tests ----------------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "llvm/Transforms/Jeandle/PartialEscapeIterative.h"
#include "llvm/AsmParser/Parser.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/Module.h"
#include "llvm/Passes/PassBuilder.h"
#include "llvm/Support/SourceMgr.h"
#include "llvm/Support/raw_ostream.h"
#include "gtest/gtest.h"

using namespace llvm;

namespace {

static PreservedAnalyses
runPartialEscapeIterative(Function &F, unsigned MaxRounds = 0,
                          bool *TransformChanged = nullptr) {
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
  return PartialEscapeIterative(MaxRounds).run(F, FAM, TransformChanged);
}

static std::string printFunctionIR(const Function &F) {
  std::string IR;
  raw_string_ostream OS(IR);
  F.print(OS);
  return IR;
}

static bool hasCallTo(const Function &F, StringRef CalleeName) {
  for (const Instruction &I : instructions(F)) {
    auto *CB = dyn_cast<CallBase>(&I);
    if (CB && CB->getCalledFunction() &&
        CB->getCalledFunction()->getName() == CalleeName)
      return true;
  }
  return false;
}

TEST(PartialEscapeIterativeTest, ReportsCanonicalizationOnlyMutation) {
  LLVMContext Context;
  SMDiagnostic Error;
  std::unique_ptr<Module> M = parseAssemblyString(R"(
    define i32 @test(i32 %x) {
    entry:
      %dead = add i32 %x, 1
      ret i32 0
    }

    !java-method-compilation = !{}
  )",
                                                  Error, Context);
  ASSERT_TRUE(M);
  Function &F = *M->getFunction("test");
  const unsigned Before = F.getInstructionCount();

  // Seeded with true so the assertion observes an assignment, not the default.
  bool TransformChanged = true;
  PreservedAnalyses PA = runPartialEscapeIterative(F, 0, &TransformChanged);

  EXPECT_LT(F.getInstructionCount(), Before);
  // The IR change is canonicalization only: the return value reports it, the
  // transform-progress out-param does not.
  EXPECT_FALSE(PA.areAllPreserved());
  EXPECT_FALSE(TransformChanged);
}

// MaxRounds=1 runs exactly one analyze+transform+canonicalize round where the
// default cap runs two: round 1 cannot see through the constant-folded
// escape branch, and only the canonicalization between rounds removes it, so
// the allocation is virtualized in round 2. After a single capped round the
// dead escape arm is gone but the allocation remains.
TEST(PartialEscapeIterativeTest, MaxRoundsOneRunsASingleRound) {
  auto Parse = [](LLVMContext &Context) {
    SMDiagnostic Error;
    std::unique_ptr<Module> M = parseAssemblyString(R"(
      @G_zero = private unnamed_addr constant i32 0

      declare hotspotcc ptr addrspace(1) @jeandle.new_instance(ptr, i32, i1)
      declare void @sink(ptr addrspace(1))
      declare i32 @__gxx_personality_v0(...)

      define i32 @test_two_rounds()
          gc "hotspotgc" personality ptr @__gxx_personality_v0 {
      entry:
        %o = invoke hotspotcc ptr addrspace(1) @jeandle.new_instance(
                  ptr inttoptr (i64 12345 to ptr), i32 16, i1 false)
             to label %n unwind label %u
      n:
        %v = load i32, ptr @G_zero, align 4
        %c = icmp ne i32 %v, 0
        br i1 %c, label %escape, label %fast
      escape:
        call void @sink(ptr addrspace(1) %o)
        br label %fast
      fast:
        %slot = getelementptr inbounds i8, ptr addrspace(1) %o, i64 8
        store atomic i32 42, ptr addrspace(1) %slot unordered, align 4
        %val = load atomic i32, ptr addrspace(1) %slot unordered, align 4
        ret i32 %val
      u:
        %lp = landingpad i64 cleanup
        resume i64 %lp
      }

      !java-method-compilation = !{}
    )",
                                                Error, Context);
    return M;
  };

  LLVMContext OneRoundContext;
  std::unique_ptr<Module> OneRoundM = Parse(OneRoundContext);
  ASSERT_TRUE(OneRoundM);
  Function &OneRoundF = *OneRoundM->getFunction("test_two_rounds");

  runPartialEscapeIterative(OneRoundF, /*MaxRounds=*/1);

  // The round's canonicalization folded the escape branch away...
  EXPECT_FALSE(hasCallTo(OneRoundF, "sink"));
  for (const BasicBlock &BB : OneRoundF)
    EXPECT_FALSE(isa<BranchInst>(BB.getTerminator()) &&
                 cast<BranchInst>(BB.getTerminator())->isConditional());
  // ...but the allocation is only virtualized in the second round.
  EXPECT_TRUE(hasCallTo(OneRoundF, "jeandle.new_instance"));

  LLVMContext DefaultContext;
  std::unique_ptr<Module> DefaultM = Parse(DefaultContext);
  ASSERT_TRUE(DefaultM);
  Function &DefaultF = *DefaultM->getFunction("test_two_rounds");

  runPartialEscapeIterative(DefaultF);

  EXPECT_FALSE(hasCallTo(DefaultF, "sink"));
  EXPECT_FALSE(hasCallTo(DefaultF, "jeandle.new_instance"));
}

TEST(PartialEscapeIterativeTest,
     IgnoresIntermediateInvalidationWhenCanonicalIRIsUnchanged) {
  LLVMContext Context;
  SMDiagnostic Error;
  std::unique_ptr<Module> M = parseAssemblyString(R"(
    declare hotspotcc void @jeandle.safepoint_poll()
    declare i32 @__gxx_personality_v0(...)

    define i32 @test(i32 %limit)
        gc "hotspotgc" personality ptr @__gxx_personality_v0 {
    entry:
      %has.iteration = icmp sgt i32 %limit, 0
      br i1 %has.iteration, label %loop.preheader, label %exit

    loop.preheader:
      br label %loop

    exit.loopexit:
      br label %exit

    exit:
      %result = phi i32 [ 0, %entry ], [ %next, %exit.loopexit ]
      call hotspotcc void @jeandle.safepoint_poll()
          [ "deopt"(i32 0, i32 0, i64 99, i32 0, i64 65546,
                    i32 %result) ]
      ret i32 %result

    loop:
      %index = phi i32 [ %next, %loop ], [ 0, %loop.preheader ]
      %next = add nuw nsw i32 %index, 1
      call hotspotcc void @jeandle.safepoint_poll()
          [ "deopt"(i32 0, i32 0, i64 65546, i32 %next) ]
      %done = icmp eq i32 %next, %limit
      br i1 %done, label %exit.loopexit, label %loop
    }

    !java-method-compilation = !{}
  )",
                                                  Error, Context);
  ASSERT_TRUE(M);
  Function &F = *M->getFunction("test");
  runPartialEscapeIterative(F);
  const std::string Before = printFunctionIR(F);

  PreservedAnalyses PA = runPartialEscapeIterative(F);

  EXPECT_EQ(Before, printFunctionIR(F));
  EXPECT_TRUE(PA.areAllPreserved());
}

} // namespace
