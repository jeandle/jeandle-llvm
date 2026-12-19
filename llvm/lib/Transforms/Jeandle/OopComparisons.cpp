//===- OopComparisons.cpp - Compare Java object references ----------------===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "llvm/Transforms/Jeandle/OopComparisons.h"
#include "llvm/ADT/DenseMap.h"
#include "llvm/ADT/Statistic.h"
#include "llvm/Analysis/AssumptionCache.h"
#include "llvm/Analysis/CFG.h"
#include "llvm/Analysis/LoopInfo.h"
#include "llvm/Analysis/TargetLibraryInfo.h"
#include "llvm/IR/CFG.h"
#include "llvm/IR/Constants.h"
#include "llvm/IR/DataLayout.h"
#include "llvm/IR/Dominators.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/IntrinsicInst.h"
#include "llvm/IR/Jeandle/Attributes.h"
#include "llvm/IR/Jeandle/OopCast.h"
#include "llvm/IR/ProfDataUtils.h"
#include "llvm/Transforms/Jeandle/JeandleTransformUtils.h"
#include "llvm/Transforms/Jeandle/NarrowOopDeopt.h"
#include "llvm/Transforms/Utils/Local.h"

#include <optional>

#define DEBUG_TYPE "jeandle-oop-comparisons"

using namespace llvm;
using namespace llvm::jeandle;

STATISTIC(NumMergeInputScans, "Number of merge input use lists scanned");
STATISTIC(NumDecodeUseScans, "Number of decode uses examined for retirement");

STATISTIC(NumDeoptSlots, "Number of frame slots updated for retired decodes");
STATISTIC(NumDeoptCalls, "Number of calls grouped for wide oop liveness");
STATISTIC(NumWideUseScans, "Number of wide uses examined for liveness");
STATISTIC(NumLivenessBlocks, "Number of blocks visited for wide oop liveness");
STATISTIC(NumLivenessEdges,
          "Number of predecessor edges examined for liveness");
STATISTIC(NumLivenessBailouts,
          "Number of decodes exceeding the liveness budget");

// Keep the wide register available to ImplicitNullChecks. A deopt block can
// also accept a failed speculative branch, so check the null edge of a direct
// comparison. For combined guards, trace their boolean inputs once per method.
void llvm::collectImplicitOopChecks(Function &F,
                                    SmallPtrSetImpl<Value *> &Checks) {
  auto AllowsImplicitCheck = [](BasicBlock *BB) {
    auto *Deopt = BB->getTerminatingDeoptimizeCall();
    return Deopt && Deopt->hasFnAttr(jeandle::Metadata::ImplicitNullCheck);
  };
  SmallVector<Value *, 8> Pending;
  for (BasicBlock &BB : F) {
    auto *Br = dyn_cast<BranchInst>(BB.getTerminator());
    if (!Br || !Br->isConditional())
      continue;
    Value *Cond = Br->getCondition();
    if (Br->getMetadata(LLVMContext::MD_make_implicit)) {
      Pending.push_back(Cond);
      continue;
    }
    if (auto *Cmp = dyn_cast<ICmpInst>(Cond);
        Cmp && Cmp->isEquality() &&
        Cmp->getOperand(0)->getType()->isPointerTy()) {
      if ((isa<ConstantPointerNull>(Cmp->getOperand(0)) ||
           isa<ConstantPointerNull>(Cmp->getOperand(1))) &&
          AllowsImplicitCheck(
              Br->getSuccessor(Cmp->getPredicate() == ICmpInst::ICMP_NE)))
        Pending.push_back(Cond);
      continue;
    }
    if (any_of(Br->successors(), AllowsImplicitCheck))
      Pending.push_back(Cond);
  }
  while (!Pending.empty()) {
    Value *V = Pending.pop_back_val();
    auto *I = dyn_cast<Instruction>(V);
    if (!I || !Checks.insert(I).second || isa<CallBase>(I))
      continue;
    for (Value *In : I->operands())
      if (In->getType()->isIntegerTy(1))
        Pending.push_back(In);
  }
}

namespace {

// The cast between the compressed and the wide representation of a Java
// reference. Derived heap addresses have no narrow encoding.
AddrSpaceCastInst *getOopCast(Value *V) {
  auto *Cast = dyn_cast<AddrSpaceCastInst>(V);
  if (!Cast || !isOopCast(Cast->getSrcTy(), Cast->getDestTy()) ||
      !isJavaOopBase(Cast->getOperand(0)))
    return nullptr;
  return Cast;
}

bool isDecode(const AddrSpaceCastInst &Cast) {
  return isWideOopType(Cast.getType());
}

// A call that leaves no machine instruction, or that the last JavaOp phase
// expands into a straight-line fragment, keeps its block in one piece.
bool isTransparentCall(const CallBase &CB, unsigned Depth = 0) {
  if (isa<DbgInfoIntrinsic>(&CB))
    return true;
  if (CB.isInlineAsm())
    return false;
  const Function *Callee = CB.getCalledFunction();
  if (!Callee)
    return false;
  switch (Callee->getIntrinsicID()) {
  case Intrinsic::assume:
  case Intrinsic::donothing:
  case Intrinsic::lifetime_start:
  case Intrinsic::lifetime_end:
  case Intrinsic::read_register:
  case Intrinsic::experimental_noalias_scope_decl:
    return true;
  case Intrinsic::not_intrinsic:
    break;
  default:
    return false;
  }
  llvm::Attribute Phase =
      Callee->getFnAttribute(jeandle::Attribute::LowerPhase);
  if (Depth > 4 || !Phase.isValid() || Phase.getValueAsString() != "9" ||
      Callee->isDeclaration() || Callee->size() != 1 ||
      !isa<ReturnInst>(Callee->getEntryBlock().getTerminator()))
    return false;
  return none_of(instructions(*Callee), [&](const Instruction &I) {
    auto *Inner = dyn_cast<CallBase>(&I);
    return Inner && !isTransparentCall(*Inner, Depth + 1);
  });
}

// Whether ImplicitNullChecks can still turn a null guard on the decoded
// reference into a faulting access. Only shapes that certainly block it are
// rejected: an unknown one keeps the wide form with a zero heap base, where
// that form is the cheaper one anyway.
bool mayFormImplicitCheck(BasicBlock &NotNull, Value *W, const DataLayout &DL) {
  for (Instruction &I : NotNull) {
    if (isa<LoadInst, StoreInst>(I)) {
      if (addressesOopReference(
              isa<LoadInst>(I) ? I.getOperand(0) : I.getOperand(1), W, DL))
        return true;
      continue;
    }
    if (auto *CB = dyn_cast<CallBase>(&I)) {
      if (isTransparentCall(*CB))
        continue;
      // An intrinsic with an unknown lowering is assumed not to block the
      // access. Every other call is a machine call.
      const Function *Callee = CB->getCalledFunction();
      return Callee && Callee->isIntrinsic();
    }
    if (I.isTerminator() || I.mayThrow() ||
        isa<AtomicRMWInst, AtomicCmpXchgInst, VAArgInst>(I))
      return false;
  }
  return false;
}

using CmpSet = SmallPtrSet<const ICmpInst *, 8>;

/// Compares Java references in the compressed representation and removes the
/// decodes that only served those comparisons.
class OopComparisonFolder {
  Function &F;
  const DataLayout &DL;
  DominatorTree &DT;
  const LoopInfo &LI;
  const TargetLibraryInfo &TLI;
  /// A decode without a heap base register is a single shift. The wide form
  /// then costs nothing that the narrow one saves, unless the comparison is
  /// the only use of the decoded reference. A null guard keeps its wide
  /// comparison only with a zero heap base: the machine pass cannot fold an
  /// access that addresses through the heap base register.
  const bool ZeroBased;
  mutable NarrowOopDeoptSlots Slots;
  // Shared by all moved decodes in the function. Slot updates are mandatory
  // even when we stop looking for opportunities to shorten wide lifetimes.
  unsigned LivenessBudget = 65536;
  CmpSet KeepWide;
  CmpSet Folded;
  // A decode with a required wide use cannot move until only one comparison
  // remains. Count these operands once, even for a large fan-out of tests.
  DenseMap<AddrSpaceCastInst *, unsigned> SharedDecodes;
  /// Casts that lost a use and may have become removable.
  SmallPtrSet<AddrSpaceCastInst *, 16> Touched;
  SmallVector<AddrSpaceCastInst *, 16> Queue;
  /// Only compared by address, never dereferenced. A retired cast is
  /// detached, with its references dropped, and stays allocated until the
  /// pass ends: no other cast takes its address, and it is in no use list.
  SmallPtrSet<const AddrSpaceCastInst *, 16> Retired;
  SmallVector<Instruction *, 16> Detached;

  // A merged reference that was rewritten to merge in the narrow
  // representation. It is kept only when it saved a decode.
  struct Merge {
    // The original merge stays in place and takes its users back when the
    // rewrite is not kept.
    Instruction *Wide = nullptr;
    Instruction *Narrow = nullptr;
    AddrSpaceCastInst *Decode = nullptr;
    std::string Name;
    // A merge whose inputs are all tested before their edge is non-null
    // wherever it is used.
    bool Guarded = false;
    // The fact is recorded for the later simplifiers.
    Instruction *Assume = nullptr;
    // A surviving decode here would introduce work into the loop.
    bool AllDecodesOutsideLoop = false;
    // The rewrite pays off and the merge is not restored.
    bool Kept = false;
    // The decoded inputs and their narrow sources.
    SmallVector<AddrSpaceCastInst *, 4> Decodes;
    SmallVector<Value *, 4> NarrowInputs;
  };
  SmallVector<Merge, 4> Merges;
  /// The decode of each merge that is not kept yet. Its narrow form is still
  /// private to the rewrite: the original merge may have to be restored.
  DenseMap<const AddrSpaceCastInst *, unsigned> Pending;
  // Comparisons waiting for at least one merge decision, counted once per
  // operand. A pending comparison blocks retirement by every other one.
  DenseMap<AddrSpaceCastInst *, unsigned> PendingComparisons;

  // An equality comparison of a reference cast with null or with another
  // cast of the same representation.
  static bool isCandidate(const ICmpInst &Cmp) {
    if (!Cmp.isEquality() || !isJavaOopType(Cmp.getOperand(0)->getType()))
      return false;
    Value *L = Cmp.getOperand(0), *R = Cmp.getOperand(1);
    if (isa<ConstantPointerNull>(L))
      std::swap(L, R);
    auto *Left = getOopCast(L);
    if (!Left)
      return false;
    if (isa<ConstantPointerNull>(R))
      return true;
    auto *Right = getOopCast(R);
    return Right && isDecode(*Left);
  }

  // The reference of a null test. A comparison with another reference does
  // not tell whether either one is null.
  static Value *getNullTested(const ICmpInst &Cmp) {
    Value *L = Cmp.getOperand(0), *R = Cmp.getOperand(1);
    bool LeftNull = isa<ConstantPointerNull>(L);
    if (LeftNull == isa<ConstantPointerNull>(R))
      return nullptr;
    Value *Tested = LeftNull ? R : L;
    return isJavaOopType(Tested->getType()) ? Tested : nullptr;
  }

  static bool isImplicitGuard(const ICmpInst &Cmp) {
    return any_of(Cmp.users(), [&](const User *U) {
      auto *Br = dyn_cast<BranchInst>(U);
      return Br && Br->isConditional() && Br->getCondition() == &Cmp &&
             Br->getMetadata(LLVMContext::MD_make_implicit);
    });
  }

  // The successor taken when the compared reference is not null, or simply
  // not equal to the other reference. Every wide use of the decode that
  // lies behind this edge can read a copy of the decode placed there.
  BasicBlock *getNotNullSuccessor(const ICmpInst &Cmp) const {
    for (const User *U : Cmp.users()) {
      auto *Br = dyn_cast<BranchInst>(U);
      if (!Br || !Br->isConditional() || Br->getCondition() != &Cmp ||
          Br->getSuccessor(0) == Br->getSuccessor(1))
        continue;
      BasicBlock *NotNull =
          Br->getSuccessor(Cmp.getPredicate() == ICmpInst::ICMP_EQ);
      if (NotNull->isEHPad() || !DT.isReachableFromEntry(NotNull) ||
          !DT.dominates(BasicBlockEdge(Br->getParent(), NotNull), NotNull))
        continue;
      return NotNull;
    }
    return nullptr;
  }

  // A narrow comparison can extend a narrow input across a safepoint while
  // the decoded reference still needs its own root. Statepoint rewriting
  // includes call arguments and deopt operands as well as later uses.
  bool addsRoot(AddrSpaceCastInst &Decode, ICmpInst &Cmp,
                ArrayRef<Instruction *> WideUses,
                const SmallPtrSetImpl<User *> &Tentative) const {
    // Bound both CFG exploration and use-list walks for shared operands.
    // When the cost is unclear, avoid keeping both representations live.
    unsigned Budget = 64;
    SmallVector<Instruction *, 4> Worklist{&Cmp};
    SmallPtrSet<BasicBlock *, 8> Visited;
    while (!Worklist.empty()) {
      Instruction *Start = Worklist.pop_back_val();
      Instruction *I = Start;
      for (; I && I != &Decode; I = I->getPrevNode()) {
        if (!Budget--)
          return true;
        auto *CB = dyn_cast<CallBase>(I);
        if (!CB || callsGCLeafFunction(CB, TLI))
          continue;

        // A narrow use at or beyond this call already keeps the input
        // alive here and at earlier calls on the same path.
        bool NarrowLive = false;
        for (Use &U : Decode.getOperand(0)->uses()) {
          if (!Budget--)
            return true;
          // A tentative merge may be rolled back after this decision.
          if (Tentative.contains(U.getUser()))
            continue;
          if (U.getUser() == CB || DT.dominates(CB, U)) {
            NarrowLive = true;
            break;
          }
        }
        if (NarrowLive)
          break;

        for (Instruction *User : WideUses) {
          if (!Budget--)
            return true;
          // A use before the call may be reached again on a backedge.
          if (User == CB || isa<PHINode>(User) || !DT.dominates(User, CB) ||
              LI.getLoopFor(CB->getParent()))
            return true;
        }
      }
      if (I)
        continue;
      for (BasicBlock *Pred : predecessors(Start->getParent())) {
        if (!Budget--)
          return true;
        if (Visited.insert(Pred).second)
          Worklist.push_back(Pred->getTerminator());
      }
    }
    return false;
  }

  void collectRootChecks(ArrayRef<ICmpInst *> Cmps) {
    SmallVector<AddrSpaceCastInst *, 8> Worklist;
    SmallPtrSet<AddrSpaceCastInst *, 8> Seen, RequiredByComparison;
    auto Enqueue = [&](ICmpInst &Cmp, auto &Set) {
      for (Value *Op : Cmp.operands()) {
        auto *Decode = cast<AddrSpaceCastInst>(Op);
        if (!Decode->hasOneUse() && !isa<Constant>(Decode->getOperand(0)) &&
            Set.insert(Decode).second)
          Worklist.push_back(Decode);
      }
    };
    for (ICmpInst *Cmp : Cmps)
      if (!getNullTested(*Cmp))
        Enqueue(*Cmp, Seen);

    SmallPtrSet<User *, 8> Tentative;
    if (!Worklist.empty())
      for (Merge &M : Merges)
        Tentative.insert(M.Narrow);
    while (!Worklist.empty()) {
      auto *Decode = Worklist.pop_back_val();
      SmallVector<Instruction *, 4> WideUses;
      SmallVector<ICmpInst *, 4> Pairs;
      // Local slots stay wide only when another use keeps the decode.
      bool Required = false;
      for (Use &U : Decode->uses()) {
        auto *User = cast<Instruction>(U.getUser());
        if (auto *Other = dyn_cast<ICmpInst>(User);
            Other && isCandidate(*Other) && !KeepWide.count(Other)) {
          if (!getNullTested(*Other))
            Pairs.push_back(Other);
          continue;
        }
        if (isa<AddrSpaceCastInst>(User) && isNarrowableUse(U))
          continue;
        Required |= !Slots.contains(U);
        WideUses.push_back(User);
      }
      if (!Required)
        continue;

      // Keeping one comparison can make either operand live across calls
      // for other comparisons. Revisit each shared decode at most once,
      // conservatively allowing every remaining pair to keep it wide.
      if (RequiredByComparison.contains(Decode))
        WideUses.append(Pairs.begin(), Pairs.end());
      for (ICmpInst *Cmp : Pairs)
        if (addsRoot(*Decode, *Cmp, WideUses, Tentative) &&
            KeepWide.insert(Cmp).second)
          Enqueue(*Cmp, RequiredByComparison);
    }
  }

  // An implicit null guard keeps its wide comparison while the machine pass
  // can still fold it into the faulting access, and the decoded reference
  // costs nothing that the narrow form saves: with a zero heap base it is
  // one shift. With a heap base register the machine pass cannot fold an
  // access through the heap base register, and the wide form pays the
  // null-safe decode on every path: the guard then compares the narrow
  // value, and the decode follows the test.
  void collectKeepWide(ArrayRef<ICmpInst *> Cmps) {
    if (!ZeroBased)
      return;
    for (ICmpInst *Cmp : Cmps) {
      if (!isImplicitGuard(*Cmp))
        continue;
      BasicBlock *NotNull = getNotNullSuccessor(*Cmp);
      if (!NotNull)
        continue;
      for (Value *Op : Cmp->operands())
        if (auto *Cast = getOopCast(Op);
            Cast && isDecode(*Cast) && mayFormImplicitCheck(*NotNull, Cast, DL))
          KeepWide.insert(Cmp);
    }
  }

  // The equal successor runs at least as often as the unequal one.
  // A comparison without profile weights does not qualify.
  static bool equalLikely(const ICmpInst &Cmp, const BasicBlock &NotNull) {
    for (const User *U : Cmp.users()) {
      auto *Br = dyn_cast<BranchInst>(U);
      if (!Br || !Br->isConditional() || Br->getCondition() != &Cmp ||
          Br->getSuccessor(0) == Br->getSuccessor(1) ||
          !is_contained(Br->successors(), &NotNull))
        continue;
      SmallVector<uint32_t, 2> Weights;
      if (!extractBranchWeights(*Br, Weights) || Weights.size() != 2)
        return false;
      unsigned NotNullIndex = Br->getSuccessor(0) == &NotNull ? 0 : 1;
      return Weights[1 - NotNullIndex] > 0 &&
             Weights[1 - NotNullIndex] >= Weights[NotNullIndex];
    }
    return false;
  }

  // A use that the narrow value serves as well as the decoded one.
  bool isNarrowableUse(const Use &U) const {
    User *Usr = U.getUser();
    if (auto *Encode = dyn_cast<AddrSpaceCastInst>(Usr))
      return isOopCast(Encode->getSrcTy(), Encode->getDestTy());
    if (auto *Cmp = dyn_cast<ICmpInst>(Usr))
      return isCandidate(*Cmp) && !KeepWide.count(Cmp) &&
             !readsPendingMerge(*Cmp);
    return Slots.contains(U);
  }

  bool readsPendingMerge(const ICmpInst &Cmp) const {
    return any_of(Cmp.operands(), [&](Value *Op) {
      auto It = Pending.find(dyn_cast_or_null<AddrSpaceCastInst>(Op));
      return It != Pending.end() && !Merges[It->second].Kept;
    });
  }

  bool isPendingMergeDecode(const AddrSpaceCastInst &Cast) const {
    auto It = Pending.find(&Cast);
    return It != Pending.end() && !Merges[It->second].Kept;
  }

  // A comparison waiting for two merges is released by the second decision.
  // The comparison operands stay fixed until all decisions have been made.
  void releaseComparisons(Merge &M) {
    for (Use &U : M.Decode->uses()) {
      auto *Cmp = dyn_cast<ICmpInst>(U.getUser());
      if (!Cmp || Folded.count(Cmp) || readsPendingMerge(*Cmp))
        continue;
      // Visit a comparison of a merge with itself just once.
      if (U.getOperandNo() && Cmp->getOperand(0) == M.Decode)
        continue;
      for (Value *Op : Cmp->operands())
        if (auto *Decode = dyn_cast<AddrSpaceCastInst>(Op)) {
          assert(PendingComparisons.lookup(Decode));
          --PendingComparisons[Decode];
        }
    }
  }

  // A PHI input is used at the end of its incoming block.
  static const BasicBlock *useBlock(const Use &U) {
    auto *Usr = cast<Instruction>(U.getUser());
    if (auto *Phi = dyn_cast<PHINode>(Usr))
      return Phi->getIncomingBlock(U);
    return Usr->getParent();
  }

  static bool dominatedBy(const DominatorTree &DT, const BasicBlock *BB,
                          const Use &U) {
    return DT.isReachableFromEntry(useBlock(U)) &&
           DT.dominates(BB, useBlock(U));
  }

  // The decode disappears with the comparison, or every remaining wide use
  // lies behind its unequal edge.
  bool canRetire(AddrSpaceCastInst &Decode, BasicBlock *NotNull,
                 const ICmpInst &Folding) {
    if (SharedDecodes.contains(&Decode))
      return false;
    if (unsigned Count = PendingComparisons.lookup(&Decode)) {
      unsigned OwnUses = (Folding.getOperand(0) == &Decode) +
                         (Folding.getOperand(1) == &Decode);
      if (Count > OwnUses || !readsPendingMerge(Folding))
        return false;
    }
    SmallVector<Use *, 8> Wide;
    unsigned CmpUsers = 0;
    for (Use &U : Decode.uses()) {
      ++NumDecodeUseScans;
      if (isa<ICmpInst>(U.getUser())) {
        ++CmpUsers;
        continue;
      }
      if (!isNarrowableUse(U))
        Wide.push_back(&U);
    }
    // All other pending comparisons have already been ruled out.
    if (Wide.empty()) {
      if (CmpUsers == 1)
        return true;
      for (Use &U : Decode.uses()) {
        ++NumDecodeUseScans;
        auto *Cmp = dyn_cast<ICmpInst>(U.getUser());
        if (!Cmp || Cmp == &Folding || isNarrowableUse(U))
          continue;
        SharedDecodes[&Decode] = CmpUsers;
        return false;
      }
      return true;
    }
    if (CmpUsers > 1)
      SharedDecodes[&Decode] = CmpUsers;
    if (CmpUsers != 1 || !NotNull || Decode.getParent() == NotNull)
      return false;
    // Do not repeat an invariant decode on each iteration. Only a null test
    // can make the decode cheaper on the taken edge with a heap base register.
    // Otherwise require a profile that favors skipping the decode.
    if (const Loop *L = LI.getLoopFor(NotNull);
        L && !L->contains(Decode.getParent()))
      return false;
    if ((ZeroBased || !getNullTested(Folding)) &&
        !equalLikely(Folding, *NotNull))
      return false;
    return all_of(Wide,
                  [&](const Use *U) { return dominatedBy(DT, NotNull, *U); });
  }

  // The comparison reads the narrow values, or the wide values behind an
  // encoded operand.
  void foldOperands(ICmpInst &Cmp, ArrayRef<AddrSpaceCastInst *> Casts) {
    assert(Casts.size() == 2);
    auto *First = Casts[0] ? Casts[0] : Casts[1];
    // A comparison that reads narrow values only is folded already.
    if (!First)
      return;
    auto *Null = ConstantPointerNull::get(cast<PointerType>(First->getSrcTy()));
    for (unsigned I = 0; I != 2; ++I) {
      auto *Cast = Casts[I];
      auto It = SharedDecodes.find(Cast);
      if (It != SharedDecodes.end() && --It->second == 1)
        SharedDecodes.erase(It);
      if (Cast && !isDecode(*Cast))
        if (auto *Decode = dyn_cast<AddrSpaceCastInst>(Cast->getOperand(0)))
          SharedDecodes.erase(Decode);
      Cmp.setOperand(I, Cast ? Cast->getOperand(0) : Null);
    }
    Cmp.setSameSign(false);
    Folded.insert(&Cmp);
  }

  void track(AddrSpaceCastInst *Cast) {
    if (Touched.insert(Cast).second)
      Queue.push_back(Cast);
  }

  void eraseCast(AddrSpaceCastInst *Cast) {
    assert(Cast->use_empty() && "a cast with uses is still needed");
    Retired.insert(Cast);
    Pending.erase(Cast);
    Cast->dropAllReferences();
    Cast->removeFromParent();
    Detached.push_back(Cast);
  }

  using CallLiveness = SmallDenseMap<const CallBase *, bool, 4>;

  // Compute live-after for all calls dominated by this decode, before any
  // frame slot becomes a new use of it. On exhaustion keep the dominance
  // decisions intact: every dominated slot can safely use the wide value.
  bool findLiveCalls(const AddrSpaceCastInst &Wide, CallLiveness &Calls) {
    struct BlockLiveness {
      const Instruction *LastUse = nullptr;
      bool LiveOut = false;
    };
    SmallDenseMap<const BasicBlock *, BlockLiveness, 4> Blocks;
    SmallVector<const BasicBlock *, 8> Worklist;
    const BasicBlock *Def = Wide.getParent();
    auto Record = [&](const BasicBlock *BB) -> BlockLiveness & {
      auto [It, Inserted] = Blocks.try_emplace(BB);
      // Re-entering the decode block starts a new lifetime.
      if (Inserted && BB != Def)
        Worklist.push_back(BB);
      return It->second;
    };

    for (const Use &U : Wide.uses()) {
      if (!LivenessBudget)
        return false;
      --LivenessBudget;
      ++NumWideUseScans;
      auto &Info = Record(useBlock(U));
      const auto *I = cast<Instruction>(U.getUser());
      // A phi reads its input on the edge, after a terminating invoke.
      if (isa<PHINode>(I))
        Info.LiveOut = true;
      else if (!Info.LastUse || Info.LastUse->comesBefore(I))
        Info.LastUse = I;
    }

    // Every recorded block except Def needs the value on entry. A block
    // already on the worklist need not be revisited when it becomes live-out.
    while (!Worklist.empty()) {
      if (!LivenessBudget)
        return false;
      --LivenessBudget;
      ++NumLivenessBlocks;
      for (const BasicBlock *Pred : predecessors(Worklist.pop_back_val())) {
        if (!LivenessBudget)
          return false;
        --LivenessBudget;
        ++NumLivenessEdges;
        if (DT.isReachableFromEntry(Pred))
          Record(Pred).LiveOut = true;
      }
    }

    for (auto &[CB, Live] : Calls) {
      if (!Live)
        continue;
      const auto Info = Blocks.lookup(CB->getParent());
      Live = Info.LiveOut || (Info.LastUse && CB->comesBefore(Info.LastUse));
    }
    return true;
  }

  void rewriteSlots(ArrayRef<Use *> DeoptSlots, Value *Narrow,
                    AddrSpaceCastInst *Moved) {
    if (DeoptSlots.empty())
      return;
    NumDeoptSlots += DeoptSlots.size();
    // With a heap base register a narrow slot would keep a second copy of
    // the reference alive up to the call, also around a loop.
    CallLiveness Calls;
    if (Moved && ZeroBased) {
      if (DeoptSlots.size() > LivenessBudget) {
        LivenessBudget = 0;
        ++NumLivenessBailouts;
      } else {
        LivenessBudget -= DeoptSlots.size();
        bool HasDominatedCall = false;
        for (Use *U : DeoptSlots) {
          auto *CB = cast<CallBase>(U->getUser());
          auto [It, Inserted] = Calls.try_emplace(CB, false);
          if (Inserted) {
            It->second = DT.dominates(Moved, CB);
            HasDominatedCall |= It->second;
          }
        }
        NumDeoptCalls += Calls.size();
        if (HasDominatedCall && !findLiveCalls(*Moved, Calls))
          ++NumLivenessBailouts;
      }
    }
    for (Use *U : DeoptSlots) {
      auto *CB = cast<CallBase>(U->getUser());
      if (Moved && (Calls.empty() ? DT.dominates(Moved, CB) : Calls.lookup(CB)))
        U->set(Moved);
      else
        Slots.narrow(*U, Narrow);
    }
  }

  // Serves the remaining uses of a decode without it. Narrowable uses take
  // the narrow value; wide uses take a decode in the non-null block.
  void retire(AddrSpaceCastInst &Decode, BasicBlock *NotNull) {
    Value *Narrow = Decode.getOperand(0);
    SmallVector<Use *, 8> Wide, DeoptSlots;
    SmallVector<AddrSpaceCastInst *, 4> Encodes;
    SmallVector<ICmpInst *, 4> Cmps;
    for (Use &U : Decode.uses()) {
      if (!isNarrowableUse(U)) {
        Wide.push_back(&U);
        continue;
      }
      if (auto *Cmp = dyn_cast<ICmpInst>(U.getUser()))
        Cmps.push_back(Cmp);
      else if (isa<CallBase>(U.getUser()))
        DeoptSlots.push_back(&U);
      else
        Encodes.push_back(cast<AddrSpaceCastInst>(U.getUser()));
    }

    // The caller proved that all wide uses lie in the non-null block.
    assert((Wide.empty() || NotNull) && "wide uses need a non-null block");
    const std::string Name = Decode.getName().str();
    AddrSpaceCastInst *Moved = nullptr;
    if (!Wide.empty()) {
      Moved = cast<AddrSpaceCastInst>(Decode.clone());
      Moved->insertBefore(*NotNull, NotNull->getFirstInsertionPt());
      for (Use *U : Wide)
        U->set(Moved);
    }
    for (auto *Encode : Encodes) {
      Encode->replaceAllUsesWith(Narrow);
      eraseCast(Encode);
    }
    // Its remaining uses may go away later.
    if (Moved)
      track(Moved);
    // A comparison folded behind an encode still reads the wide value.
    for (auto *Cmp : Cmps) {
      // Removing encodes may have changed the operands since classification.
      AddrSpaceCastInst *Casts[] = {getOopCast(Cmp->getOperand(0)),
                                    getOopCast(Cmp->getOperand(1))};
      for (auto *Cast : Casts)
        if (Cast && Cast != &Decode)
          track(Cast);
      foldOperands(*Cmp, Casts);
    }
    rewriteSlots(DeoptSlots, Narrow, Moved);
    eraseCast(&Decode);
    // The moved decode takes over the name of the removed one.
    if (Moved && !Name.empty())
      Moved->setName(Name);
  }

  bool fold(ICmpInst &Cmp) {
    if (Folded.count(&Cmp) || KeepWide.count(&Cmp) || !isCandidate(Cmp))
      return false;
    BasicBlock *NotNull = getNotNullSuccessor(Cmp);
    // isCandidate just proved the base of every non-null operand. The
    // profitability checks below do not change the IR.
    AddrSpaceCastInst *Casts[] = {
        dyn_cast<AddrSpaceCastInst>(Cmp.getOperand(0)),
        dyn_cast<AddrSpaceCastInst>(Cmp.getOperand(1))};
    SmallVector<AddrSpaceCastInst *, 2> Retirable;
    bool Profitable = false;
    for (auto *Cast : Casts) {
      if (!Cast)
        continue;
      // An encoded operand is compared in its wide form for free.
      if (!isDecode(*Cast)) {
        Profitable = true;
      } else if (isPendingMergeDecode(*Cast)) {
        // A merge that may be restored must lend its narrow form to
        // nothing. The comparison folds only together with the decode.
        return false;
      } else if (canRetire(*Cast, NotNull, Cmp)) {
        Retirable.push_back(Cast);
        Profitable = true;
      }
    }
    // The narrow comparison saves an instruction only when a decode goes
    // away. One that other wide uses keep in place is left alone.
    if (!Profitable)
      return false;
    foldOperands(Cmp, Casts);
    for (auto *Cast : Casts) {
      // Both operands can be the same cast; the first one retired it.
      if (!Cast || Retired.count(Cast))
        continue;
      if (!isDecode(*Cast)) {
        if (Cast->use_empty())
          eraseCast(Cast);
      } else if (is_contained(Retirable, Cast)) {
        retire(*Cast, NotNull);
      } else {
        track(Cast);
      }
    }
    return true;
  }

  // Decodes that lost their last wide use go away as well.
  void retireLeftovers() {
    bool Stable = false;
    while (!Stable) {
      Stable = true;
      for (unsigned I = 0; I != Queue.size(); ++I) {
        auto *Cast = Queue[I];
        if (Retired.count(Cast))
          continue;
        if (Cast->use_empty()) {
          eraseCast(Cast);
          Stable = false;
          continue;
        }
        if (!all_of(Cast->uses(),
                    [this](const Use &U) { return isNarrowableUse(U); }))
          continue;
        retire(*Cast, nullptr);
        Stable = false;
      }
    }
  }

  // The edge into a PHI is taken only when the incoming reference is not
  // null: the block ends with a null test of the input, of the merge itself
  // on a self reference, or of the narrow value behind the input.
  static bool isNonNullEdge(PHINode &Phi, unsigned Index) {
    BasicBlock *From = Phi.getIncomingBlock(Index);
    Value *V = Phi.getIncomingValue(Index);
    auto *Br = dyn_cast<BranchInst>(From->getTerminator());
    if (!Br || !Br->isConditional() ||
        Br->getSuccessor(0) == Br->getSuccessor(1))
      return false;
    auto *Cmp = dyn_cast<ICmpInst>(Br->getCondition());
    if (!Cmp || !Cmp->isEquality())
      return false;
    Value *Tested = getNullTested(*Cmp);
    if (!Tested)
      return false;
    bool Match = Tested == V;
    if (auto *Cast = getOopCast(V))
      Match = Match || Tested == Cast->getOperand(0);
    return Match && Br->getSuccessor(Cmp->getPredicate() ==
                                     ICmpInst::ICMP_EQ) == Phi.getParent();
  }

  // The incoming reference was tested non-null on every way to its block:
  // a dominating block branches on that reference, and its null successor
  // cannot reach the incoming block without passing the test again. A latch
  // can thereby carry a value tested in the loop head across a poll. Bound
  // both the dominator walk and the reachability query for each input.
  bool isGuardedNonNull(PHINode &Phi, unsigned Index) const {
    BasicBlock *From = Phi.getIncomingBlock(Index);
    Value *V = Phi.getIncomingValue(Index);
    auto *Cast = getOopCast(V);
    Value *Narrow = Cast ? Cast->getOperand(0) : nullptr;
    const DomTreeNode *FromNode = DT.getNode(From);
    if (!FromNode)
      return false;
    unsigned Budget = 16;
    for (const DomTreeNode *Node = FromNode->getIDom(); Node && Budget;
         Node = Node->getIDom(), --Budget) {
      BasicBlock *Test = Node->getBlock();
      auto *Br = dyn_cast<BranchInst>(Test->getTerminator());
      if (!Br || !Br->isConditional() ||
          Br->getSuccessor(0) == Br->getSuccessor(1))
        continue;
      auto *Cmp = dyn_cast<ICmpInst>(Br->getCondition());
      if (!Cmp || !Cmp->isEquality())
        continue;
      Value *Tested = getNullTested(*Cmp);
      if (!Tested || (Tested != V && Tested != Narrow))
        continue;
      BasicBlock *Null =
          Br->getSuccessor(Cmp->getPredicate() == ICmpInst::ICMP_NE);
      SmallPtrSet<BasicBlock *, 1> Excluded{Test};
      if (!isPotentiallyReachable(Null, From, &Excluded))
        return true;
    }
    return false;
  }

  // A merged reference whose inputs are all decodes or null is merged in the
  // narrow representation and decoded once after the merge. The original
  // merge stays in place until the rewrite is committed.
  bool narrowMerge(Instruction &I, Merge &M) {
    auto *Phi = dyn_cast<PHINode>(&I);
    auto *Sel = dyn_cast<SelectInst>(&I);
    if ((!Phi && !Sel) || !isWideOopType(I.getType()) ||
        !DT.isReachableFromEntry(I.getParent()))
      return false;
    // A merge pays off when a comparison reads it, or, with a heap base
    // register, when every input was tested before entering: the null-safe
    // decodes of the inputs turn into tests of the narrow values, and the
    // merge is known non-null where it is decoded.
    bool Compared = any_of(I.users(), [](const User *U) {
      auto *Cmp = dyn_cast<ICmpInst>(U);
      return Cmp && Cmp->isEquality() &&
             isJavaOopType(Cmp->getOperand(0)->getType());
    });
    bool Guarded = Phi && !ZeroBased;
    if (!Compared && !Guarded)
      return false;
    // Another PHI of this block reads the reference on an incoming edge,
    // where a decode placed after the PHIs is not available.
    if (any_of(I.uses(), [&](const Use &U) {
          auto *Other = dyn_cast<PHINode>(U.getUser());
          return Other && Other != Phi && Other->getParent() == I.getParent();
        }))
      return false;

    Type *NarrowTy = nullptr;
    auto ReadInput = [&](Value *V) -> bool {
      if (isa<ConstantPointerNull>(V) || V == &I)
        return true;
      auto *Cast = getOopCast(V);
      if (!Cast || !isDecode(*Cast))
        return false;
      NarrowTy = Cast->getSrcTy();
      M.Decodes.push_back(Cast);
      M.NarrowInputs.push_back(Cast->getOperand(0));
      return true;
    };
    if (Phi) {
      for (Value *V : Phi->incoming_values())
        if (!ReadInput(V))
          return false;
    } else if (!ReadInput(Sel->getTrueValue()) ||
               !ReadInput(Sel->getFalseValue())) {
      return false;
    }
    if (!NarrowTy)
      return false;

    // Record the original placement before folding any input comparisons.
    // A list walk already decodes a new node on the backedge.
    if (const Loop *L = LI.getLoopFor(I.getParent()))
      M.AllDecodesOutsideLoop =
          none_of(M.Decodes,
                  [L](AddrSpaceCastInst *Cast) { return L->contains(Cast); });

    // Only search for guards after ruling out ordinary wide inputs.
    if (Guarded) {
      for (unsigned Idx = 0; Idx < Phi->getNumIncomingValues(); ++Idx) {
        if (!isNonNullEdge(*Phi, Idx) && !isGuardedNonNull(*Phi, Idx)) {
          if (!Compared)
            return false;
          Guarded = false;
          break;
        }
      }
    }
    auto *NarrowPtrTy = cast<PointerType>(NarrowTy);
    auto NarrowInput = [&](Value *V) -> Value * {
      if (isa<ConstantPointerNull>(V))
        return ConstantPointerNull::get(NarrowPtrTy);
      if (V == &I)
        return M.Narrow;
      return getOopCast(V)->getOperand(0);
    };

    M.Wide = &I;
    // The decode takes over the name of the merge.
    M.Name = I.getName().str();
    std::string NarrowName;
    if (I.hasName()) {
      NarrowName = M.Name + ".narrow";
      I.setName(M.Name + ".wide");
    }
    BasicBlock::iterator DecodeAt;
    if (Phi) {
      M.Narrow = PHINode::Create(NarrowPtrTy, Phi->getNumIncomingValues(),
                                 NarrowName, Phi->getIterator());
      for (unsigned Idx = 0; Idx != Phi->getNumIncomingValues(); ++Idx)
        cast<PHINode>(M.Narrow)->addIncoming(
            NarrowInput(Phi->getIncomingValue(Idx)),
            Phi->getIncomingBlock(Idx));
      DecodeAt = I.getParent()->getFirstInsertionPt();
    } else {
      M.Narrow = SelectInst::Create(
          Sel->getCondition(), NarrowInput(Sel->getTrueValue()),
          NarrowInput(Sel->getFalseValue()), NarrowName, Sel->getIterator());
      M.Narrow->copyMetadata(*Sel, {LLVMContext::MD_prof});
      DecodeAt = std::next(Sel->getIterator());
    }
    M.Narrow->setDebugLoc(I.getDebugLoc());
    M.Decode = cast<AddrSpaceCastInst>(CastInst::Create(
        Instruction::AddrSpaceCast, M.Narrow, I.getType(), M.Name, DecodeAt));
    M.Decode->setDebugLoc(I.getDebugLoc());
    M.Guarded = Guarded;
    I.replaceAllUsesWith(M.Decode);
    Pending[M.Decode] = Merges.size() - 1;
    return true;
  }

  // Whether an input still needs a wide form once the merge stops reading
  // it: a decode of it serves another use, or a comparison that stays.
  bool inputKeepsWideForm(Value *Narrow, const Merge &M) const {
    ++NumMergeInputScans;
    return any_of(Narrow->uses(), [&](const Use &U) {
      auto *Decode = dyn_cast<AddrSpaceCastInst>(U.getUser());
      if (!Decode || !isDecode(*Decode))
        return false;
      return any_of(Decode->uses(), [&](const Use &V) {
        return V.getUser() != M.Wide && !isNarrowableUse(V);
      });
    });
  }

  // Whether a comparison on the merge takes a decode away: the one of the
  // merge, or one that it reads next to the merge.
  bool removesDecode(const Merge &M) {
    for (const Use &U : M.Decode->uses()) {
      auto *Cmp = dyn_cast<ICmpInst>(U.getUser());
      if (!Cmp || Folded.count(Cmp) || KeepWide.count(Cmp) ||
          !isCandidate(*Cmp))
        continue;
      BasicBlock *NotNull = getNotNullSuccessor(*Cmp);
      if (canRetire(*M.Decode, NotNull, *Cmp))
        return true;
      for (Value *Op : Cmp->operands())
        if (auto *Cast = getOopCast(Op);
            Cast && Cast != M.Decode &&
            (!isDecode(*Cast) || canRetire(*Cast, NotNull, *Cmp)))
          return true;
    }
    return false;
  }

  // The original merge takes its users back. It keeps the inputs that
  // survived the rewrite, so the function is as it was.
  void revertMerge(Merge &M) {
    Pending.erase(M.Decode);
    M.Decode->replaceAllUsesWith(M.Wide);
    M.Decode->eraseFromParent();
    // The narrow merge names itself on an edge that keeps the value.
    if (auto *NarrowPhi = dyn_cast<PHINode>(M.Narrow))
      for (unsigned Idx = 0; Idx != NarrowPhi->getNumIncomingValues(); ++Idx)
        if (NarrowPhi->getIncomingValue(Idx) == NarrowPhi)
          NarrowPhi->setIncomingValue(Idx,
                                      PoisonValue::get(NarrowPhi->getType()));
    assert(M.Narrow->use_empty() &&
           "a merge that reads this one is restored first");
    M.Narrow->eraseFromParent();
    if (!M.Name.empty())
      M.Wide->setName(M.Name);
  }

public:
  OopComparisonFolder(Function &F, DominatorTree &DT, const LoopInfo &LI,
                      const TargetLibraryInfo &TLI, bool ZeroBased)
      : F(F), DL(F.getDataLayout()), DT(DT), LI(LI), TLI(TLI),
        ZeroBased(ZeroBased) {}
  ~OopComparisonFolder() {
    for (Instruction *Cast : Detached)
      Cast->deleteValue();
  }

  static bool hasWork(const Function &F, bool ZeroBased) {
    for (const Instruction &I : instructions(F)) {
      if (isa<PHINode, SelectInst>(I)) {
        if (!isWideOopType(I.getType()))
          continue;
        if (any_of(I.users(), [](const User *U) { return isa<ICmpInst>(U); }))
          return true;
        // A non-zero heap base also makes a guarded PHI profitable when
        // its inputs are already compared in narrow form. Leave the proof
        // of the guards and retirement of the decodes to narrowMerge.
        if (!ZeroBased && isa<PHINode>(I) &&
            any_of(I.operand_values(), [](const Value *V) {
              auto *Cast = dyn_cast<AddrSpaceCastInst>(V);
              return Cast && isOopCast(Cast->getSrcTy(), Cast->getDestTy());
            }))
          return true;
        continue;
      }
      auto *Cmp = dyn_cast<ICmpInst>(&I);
      if (Cmp && Cmp->isEquality() &&
          isJavaOopType(Cmp->getOperand(0)->getType()) &&
          (isa<AddrSpaceCastInst>(Cmp->getOperand(0)) ||
           isa<AddrSpaceCastInst>(Cmp->getOperand(1))))
        return true;
    }
    return false;
  }

  bool run(AssumptionCache *AC) {
    bool Changed = false;
    // Merges come first: their comparisons become candidates once they read
    // a decode.
    SmallVector<Instruction *, 8> Joined;
    for (Instruction &I : instructions(F))
      if (isa<PHINode, SelectInst>(I) && isWideOopType(I.getType()))
        Joined.push_back(&I);
    Merges.reserve(Joined.size());
    for (Instruction *I : Joined) {
      Merge &M = Merges.emplace_back();
      if (!narrowMerge(*I, M))
        Merges.pop_back();
    }

    SmallVector<ICmpInst *, 8> Cmps;
    bool HasSafepoint = false;
    for (Instruction &I : instructions(F)) {
      if (auto *Cmp = dyn_cast<ICmpInst>(&I)) {
        // Removing an encode can bring a comparison within the oop base
        // query budget. Count pending uses regardless of current eligibility.
        if (!Merges.empty() && readsPendingMerge(*Cmp))
          for (Value *Op : Cmp->operands())
            if (auto *Decode = dyn_cast<AddrSpaceCastInst>(Op))
              ++PendingComparisons[Decode];
        if (isCandidate(*Cmp))
          Cmps.push_back(Cmp);
      } else if (auto *CB = dyn_cast<CallBase>(&I)) {
        HasSafepoint = HasSafepoint || !callsGCLeafFunction(CB, TLI);
      }
    }
    collectKeepWide(Cmps);
    if (HasSafepoint)
      collectRootChecks(Cmps);
    // A comparison that reads the decode of a merge waits until it is
    // known whether the merge stays.
    for (ICmpInst *Cmp : Cmps)
      if (!readsPendingMerge(*Cmp))
        Changed |= fold(*Cmp);
    retireLeftovers();
    if (!Changed && Merges.empty())
      return false;

    // The merge stays when it takes a decode away. With a heap base
    // register the inputs count as well: the null-safe decodes on the
    // incoming edges are what the decode of the merge replaces. A zero heap
    // base only moves a shift around, which is worth nothing on its own.
    // All original wide merges remain in place throughout this loop. If
    // distinct merges share an input, each blocks the other's retirement
    // regardless of which comparisons become narrowable as decisions settle.
    // Repeated inputs of a single merge have the same answer as well.
    DenseMap<Value *, bool> KeepsWideForm;
    for (Merge &M : Merges) {
      // A narrow input can only come from an earlier rewrite. Its decision
      // is final by the time we reach this reader.
      if (any_of(M.Decodes, [&](AddrSpaceCastInst *Cast) {
            return isPendingMergeDecode(*Cast);
          }))
        continue;
      bool InputsRetired =
          !ZeroBased && all_of(M.NarrowInputs, [&](Value *Narrow) {
            auto [It, Inserted] = KeepsWideForm.try_emplace(Narrow);
            if (Inserted)
              It->second = inputKeepsWideForm(Narrow, M);
            return !It->second;
          });
      M.Kept = InputsRetired || removesDecode(M);
      // Check uses with this merge tentatively available. When the inputs
      // were decoded outside the loop, even a decode on the non-null edge
      // could repeat on each iteration. Require it to disappear entirely.
      if (M.Kept && M.AllDecodesOutsideLoop &&
          any_of(M.Decode->uses(),
                 [&](const Use &U) { return !isNarrowableUse(U); }))
        M.Kept = false;
      if (M.Kept)
        releaseComparisons(M);
    }
    bool FoldedMore = false;
    for (ICmpInst *Cmp : Cmps)
      FoldedMore |= fold(*Cmp);
    Changed |= FoldedMore;
    retireLeftovers();
    if (Merges.empty() && !FoldedMore)
      return Changed;

    // A reader of a restored merge is restored first.
    PendingComparisons.clear();
    for (unsigned I = Merges.size(); I-- > 0;)
      if (!Merges[I].Kept)
        revertMerge(Merges[I]);
    for (Merge &M : Merges) {
      if (!M.Kept)
        continue;
      // No single branch dominates the uses of the merge, and a comparison
      // of its value may be folded away before the decodes are expanded. The
      // knowledge bundle states the fact without a comparison of its own,
      // as long as a decode is left that needs it.
      if (M.Guarded && !Retired.count(M.Decode))
        M.Assume =
            CallInst::Create(cast<Function>(Intrinsic::getOrInsertDeclaration(
                                 F.getParent(), Intrinsic::assume)),
                             {ConstantInt::getTrue(F.getContext())},
                             OperandBundleDef("nonnull", M.Narrow), Twine(),
                             M.Decode->getIterator());
      Pending.erase(M.Decode);
      // The input decodes lost their use, and so may the decode of the
      // merge.
      M.Wide->eraseFromParent();
      Changed = true;
      for (auto *Cast : M.Decodes) {
        SharedDecodes.erase(Cast);
        if (!Retired.count(Cast))
          track(Cast);
      }
      if (!Retired.count(M.Decode))
        track(M.Decode);
    }
    retireLeftovers();
    // Comparisons that waited for an input to lose the merge as a reader.
    for (ICmpInst *Cmp : Cmps)
      Changed |= fold(*Cmp);
    retireLeftovers();
    // Publish facts only for decodes that survived the final folds.
    for (Merge &M : Merges) {
      if (!M.Assume)
        continue;
      if (Retired.count(M.Decode))
        M.Assume->eraseFromParent();
      else if (AC)
        AC->registerAssumption(cast<AssumeInst>(M.Assume));
    }
    return Changed;
  }
};

} // namespace

PreservedAnalyses OopComparisons::run(Module &M, ModuleAnalysisManager &MAM) {
  if (!moduleUsesCompressedOops(M))
    return PreservedAnalyses::all();
  // A compilation that does not record its heap base gets the treatment of
  // the zero one, which changes the least.
  std::optional<bool> ZeroHeapBase = moduleHasZeroHeapBase(M);
  const bool ZeroBased = !ZeroHeapBase.has_value() || *ZeroHeapBase;

  auto &FAM = MAM.getResult<FunctionAnalysisManagerModuleProxy>(M).getManager();
  bool Changed = false;
  for (Function &F : M) {
    if (F.isDeclaration() || !OopComparisonFolder::hasWork(F, ZeroBased))
      continue;
    OopComparisonFolder Folder(F, FAM.getResult<DominatorTreeAnalysis>(F),
                               FAM.getResult<LoopAnalysis>(F),
                               FAM.getResult<TargetLibraryAnalysis>(F),
                               ZeroBased);
    if (!Folder.run(FAM.getCachedResult<AssumptionAnalysis>(F)))
      continue;
    // The control flow is untouched, so the CFG analyses remain valid.
    PreservedAnalyses PA;
    PA.preserveSet<CFGAnalyses>();
    FAM.invalidate(F, PA);
    Changed = true;
  }
  if (!Changed)
    return PreservedAnalyses::all();
  PreservedAnalyses PA;
  // The analyses of the changed functions were invalidated above. Preserving
  // all function analyses does not keep the proxy that owns them: a module
  // pass that neither names the proxy nor preserves the module analyses
  // drops every cached function analysis.
  PA.preserve<FunctionAnalysisManagerModuleProxy>();
  PA.preserveSet<AllAnalysesOn<Function>>();
  return PA;
}
