//===- CheckReadiness.cpp - Loop check diagnostics
//-------------------------===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "llvm/Transforms/Jeandle/CheckReadiness.h"
#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/Analysis/AssumptionCache.h"
#include "llvm/Analysis/Jeandle/PartialEscapeUtils.h"
#include "llvm/Analysis/LoopInfo.h"
#include "llvm/Analysis/OptimizationRemarkEmitter.h"
#include "llvm/Analysis/ScalarEvolution.h"
#include "llvm/Analysis/ScalarEvolutionExpressions.h"
#include "llvm/Analysis/ValueTracking.h"
#include "llvm/IR/Dominators.h"
#include "llvm/IR/GlobalVariable.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/IntrinsicInst.h"
#include "llvm/IR/Jeandle/MemoryBarrier.h"
#include "llvm/IR/Jeandle/Metadata.h"
#include "llvm/IR/Operator.h"
#include "llvm/IR/PatternMatch.h"
#include "llvm/Support/CommandLine.h"
#include "llvm/Support/Debug.h"
#include "llvm/Transforms/Jeandle/CheckFacts.h"
#include "llvm/Transforms/Jeandle/CheckOptimization.h"
#include "llvm/Transforms/Jeandle/SafepointUtils.h"

using namespace llvm;

#define DEBUG_TYPE "jeandle-check-readiness"

static cl::opt<bool> EnableCheckReadiness(
    "jeandle-check-readiness", cl::init(false), cl::Hidden,
    cl::desc("Report read-only final loop structure and check elimination"));

namespace {
constexpr StringLiteral AccessMD = "jeandle.array.access";
constexpr StringLiteral LengthMD = "jeandle.array.length";
constexpr StringLiteral ProvenanceMD = "jeandle.check.provenance";

struct Verdict {
  StringRef State, Reason;
};

bool hasOrigin(const Instruction &I, StringRef Kind) {
  MDNode *MD = I.getMetadata(Kind);
  return MD && MD->getNumOperands() == 1 &&
         mdconst::dyn_extract<ConstantInt>(MD->getOperand(0));
}

Value *memoryPointer(Instruction &I) {
  if (auto *LI = dyn_cast<LoadInst>(&I))
    return LI->getPointerOperand();
  if (auto *SI = dyn_cast<StoreInst>(&I))
    return SI->getPointerOperand();
  if (auto *RMW = dyn_cast<AtomicRMWInst>(&I))
    return RMW->getPointerOperand();
  if (auto *CX = dyn_cast<AtomicCmpXchgInst>(&I))
    return CX->getPointerOperand();
  return nullptr;
}

// Memory intrinsics have address, mask and width conventions that the scalar
// access proof does not model. Inaccessible memory has no heap addresses to
// audit, while intrinsics touching other memory require a separate proof.
bool unmodeledMemoryIntrinsic(Instruction &I) {
  auto *II = dyn_cast<IntrinsicInst>(&I);
  return II && II->mayReadOrWriteMemory() &&
         !II->onlyAccessesInaccessibleMemory();
}

struct PollTest {
  const LoadInst *Word = nullptr;
  bool Serviced = false;
};

PollTest matchPollBranch(const BasicBlock &BB, const BranchInst *Br) {
  using namespace PatternMatch;
  if (!Br || !Br->isConditional())
    return {};
  Value *Bits = Br->getCondition();
  ConstantInt *Mask = nullptr;
  unsigned Slow = 0;
  if (auto *Cmp = dyn_cast<ICmpInst>(Bits)) {
    if (!Cmp->isEquality() || !match(Cmp->getOperand(1), m_Zero()) ||
        !match(Cmp->getOperand(0), m_And(m_Value(Bits), m_ConstantInt(Mask))))
      return {};
    Slow = Cmp->getPredicate() == ICmpInst::ICMP_EQ;
  } else if (!match(Bits, m_Trunc(m_Value(Bits)))) {
    return {};
  }
  auto *Load = dyn_cast<LoadInst>(Bits);
  if (!Load || Load->getParent() != &BB || !Load->isVolatile() ||
      Load->getPointerAddressSpace() != jeandle::TLSAddrSpace ||
      !Load->getType()->isIntegerTy(
          Load->getDataLayout().getPointerSizeInBits()))
    return {};

  // Only a TLS test leading to a handler identifies a candidate poll word.
  // HotSpot services requests when the low bit is set.
  PollTest Test;
  for (unsigned Edge : {Slow, 1 - Slow}) {
    for (const Instruction &I : *Br->getSuccessor(Edge)) {
      auto *CB = dyn_cast<CallBase>(&I);
      if (!CB || !CB->getCalledFunction() ||
          CB->getCalledFunction()->getName() != "safepoint_handler")
        continue;
      Test.Word = Load;
      if (Edge == Slow && (!Mask || Mask->isOne()) &&
          jeandle::isGuaranteedSafepointCall(I))
        return {Load, true};
    }
  }
  return Test;
}

const LoadInst *loweredPoll(const BasicBlock &BB, unsigned &UnknownPollWords) {
  auto *Br = dyn_cast<BranchInst>(BB.getTerminator());
  if (!Br || !Br->isConditional())
    return nullptr;
  if (PollTest Test = matchPollBranch(BB, Br); Test.Word) {
    UnknownPollWords += !Test.Serviced;
    return Test.Serviced ? Test.Word : nullptr;
  }

  // A backedge and a return may test the same load in different blocks to
  // preserve separate deopt states. Both arms must service that very load.
  auto MatchArm = [&](const BasicBlock *Arm) -> PollTest {
    if (Arm->getSinglePredecessor() != &BB || Arm->size() != 1)
      return {};
    return matchPollBranch(BB, dyn_cast<BranchInst>(Arm->getTerminator()));
  };
  PollTest Left = MatchArm(Br->getSuccessor(0));
  PollTest Right = MatchArm(Br->getSuccessor(1));
  if (Left.Serviced && Right.Serviced && Left.Word == Right.Word)
    return Left.Word;
  UnknownPollWords += Left.Word != nullptr;
  UnknownPollWords += Right.Word && Right.Word != Left.Word;
  return nullptr;
}

bool isAtomic(Instruction &I) {
  if (auto *LI = dyn_cast<LoadInst>(&I))
    return LI->isAtomic();
  if (auto *SI = dyn_cast<StoreInst>(&I))
    return SI->isAtomic();
  return isa<AtomicRMWInst, AtomicCmpXchgInst>(I);
}

// The address and receiver are read from current IR, rather than stored SSA
// references in metadata. Identity wrappers are accepted only by CheckFacts.
Value *receiver(Value *Pointer, Instruction *Point, DominatorTree &DT,
                AssumptionCache &AC) {
  return jeandle::checkArrayIdentity(getUnderlyingObject(Pointer), Point, DT,
                                     AC);
}

struct LengthSource {
  Value *Length, *Receiver;
  Instruction *Read;
};

SmallVector<LengthSource, 8> collectLengths(Function &F, DominatorTree &DT,
                                            AssumptionCache &AC) {
  SmallVector<LengthSource, 8> Result;
  for (Instruction &I : instructions(F)) {
    if (auto *LI = dyn_cast<LoadInst>(&I)) {
      if (hasOrigin(I, LengthMD) && LI->getType()->isIntegerTy(32) &&
          !LI->isVolatile() && LI->isUnordered())
        Result.push_back(
            {LI, receiver(LI->getPointerOperand(), LI, DT, AC), LI});
    } else if (auto *CB = dyn_cast<CallBase>(&I)) {
      Function *Callee = CB->getCalledFunction();
      if (Callee && Callee->getName() == "jeandle.arraylength" &&
          CB->arg_size() == 1 && CB->getType()->isIntegerTy(32))
        Result.push_back(
            {CB, jeandle::checkArrayIdentity(CB->getArgOperand(0), CB, DT, AC),
             CB});
    }
    if (Result.size() == 128)
      break;
  }
  return Result;
}

std::optional<bool> dependsOn(Value *V, Value *Source) {
  SmallVector<Value *, 16> Pending{V};
  SmallPtrSet<Value *, 32> Seen;
  unsigned Budget = 128;
  while (!Pending.empty()) {
    if (!Budget--)
      return std::nullopt;
    Value *Current = Pending.pop_back_val();
    if (Current == Source)
      return true;
    if (!Seen.insert(Current).second)
      continue;
    if (auto *I = dyn_cast<Instruction>(Current)) {
      // A PHI denotes the iteration value, not all prior dynamic conditions.
      if (!isa<PHINode>(I))
        append_range(Pending, I->operand_values());
    }
  }
  return false;
}

bool affine(Value *V, Loop &L, ScalarEvolution &SE) {
  if (!SE.isSCEVable(V->getType()))
    return false;
  const SCEV *S = SE.getSCEV(V);
  if (SE.isLoopInvariant(S, &L))
    return true;
  auto *AR = dyn_cast<SCEVAddRecExpr>(S);
  return AR && AR->getLoop() == &L && AR->isAffine() &&
         SE.isLoopInvariant(AR->getStart(), &L) &&
         SE.isLoopInvariant(AR->getStepRecurrence(SE), &L);
}

Verdict structural(Loop &L, ScalarEvolution &SE) {
  BasicBlock *Latch = L.getLoopLatch();
  if (!Latch)
    return {"Unknown", "no-unique-latch"};
  SmallVector<BasicBlock *, 4> Exiting;
  L.getExitingBlocks(Exiting);
  if (Exiting.size() != 1 || Exiting.front() != Latch)
    return {"Fail", "non-latch-exit"};
  for (BasicBlock *BB : L.blocks())
    for (Instruction &I : *BB) {
      if (auto *CB = dyn_cast<CallBase>(&I))
        if (CB->getIntrinsicID() == Intrinsic::experimental_deoptimize ||
            CB->mayThrow() || CB->doesNotReturn())
          return {"Fail", "throwing-or-deopt-call"};
      if (unmodeledMemoryIntrinsic(I))
        return {"Unknown", "unmodeled-memory-intrinsic"};
      if (Value *P = memoryPointer(I)) {
        if (!L.isLoopInvariant(getUnderlyingObject(P)) || !affine(P, L, SE))
          return {"Fail", "non-affine-memory-address"};
      }
    }
  return {"Pass", "single-latch-affine"};
}

// The frontend's typed element GEP uses a single native-width index over an
// invariant byte-offset header GEP. Flattened byte addresses require separate
// layout and scaling evidence, so they remain unknown.
Value *accessIndex(Instruction &I, Loop &L, const DataLayout &DL) {
  auto *GEP = dyn_cast<GEPOperator>(memoryPointer(I));
  if (!GEP || GEP->getNumIndices() != 1 ||
      !GEP->getSourceElementType()->isSized() ||
      GEP->getSourceElementType()->isVectorTy() ||
      !L.isLoopInvariant(GEP->getPointerOperand()) ||
      DL.getTypeAllocSize(GEP->getSourceElementType()).isScalable())
    return nullptr;
  Type *AccessType = nullptr;
  if (auto *LI = dyn_cast<LoadInst>(&I))
    AccessType = LI->getType();
  else if (auto *SI = dyn_cast<StoreInst>(&I))
    AccessType = SI->getValueOperand()->getType();
  if (!AccessType || AccessType->isVectorTy() ||
      DL.getTypeStoreSize(AccessType) !=
          DL.getTypeAllocSize(GEP->getSourceElementType()))
    return nullptr;
  Value *Index = GEP->getOperand(1);
  if (auto *Cast = dyn_cast<CastInst>(Index))
    if ((Cast->getOpcode() == Instruction::ZExt ||
         Cast->getOpcode() == Instruction::SExt) &&
        Cast->getSrcTy()->isIntegerTy(32))
      Index = Cast->getOperand(0);
  return Index->getType()->isIntegerTy(32) || Index->getType()->isIntegerTy(64)
             ? Index
             : nullptr;
}

// A header PHI's backedge input has already been consumed by the latch branch
// on every visit to the access. Poison in that input would make the earlier
// branch undefined, even when arithmetic on that input carries nowrap flags.
bool definedIndex(Value *Index, Instruction &Point, Loop &L, DominatorTree &DT,
                  AssumptionCache &AC) {
  if (jeandle::isCheckValueDefined(Index, &AC, &Point, &DT))
    return true;
  auto *PN = dyn_cast<PHINode>(Index);
  BasicBlock *Latch = L.getLoopLatch();
  BasicBlock *Preheader = L.getLoopPredecessor();
  if (!PN || PN->getParent() != L.getHeader() ||
      PN->getNumIncomingValues() != 2 || !Latch || !Preheader)
    return false;
  int Entry = PN->getBasicBlockIndex(Preheader);
  int Backedge = PN->getBasicBlockIndex(Latch);
  if (Entry < 0 || Backedge < 0 ||
      !jeandle::isCheckValueDefined(PN->getIncomingValue(Entry), &AC,
                                    Preheader->getTerminator(), &DT))
    return false;
  auto *BI = dyn_cast<BranchInst>(Latch->getTerminator());
  auto *Cmp = BI && BI->isConditional() ? dyn_cast<ICmpInst>(BI->getCondition())
                                        : nullptr;
  Value *Incoming = PN->getIncomingValue(Backedge);
  return Cmp &&
         (Cmp->getOperand(0) == Incoming || Cmp->getOperand(1) == Incoming);
}

bool guardedInductionRange(Value *Index, Value *Bound, Loop &L,
                           ScalarEvolution &SE) {
  auto *AR = dyn_cast<SCEVAddRecExpr>(SE.getSCEV(Index));
  auto *BI = dyn_cast<BranchInst>(L.getLoopLatch()->getTerminator());
  auto *Cmp = BI && BI->isConditional() ? dyn_cast<ICmpInst>(BI->getCondition())
                                        : nullptr;
  if (!AR || AR->getLoop() != &L || !Cmp)
    return false;
  auto Predicate = Cmp->getPredicate();
  if (BI->getSuccessor(0) != L.getHeader())
    Predicate = Cmp->getInversePredicate();
  const SCEV *Left = SE.getSCEV(Cmp->getOperand(0));
  const SCEV *Right = SE.getSCEV(Cmp->getOperand(1));
  if (Predicate == ICmpInst::ICMP_UGT) {
    std::swap(Left, Right);
    Predicate = ICmpInst::ICMP_ULT;
  }
  const SCEV *BoundS = SE.getSCEV(Bound);
  return Predicate == ICmpInst::ICMP_ULT && Right == BoundS &&
         Left == AR->getPostIncExpr(SE) &&
         SE.isLoopEntryGuardedByCond(&L, ICmpInst::ICMP_ULT, AR->getStart(),
                                     BoundS);
}

bool matchingDataBase(Instruction &I, const LengthSource &Source,
                      DominatorTree &DT, AssumptionCache &AC) {
  auto *GEP = dyn_cast<GEPOperator>(memoryPointer(I));
  auto *Length = dyn_cast<LoadInst>(Source.Read);
  if (!GEP || !Length)
    return false;
  const DataLayout &DL = I.getDataLayout();
  int64_t DataOffset = 0, LengthOffset = 0;
  Value *DataBase = GetPointerBaseWithConstantOffset(GEP->getPointerOperand(),
                                                     DataOffset, DL);
  Value *LengthBase = GetPointerBaseWithConstantOffset(
      Length->getPointerOperand(), LengthOffset, DL);
  // arrayOopDesc::header_size_in_bytes rounds the length field's end to
  // HeapWordSize. Additional layout padding is not reconstructed here.
  if (LengthOffset < 0 || LengthOffset > 256)
    return false;
  uint64_t HeaderSize =
      alignTo(uint64_t(LengthOffset + 4), DL.getPointerSize());
  return DataOffset >= 0 && uint64_t(DataOffset) == HeaderSize &&
         jeandle::checkArrayIdentity(DataBase, &I, DT, AC) ==
             jeandle::checkArrayIdentity(LengthBase, &I, DT, AC);
}

// CFG cleanup may split the failure edge and sink computations used by the
// deopt state onto it. Such an exit can still check the next iteration even
// when the current access is proven safe. Stop at intervening Java effects.
bool mayRecoverCheck(const BasicBlock *Exit) {
  unsigned Budget = 128;
  while (Exit) {
    auto *Deopt = Exit->getTerminatingDeoptimizeCall();
    for (const Instruction &I : *Exit) {
      if (!Budget-- || &I == Deopt)
        return true;
      if (I.mayHaveSideEffects() || I.mayReadOrWriteMemory())
        return false;
    }
    Exit = Exit->getSingleSuccessor();
  }
  return false;
}

Verdict elimination(Loop &L, ArrayRef<LengthSource> Lengths, DominatorTree &DT,
                    AssumptionCache &AC, LoopInfo &LI, ScalarEvolution &SE) {
  auto *Latch = L.getLoopLatch();
  auto *BI = Latch ? dyn_cast<BranchInst>(Latch->getTerminator()) : nullptr;
  Value *Condition = BI && BI->isConditional() ? BI->getCondition() : nullptr;
  if (Condition && isJavaCheckBranch(*BI))
    return {"Fail", isa<ICmpInst>(Condition) ? "in-loop-check"
                                             : "latch-check-conjunction"};
  // Rebuilding the latch can lose either marker. A lone marker may be
  // stale, but proving the current access safe does not rule out a check
  // on the next iteration.
  if (Condition && !isa<Constant>(Condition) &&
      (BI->getMetadata(jeandle::Metadata::RangeCheck) ||
       BI->getMetadata(jeandle::Metadata::NullCheck)))
    return {"Unknown", "check-provenance-unknown"};
  if (auto *Cmp = dyn_cast_or_null<ICmpInst>(Condition))
    if (Cmp->getMetadata(jeandle::Metadata::RangeCheck) ||
        Cmp->getMetadata(jeandle::Metadata::NullCheck))
      return {"Unknown", "check-provenance-unknown"};
  // Length-dependent control can be either a Java business condition or a
  // surviving check. A dependency alone does not identify an exception edge.
  if (Condition && !isa<ICmpInst>(Condition))
    for (const LengthSource &Source : Lengths) {
      auto Depends = dependsOn(Condition, Source.Length);
      if (!Depends)
        return {"Unknown", "analysis-budget"};
      if (*Depends)
        return {"Unknown", "latch-dependency-unknown"};
    }

  // An outer comparison can hide another comparison through a select or
  // other in-loop expression. Outside-loop bounds and a direct length
  // operand do not add a per-iteration comparison of their own.
  if (auto *Cmp = dyn_cast_or_null<ICmpInst>(Condition))
    for (Value *Operand : Cmp->operand_values()) {
      auto *I = dyn_cast<Instruction>(Operand);
      if (!I || !L.contains(I) || isa<PHINode>(I))
        continue;
      for (const LengthSource &Source : Lengths) {
        if (Operand == Source.Length)
          continue;
        auto Depends = dependsOn(Operand, Source.Length);
        if (!Depends)
          return {"Unknown", "analysis-budget"};
        if (*Depends)
          return {"Unknown", "latch-dependency-unknown"};
      }
    }

  unsigned Accesses = 0;
  bool MissingOrigin = false, UnknownRange = false;
  for (BasicBlock *BB : L.blocks()) {
    auto *Branch = dyn_cast<BranchInst>(BB->getTerminator());
    if (Branch && Branch->isConditional() && BB != Latch &&
        isJavaCheckBranch(*Branch))
      return {"Fail", "in-loop-check"};
    if (Branch && Branch->isConditional() &&
        !isa<Constant>(Branch->getCondition()))
      for (BasicBlock *Succ : successors(BB))
        if (!L.contains(Succ) && mayRecoverCheck(Succ))
          return {"Unknown", "check-provenance-unknown"};
    if (Branch && Branch->isConditional() && BB != Latch && L.isLoopExiting(BB))
      for (const LengthSource &Source : Lengths) {
        auto Depends = dependsOn(Branch->getCondition(), Source.Length);
        if (!Depends)
          return {"Unknown", "analysis-budget"};
        if (*Depends)
          return {"Unknown", "check-provenance-unknown"};
      }
    for (Instruction &I : *BB) {
      if (unmodeledMemoryIntrinsic(I))
        return {"Unknown", "unmodeled-memory-intrinsic"};
      for (const LengthSource &Source : Lengths)
        if (&I == Source.Read)
          return {"Fail", "in-loop-length"};
      Value *Pointer = memoryPointer(I);
      if (!Pointer)
        continue;
      Value *Base = getUnderlyingObject(Pointer);
      bool NonHeapStorage = isa<AllocaInst>(Base) ||
                            (isa<GlobalVariable>(Base) &&
                             Base->getType()->getPointerAddressSpace() == 0);
      if (NonHeapStorage && !I.getMetadata(AccessMD))
        continue;
      if (!hasOrigin(I, AccessMD)) {
        MissingOrigin = true;
        continue;
      }
      ++Accesses;
      Value *Index = accessIndex(I, L, I.getDataLayout());
      Value *Object = receiver(memoryPointer(I), &I, DT, AC);
      if (!Index || !jeandle::knownDefinedNonNull(Object, &I, DT, AC, LI)) {
        UnknownRange = true;
        continue;
      }
      bool Proven = false;
      for (const LengthSource &Source : Lengths) {
        if (Source.Receiver != Object || !DT.dominates(Source.Read, &I) ||
            !L.isLoopInvariant(Source.Length) ||
            !SE.isKnownNonNegative(SE.getSCEV(Source.Length)) ||
            !matchingDataBase(I, Source, DT, AC))
          continue;
        // CheckFacts handles native-width expressions and dominance facts;
        // SCEV can additionally prove the induction over current loop edges.
        if (Index->getType() == Source.Length->getType())
          Proven |= bool(jeandle::proveUnsignedLessThan(Index, Source.Length,
                                                        &I, DT, AC, &SE));
        bool Defined =
            definedIndex(Index, I, L, DT, AC) &&
            jeandle::isCheckValueDefined(Source.Length, &AC, &I, &DT);
        if (!Proven && Defined) {
          const SCEV *IndexS = SE.getSCEV(Index);
          // IndVars may have widened the IV. Compare in the access domain;
          // truncating the index would hide out-of-range high bits.
          const SCEV *LengthS = SE.getSCEV(Source.Length);
          if (Index->getType() != Source.Length->getType())
            LengthS = SE.getZeroExtendExpr(LengthS, Index->getType());
          Proven =
              SE.isKnownPredicateAt(ICmpInst::ICMP_ULT, IndexS, LengthS, &I) ||
              SE.isKnownViaInduction(ICmpInst::ICMP_ULT, IndexS, LengthS);
          // SCEV need not combine a latch's strict bound and an outside
          // minimum in a single query. Prove those two current relations
          // separately; neither is taken from the source inventory.
          if (!Proven)
            if (auto *Cmp = dyn_cast_or_null<ICmpInst>(Condition))
              for (Value *Bound : Cmp->operand_values())
                if (Bound->getType() == Index->getType() &&
                    L.isLoopInvariant(Bound)) {
                  const SCEV *BoundS = SE.getSCEV(Bound);
                  bool BoundDefined =
                      jeandle::isCheckValueDefined(Bound, &AC, &I, &DT);
                  bool Bounded =
                      SE.isKnownPredicate(ICmpInst::ICMP_ULE, BoundS, LengthS);
                  if (auto *Min = dyn_cast<IntrinsicInst>(Bound))
                    if (Min->getIntrinsicID() == Intrinsic::umin &&
                        (Min->getArgOperand(0) == Source.Length ||
                         Min->getArgOperand(1) == Source.Length) &&
                        llvm::all_of(Min->args(), [&](const Use &Argument) {
                          return jeandle::isCheckValueDefined(Argument.get(),
                                                              &AC, &I, &DT);
                        })) {
                      BoundDefined = true;
                      Bounded = true;
                    }
                  Proven |= BoundDefined && Bounded &&
                            (SE.isKnownPredicateAt(ICmpInst::ICMP_ULT, IndexS,
                                                   BoundS, &I) ||
                             guardedInductionRange(Index, Bound, L, SE));
                }
        }
        LLVM_DEBUG(dbgs() << "readiness current index " << *Index << " length "
                          << *Source.Length << " defined=" << Defined
                          << " proven=" << Proven << "\n");
      }
      UnknownRange |= !Proven;
    }
  }
  if (!Accesses || MissingOrigin)
    return {"Unknown", "check-provenance-unknown"};
  if (UnknownRange)
    return {"Unknown", "access-range-unknown"};
  if (!Condition || !isa<ICmpInst>(Condition))
    return {"Unknown", "latch-condition-unknown"};
  return {"Pass", "current-access-proofs"};
}
} // namespace

namespace {
MDNode *checkSnapshot(Function &F) {
  LLVMContext &C = F.getContext();
  SmallVector<Metadata *, 16> Sources;
  unsigned Budget = 256;
  for (Instruction &I : instructions(F)) {
    auto *CB = dyn_cast<CallBase>(&I);
    bool IsLength = CB && CB->getCalledFunction() &&
                    CB->getCalledFunction()->getName() == "jeandle.arraylength";
    if (!isa<ICmpInst>(I) && !I.getMetadata(AccessMD) &&
        !I.getMetadata(LengthMD) && !IsLength &&
        !(CB && CB->getIntrinsicID() == Intrinsic::experimental_deoptimize))
      continue;
    if (!Budget--) {
      Sources.push_back(MDString::get(C, "incomplete-inventory"));
      break;
    }
    SmallVector<Metadata *, 8> Entry;
    StringRef Kind = I.getMetadata(AccessMD)               ? "array-access"
                     : I.getMetadata(LengthMD) || IsLength ? "array-length"
                     : isa<ICmpInst>(I)                    ? "comparison"
                                                           : "deopt";
    Entry.push_back(MDString::get(C, Kind));
    Entry.push_back(MDString::get(C, "unproven-snapshot"));
    Entry.push_back(MDString::get(C, I.getParent()->getName()));
    std::string Text;
    raw_string_ostream OS(Text);
    I.print(OS);
    Entry.push_back(MDString::get(C, Text));
    for (StringRef Kind : {StringRef(AccessMD), StringRef(LengthMD)})
      if (MDNode *Origin = I.getMetadata(Kind))
        Entry.push_back(MDNode::get(C, {MDString::get(C, Kind), Origin}));
    if (CB && (CB->getIntrinsicID() == Intrinsic::experimental_deoptimize ||
               CB->getOperandBundle(LLVMContext::OB_deopt))) {
      auto Parsed = jeandle::pea::parseDeoptBundle(*CB);
      if (Parsed.Bundle)
        for (const auto &Scope : Parsed.Bundle->Scopes) {
          Metadata *Method =
              Scope.Method
                  ? ConstantAsMetadata::get(ConstantInt::get(
                        Type::getInt64Ty(C), Scope.Method->Method))
                  : static_cast<Metadata *>(MDString::get(C, F.getName()));
          Entry.push_back(
              MDNode::get(C, {Method, ConstantAsMetadata::get(ConstantInt::get(
                                          Type::getInt32Ty(C), Scope.BCI))}));
        }
      else
        Entry.push_back(MDString::get(C, "recovery-origin-unknown"));
    }
    Sources.push_back(MDNode::get(C, Entry));
  }
  // Text preserves the original operands and location for human audit; it is
  // deliberately not read by the final proof, because transforms can replace
  // or clone every SSA name and move the corresponding recovery point.
  return MDNode::get(C, Sources);
}
} // namespace

void llvm::recordCheckProvenance(Function &F) {
  if (EnableCheckReadiness && !F.getMetadata(ProvenanceMD))
    F.setMetadata(ProvenanceMD, checkSnapshot(F));
}

void llvm::recordCheckOutcomes(Function &F) {
  if (EnableCheckReadiness)
    F.setMetadata("jeandle.check.outcomes", checkSnapshot(F));
}

PreservedAnalyses CheckReadiness::run(Function &F,
                                      FunctionAnalysisManager &FAM) {
  if (!EnableCheckReadiness || F.isDeclaration())
    return PreservedAnalyses::all();
  auto &ORE = FAM.getResult<OptimizationRemarkEmitterAnalysis>(F);
  auto &LI = FAM.getResult<LoopAnalysis>(F);
  auto &DT = FAM.getResult<DominatorTreeAnalysis>(F);
  auto &AC = FAM.getResult<AssumptionAnalysis>(F);
  auto &SE = FAM.getResult<ScalarEvolutionAnalysis>(F);
  auto Lengths = collectLengths(F, DT, AC);
  unsigned Visited = 0;
  for (Loop *L : LI.getLoopsInPreorder()) {
    Verdict Structure{"Unknown", "analysis-budget"};
    Verdict Checks{"Unknown", "analysis-budget"};
    if (++Visited <= 128 && F.getInstructionCount() <= 10000) {
      Structure = structural(*L, SE);
      Checks = elimination(*L, Lengths, DT, AC, LI, SE);
      if (Checks.State == "Pass") {
        for (StringRef Kind :
             {StringRef(ProvenanceMD), StringRef("jeandle.check.outcomes")})
          if (MDNode *Inventory = F.getMetadata(Kind))
            for (const MDOperand &Operand : Inventory->operands()) {
              auto Incomplete = [](Metadata *MD) {
                auto *Text = dyn_cast_or_null<MDString>(MD);
                return Text && (Text->getString() == "incomplete-inventory" ||
                                Text->getString() == "recovery-origin-unknown");
              };
              if (Incomplete(Operand))
                Checks = {"Unknown", "check-provenance-unknown"};
              if (auto *Entry = dyn_cast_or_null<MDNode>(Operand))
                for (const MDOperand &Cell : Entry->operands())
                  if (Incomplete(Cell))
                    Checks = {"Unknown", "check-provenance-unknown"};
            }
        if (MDNode *ID = L->getLoopID())
          for (const MDOperand &Operand : ID->operands())
            if (auto *Node = dyn_cast_or_null<MDNode>(Operand))
              if (Node->getNumOperands())
                if (auto *Name = dyn_cast<MDString>(Node->getOperand(0)))
                  if (Name->getString() == "llvm.loop.isvectorized")
                    Checks = {"Unknown", "vectorized-loop-audit"};
      }
    }
    unsigned DispatchComparisons = 0, CheckedPosts = 0;
    SmallVector<BasicBlock *, 4> ExitBlocks;
    L->getUniqueExitBlocks(ExitBlocks);
    for (BasicBlock *Exit : ExitBlocks) {
      auto *Dispatch = dyn_cast<BranchInst>(Exit->getTerminator());
      if (!Dispatch || !Dispatch->isConditional())
        continue;
      DispatchComparisons += isa<ICmpInst>(Dispatch->getCondition());
      for (BasicBlock *Successor : successors(Exit))
        if (Loop *Post = LI.getLoopFor(Successor))
          if (Post != L && Post->getHeader() == Successor &&
              !L->contains(Post)) {
            CheckedPosts += any_of(Post->blocks(), [&](BasicBlock *BB) {
              auto *BI = dyn_cast<BranchInst>(BB->getTerminator());
              return BI && isJavaCheckBranch(*BI);
            });
          }
    }
    unsigned Polls = 0, Atomics = 0, Barriers = 0;
    unsigned NestedPolls = 0, UnknownPollWords = 0;
    for (BasicBlock *BB : L->blocks()) {
      const LoadInst *Lowered = loweredPoll(*BB, UnknownPollWords);
      for (Instruction &I : *BB) {
        if (&I == Lowered || jeandle::isSafepointPoll(I)) {
          ++Polls;
          NestedPolls += LI.getLoopFor(BB) != L;
        }
        Atomics += isAtomic(I);
        Barriers += isa<FenceInst>(I) ||
                    (isa<CallBase>(I) &&
                     jeandle::isMemoryBarrierCall(cast<CallBase>(&I)));
      }
    }
    ORE.emit([&]() {
      return OptimizationRemarkAnalysis("jeandle-check-readiness", "Readiness",
                                        L->getHeader()->getTerminator())
             << ore::NV("Function", F.getName()) << ": loop "
             << ore::NV("Loop", L->getHeader()->getName())
             << ": structural=" << ore::NV("Structural", Structure.State)
             << " (" << ore::NV("StructuralReason", Structure.Reason)
             << "), elimination=" << ore::NV("Elimination", Checks.State)
             << " (" << ore::NV("EliminationReason", Checks.Reason) << ")"
             << "; polls=" << ore::NV("Polls", Polls)
             << ", atomics=" << ore::NV("Atomics", Atomics)
             << ", barriers=" << ore::NV("Barriers", Barriers)
             << ", exit-dispatch-comparisons="
             << ore::NV("ExitDispatchComparisons", DispatchComparisons)
             << ", checked-post-loops="
             << ore::NV("CheckedPostLoops", CheckedPosts)
             << ", nested-polls=" << ore::NV("NestedPolls", NestedPolls)
             << ", unknown-poll-words="
             << ore::NV("UnknownPollWords", UnknownPollWords);
    });
  }
  return PreservedAnalyses::all();
}
