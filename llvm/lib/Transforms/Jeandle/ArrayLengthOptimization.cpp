//===- ArrayLengthOptimization.cpp - Java array lengths
//--------------------===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "llvm/Transforms/Jeandle/ArrayLengthOptimization.h"
#include "llvm/ADT/DenseMap.h"
#include "llvm/ADT/MapVector.h"
#include "llvm/ADT/PostOrderIterator.h"
#include "llvm/ADT/STLExtras.h"
#include "llvm/ADT/ScopedHashTable.h"
#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/ADT/SmallVector.h"
#include "llvm/Analysis/AssumptionCache.h"
#include "llvm/Analysis/CFG.h"
#include "llvm/Analysis/Jeandle/JeandleAnalysisUtils.h"
#include "llvm/Analysis/LazyValueInfo.h"
#include "llvm/Analysis/LoopInfo.h"
#include "llvm/Analysis/SimplifyQuery.h"
#include "llvm/Analysis/ValueTracking.h"
#include "llvm/IR/CFG.h"
#include "llvm/IR/ConstantRange.h"
#include "llvm/IR/Dominators.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/Jeandle/Attributes.h"
#include "llvm/IR/Jeandle/JavaType.h"
#include "llvm/IR/Jeandle/JeandleUtils.h"
#include "llvm/IR/Jeandle/Metadata.h"
#include "llvm/IR/Module.h"
#include "llvm/Transforms/Jeandle/CheckFacts.h"
#include "llvm/Transforms/Jeandle/CheckOptimization.h"
#include "llvm/Transforms/Utils/LoopUtils.h"
#include "llvm/Transforms/Utils/SSAUpdater.h"

using namespace llvm;

namespace {

static CallInst *getArrayLength(Instruction &I) {
  auto *CI = dyn_cast<CallInst>(&I);
  if (!CI || CI->arg_size() != 1 || !CI->getType()->isIntegerTy(32) ||
      CI->hasOperandBundles())
    return nullptr;
  Function *Callee = CI->getCalledFunction();
  if (!Callee || Callee->getName() != "jeandle.arraylength" ||
      !CI->getArgOperand(0)->getType()->isPointerTy() ||
      CI->getArgOperand(0)->getType()->getPointerAddressSpace() !=
          jeandle::JavaHeapAddrSpace ||
      Callee->isVarArg() || CI->getCallingConv() != Callee->getCallingConv() ||
      CI->isPassPointeeByValueArgument(0) || CI->isMustTailCall() ||
      CI->isConvergent() || CI->cannotDuplicate() || CI->doesNotReturn())
    return nullptr;
  return CI;
}

// A call-site range can turn an otherwise valid length into poison. Likewise,
// a stronger alignment can poison the argument passed to this particular call.
// The JavaOp declaration itself applies to all reads of the same array.
static bool canReuseLength(const CallInst &CI) {
  return !CI.hasPoisonGeneratingAnnotations() &&
         !CI.getAttributes().hasParamAttr(0, Attribute::Alignment);
}

// LICM may discard metadata on a speculated field load, and unswitching
// may freeze its null comparison. Verify the declared Java field on demand.
// Java initializes every reference field to null or a defined oop, so the
// freeze preserves this comparison even when the load has lost !noundef.
static bool isGuardedArrayField(Value *Array, BasicBlock *Preheader,
                                DominatorTree &DT, AssumptionCache &AC,
                                LoopInfo &LI, const jeandle::VMCallbacks *CB) {
  BasicBlock *Pred = Preheader->getSinglePredecessor();
  auto *Br = Pred ? dyn_cast<BranchInst>(Pred->getTerminator()) : nullptr;
  if (!Br || !Br->isConditional() || Br->getSuccessor(0) == Br->getSuccessor(1))
    return false;
  Value *Cond = Br->getCondition();
  if (auto *FI = dyn_cast<FreezeInst>(Cond))
    Cond = FI->getOperand(0);
  auto *Cmp = dyn_cast<ICmpInst>(Cond);
  if (!Cmp || !Cmp->isEquality() || Cmp->hasPoisonGeneratingFlags() ||
      Br->getSuccessor(Cmp->getPredicate() == ICmpInst::ICMP_EQ ? 1 : 0) !=
          Preheader ||
      !((Cmp->getOperand(0) == Array &&
         isa<ConstantPointerNull>(Cmp->getOperand(1))) ||
        (Cmp->getOperand(1) == Array &&
         isa<ConstantPointerNull>(Cmp->getOperand(0)))))
    return false;

  Function &F = *Preheader->getParent();
  if (!jeandle::isJeandleJavaMethod(F))
    return false;
  const DataLayout &DL = F.getDataLayout();
  Value *Loaded = Array;
  if (F.hasFnAttribute(jeandle::Attribute::UseCompressedOops)) {
    auto *Decode = dyn_cast<AddrSpaceCastInst>(Array);
    if (!Decode || !jeandle::isNarrowOopType(Decode->getSrcTy()) ||
        DL.getPointerSizeInBits(jeandle::NarrowOopAddrSpace) != 32)
      return false;
    Loaded = Decode->getOperand(0);
  } else if (DL.getPointerSizeInBits(jeandle::JavaHeapAddrSpace) !=
                 DL.getPointerSizeInBits() ||
             DL.getPointerSizeInBits(jeandle::NarrowOopAddrSpace) !=
                 DL.getPointerSizeInBits())
    return false;
  auto *Load = dyn_cast<LoadInst>(Loaded);
  if (!Load || Load->getOrdering() != AtomicOrdering::Unordered ||
      Load->hasPoisonGeneratingMetadata())
    return false;
  auto *GEP = dyn_cast<GetElementPtrInst>(Load->getPointerOperand());
  if (!GEP || !GEP->isInBounds() || !jeandle::isWideOopType(GEP->getType()))
    return false;
  auto *Holder = dyn_cast<Argument>(GEP->getPointerOperand());
  if (!Holder || !Holder->hasAttribute(Attribute::NoUndef))
    return false;
  APInt Offset(DL.getIndexTypeSizeInBits(GEP->getType()), 0);
  if (!GEP->accumulateConstantOffset(DL, Offset) || !Offset.isNonNegative() ||
      !Offset.isSignedIntN(32))
    return false;
  // After inlining, the receiver can be a nullable argument with a layout
  // guarantee. Require the field to fit and the holder to be live at the load.
  if (!Holder->hasAttribute(Attribute::NonNull) &&
      (Holder->getDereferenceableOrNullBytes() <
           Offset.getZExtValue() + DL.getPointerTypeSize(Load->getType()) ||
       !jeandle::knownDefinedNonNull(Holder, Load, DT, AC, LI)))
    return false;
  if (!CB || !CB->GetFieldType || !CB->IsUnverifiedInterface ||
      !CB->ElementBasicTypeOfArrayKlass)
    return false;
  Attribute Klass = F.getAttributes().getParamAttr(
      Holder->getArgNo(), jeandle::Attribute::JavaKlass);
  uintptr_t HolderKlass = 0;
  if (!Klass.isStringAttribute() ||
      Klass.getValueAsString().getAsInteger(10, HolderKlass) || !HolderKlass)
    return false;
  uintptr_t Field = CB->GetFieldType(HolderKlass, Offset.getSExtValue());
  return Field && !CB->IsUnverifiedInterface(Field) &&
         jeandle::elementTypeForArrayKlass(Field) != jeandle::JBasicType::Count;
}

static void moveLength(CallInst *CI, Instruction *InsertPt) {
  // Only the JavaOp contract and the receiver proof hold here. A
  // conditional read may have stronger bounds, alignment and alias
  // information than a read on a path that skips the loop body.
  CI->dropUBImplyingAttrsAndUnknownMetadata();
  CI->dropPoisonGeneratingReturnAttributes();
  CI->removeParamAttr(0, Attribute::Alignment);
  CI->removeParamAttr(0, Attribute::NoAlias);
  CI->removeFnAttr(Attribute::Memory);
  CI->moveBefore(InsertPt->getIterator());
}

// A later copy entered under the same defined condition also entered the
// first one. Its endpoint check must have succeeded to reach this copy.
// Only fold the branch, leaving any other uses of the comparison intact.
static void foldRepeatedBounds(BranchInst *Guard, CallInst *First,
                               ArrayRef<CallInst *> Reads, DominatorTree &DT) {
  auto Bound = [](CallInst *Length) -> Value * {
    auto *Br = dyn_cast<BranchInst>(Length->getParent()->getTerminator());
    auto *Cmp = Br && Br->isConditional()
                    ? dyn_cast<ICmpInst>(Br->getCondition())
                    : nullptr;
    if (!Cmp || Cmp->getPredicate() != ICmpInst::ICMP_UGT ||
        Cmp->getOperand(1) != Length ||
        !Br->getSuccessor(0)->getTerminatingDeoptimizeCall())
      return nullptr;
    return Cmp->getOperand(0);
  };
  Value *End = Bound(First);
  if (!End || !DT.dominates(End, Guard) || !jeandle::isCheckValueDefined(End) ||
      !jeandle::isCheckValueDefined(Guard->getCondition()))
    return;
  for (CallInst *Read : Reads)
    if (Read != First && Bound(Read) == End)
      cast<BranchInst>(Read->getParent()->getTerminator())
          ->setCondition(ConstantInt::getFalse(Read->getContext()));
}

// Outer-loop unrolling can leave several inner loops guarded by the same
// zero-trip test. No single read dominates the others on the skipped path.
// Speculate one read at the first test only for a proven array parameter.
static bool hoistRepeatedLengths(Function &F, FunctionAnalysisManager &FAM,
                                 DominatorTree &DT, LoopInfo &LI,
                                 AssumptionCache &AC) {
  Function *Length = F.getParent()->getFunction("jeandle.arraylength");
  if (!Length || Length->hasOneUse())
    return false;
  struct Group {
    BranchInst *Guard;
    CallInst *Read;
    SmallVector<CallInst *, 4> Reads;
  };
  SmallMapVector<std::pair<Argument *, Value *>, Group, 8> Groups;
  unsigned Budget = 128;
  for (User *U : Length->users()) {
    if (!Budget--)
      return false;
    auto *CI = dyn_cast<CallInst>(U);
    if (!CI || CI->getFunction() != &F || !getArrayLength(*CI))
      continue;
    auto *Array = dyn_cast<Argument>(CI->getArgOperand(0));
    BasicBlock *BB = CI->getParent();
    BasicBlock *Pred = BB->getSinglePredecessor();
    if (!Array || !Pred || LI.getLoopFor(BB) || LI.getLoopFor(Pred) ||
        !DT.isReachableFromEntry(Pred))
      continue;
    // Keep a dedicated preheader until loop predication has had a chance
    // to put a bounds guard there. Otherwise SimplifyCFG bypasses it.
    if (auto *Succ = BB->getSingleSuccessor(); Succ && LI.isLoopHeader(Succ))
      continue;
    auto *Guard = dyn_cast<BranchInst>(Pred->getTerminator());
    if (!Guard || !Guard->isConditional() || Guard->getSuccessor(0) != BB)
      continue;
    auto [It, Inserted] = Groups.try_emplace(
        std::make_pair(Array, Guard->getCondition()), Group{Guard, CI, {CI}});
    Group &G = It->second;
    if (Inserted || G.Guard == Guard)
      continue;
    if (DT.dominates(Guard, G.Guard)) {
      G.Guard = Guard;
      G.Read = CI;
    } else if (!DT.dominates(G.Guard, Guard))
      continue;
    G.Reads.push_back(CI);
  }
  bool Changed = false;
  for (auto &[Key, G] : Groups) {
    Argument *Array = Key.first;
    if (G.Reads.size() < 2 ||
        !jeandle::knownDefinedNonNull(Array, G.Guard, DT, AC, LI))
      continue;
    LVINullEdgeOracle IsNullEdge{FAM.getResult<LazyValueAnalysis>(F)};
    auto Type = jeandle::getJavaType(Array, &DT, G.Guard, IsNullEdge);
    if (jeandle::elementTypeForArrayKlass(Type.Klass) ==
        jeandle::JBasicType::Count)
      continue;
    foldRepeatedBounds(G.Guard, G.Read, G.Reads, DT);
    moveLength(G.Read, G.Guard);
    Changed = true;
  }
  return Changed;
}

// Length belongs to the array's identity, not its mutable element storage.
// Keeping this fact at the JavaOp level avoids overstating the lifetime of
// raw header memory with invariant.load metadata.
class LengthCSE {
  ScopedHashTable<Value *, Value *> Available;
  DominatorTree &DT;
  LoopInfo &LI;
  AssumptionCache &AC;
  std::optional<jeandle::CheckGrowthBudget> Growth;
  SmallDenseMap<Loop *, BasicBlock *, 4> UniqueExits;
  unsigned SavedReads = 0;
  unsigned MergeAttempts = 0;
  std::optional<bool> ReducibleCFG;

  // A value leaving a loop through a single exit needs one LCSSA PHI.
  // Multiple exits can also require merges downstream. In that case reserve
  // a PHI per block instead of repeating SSA construction to predict them.
  uint64_t exitPhiCost(Value *V, BasicBlock *UseBB) {
    auto *I = dyn_cast<Instruction>(V);
    if (!I)
      return 0;
    unsigned Cost = 0;
    Loop *L = LI.getLoopFor(I->getParent());
    while (L && !L->contains(UseBB)) {
      auto [It, Inserted] = UniqueExits.try_emplace(L);
      if (Inserted)
        It->second = L->getUniqueExitBlock();
      if (!It->second)
        return UseBB->getParent()->size();
      Loop *Outer = LI.getLoopFor(It->second);
      if (Outer && !Outer->contains(L))
        return UseBB->getParent()->size();
      ++Cost;
      L = Outer;
    }
    return Cost;
  }

  // Each replacement removes one call. Take the first snapshot before even
  // a size-neutral replacement if its PHI may be deferred until LCSSA repair.
  bool reserveGrowth(CallInst *CI, uint64_t Added) {
    if (!Growth && !Added)
      return true;
    if (!Growth)
      Growth.emplace(*CI->getFunction());
    if (Added <= SavedReads + 1) {
      SavedReads = SavedReads + 1 - Added;
      return true;
    }
    Added -= SavedReads + 1;
    if (!Growth->fits(Added, 0))
      return false;
    Growth->charge(Added, 0);
    SavedReads = 0;
    return true;
  }

  Value *getArrayIdentity(Value *V, Instruction *Point) {
    return jeandle::checkArrayIdentity(V, Point, DT, AC);
  }

  struct LengthExpr {
    Value *Length;
    SelectInst *Choice = nullptr;
    unsigned True = 0;
    unsigned False = 0;
  };

  // Only a successful edge of an equality guard supplies a constant fact.
  // Conjunctions on true edges and disjunctions on false edges establish both
  // operands. Other boolean forms are deliberately left to ValueTracking.
  ConstantInt *guardConstant(Value *Cond, bool Taken, Value *Length,
                             unsigned &Budget, unsigned Depth = 0) {
    if (!Budget || Depth == 8)
      return nullptr;
    --Budget;
    if (auto *Cmp = dyn_cast<ICmpInst>(Cond)) {
      if ((Taken && Cmp->getPredicate() == ICmpInst::ICMP_EQ) ||
          (!Taken && Cmp->getPredicate() == ICmpInst::ICMP_NE)) {
        if (Cmp->getOperand(0) == Length)
          return dyn_cast<ConstantInt>(Cmp->getOperand(1));
        if (Cmp->getOperand(1) == Length)
          return dyn_cast<ConstantInt>(Cmp->getOperand(0));
      }
    }
    if (auto *BO = dyn_cast<BinaryOperator>(Cond)) {
      if ((Taken && BO->getOpcode() == Instruction::And) ||
          (!Taken && BO->getOpcode() == Instruction::Or)) {
        if (auto *C = guardConstant(BO->getOperand(0), Taken, Length, Budget,
                                    Depth + 1))
          return C;
        return guardConstant(BO->getOperand(1), Taken, Length, Budget,
                             Depth + 1);
      }
    }
    return nullptr;
  }

  Value *knownLength(Value *Length, Instruction *Use, unsigned &Budget) {
    ConstantRange CR = computeConstantRange(Length, false, true, &AC, Use, &DT);
    if (const APInt *C = CR.getSingleElement())
      return ConstantInt::get(Length->getType(), *C);
    auto *Node = DT.getNode(Use->getParent());
    for (unsigned Depth = 0; Node && Depth != 64;
         ++Depth, Node = Node->getIDom()) {
      if (!Budget)
        break;
      --Budget;
      auto *BI = dyn_cast<BranchInst>(Node->getBlock()->getTerminator());
      if (!BI || !BI->isConditional())
        continue;
      for (unsigned I = 0; I != 2; ++I)
        if (DT.dominates(BasicBlockEdge(BI->getParent(), BI->getSuccessor(I)),
                         Use->getParent()))
          if (auto *C =
                  guardConstant(BI->getCondition(), I == 0, Length, Budget))
            return C;
    }
    return Length;
  }

  bool hasSupportedCycles(Function &F) {
    if (ReducibleCFG)
      return *ReducibleCFG;
    ReducibleCFG = false;
    // LoopInfo does not describe irreducible cycles. Bound the one-time CFG
    // query as well as the receiver slice, and leave such functions alone.
    unsigned Budget = 512;
    for (BasicBlock &BB : F) {
      if (!Budget)
        return false;
      --Budget;
      for (BasicBlock *Succ : successors(&BB)) {
        (void)Succ;
        if (!Budget)
          return false;
        --Budget;
      }
    }
    ReversePostOrderTraversal<const Function *> RPOT(&F);
    ReducibleCFG = !containsIrreducibleCFG<const BasicBlock *>(RPOT, LI);
    return *ReducibleCFG;
  }

  // A visited cycle is not evidence. Every reachable outside source must have
  // an available length, and at least one such source must ground the graph.
  Value *commonLength(Value *Array, Instruction *Use, unsigned &Budget) {
    if (!hasSupportedCycles(*Use->getFunction()))
      return nullptr;
    SmallVector<std::pair<Value *, unsigned>, 16> Pending{{Array, 0}};
    SmallVector<std::pair<Value *, Value *>, 8> Sources;
    SmallPtrSet<Value *, 32> Visited;
    SmallPtrSet<Loop *, 4> CarrierLoops;
    while (!Pending.empty()) {
      auto [V, Depth] = Pending.pop_back_val();
      V = getArrayIdentity(V, Use);
      if (!Visited.insert(V).second)
        continue;
      if (!Budget || Visited.size() > 64 || Depth == 16)
        return nullptr;
      --Budget;
      if (auto *PN = dyn_cast<PHINode>(V)) {
        if (Loop *L = LI.getLoopFor(PN->getParent())) {
          while (L->getParentLoop())
            L = L->getParentLoop();
          CarrierLoops.insert(L);
        }
      }
      if (Value *Length = Available.lookup(V)) {
        Sources.emplace_back(V, Length);
      } else if (auto *PN = dyn_cast<PHINode>(V)) {
        for (Value *Input : PN->incoming_values())
          Pending.emplace_back(Input, Depth + 1);
      } else if (auto *SI = dyn_cast<SelectInst>(V)) {
        if (!jeandle::isProvenDefined(SI->getCondition()))
          return nullptr;
        Pending.emplace_back(SI->getTrueValue(), Depth + 1);
        Pending.emplace_back(SI->getFalseValue(), Depth + 1);
      } else {
        return nullptr;
      }
    }
    Value *Common = nullptr;
    for (auto [Receiver, Length] : Sources) {
      // A backedge denotes an earlier iteration's object. Current-iteration
      // dominance and guards cannot supply that object's historical length.
      // Both the receiver and its evidence must survive every traversed loop.
      for (Loop *L : CarrierLoops) {
        if (!Budget)
          return nullptr;
        --Budget;
        if (!L->isLoopInvariant(Receiver) || !L->isLoopInvariant(Length))
          return nullptr;
      }
      Length = knownLength(Length, Use, Budget);
      if (Common && Common != Length)
        return nullptr;
      Common = Length;
    }
    return Common;
  }

  struct LengthPlan {
    SmallVector<LengthExpr, 8> Exprs;
    SmallDenseMap<Value *, unsigned, 8> Indices;
    unsigned Budget = 512;
    unsigned Selects = 0;
  };

  std::optional<unsigned> planLength(Value *Array, Instruction *Use,
                                     LengthPlan &Plan, unsigned Depth = 0) {
    if (!Plan.Budget || Depth == 16)
      return std::nullopt;
    --Plan.Budget;
    Array = getArrayIdentity(Array, Use);
    if (auto It = Plan.Indices.find(Array); It != Plan.Indices.end())
      return It->second;
    if (Plan.Exprs.size() >= 64)
      return std::nullopt;

    LengthExpr Expr{Available.lookup(Array)};
    if (!Expr.Length) {
      if (auto *SI = dyn_cast<SelectInst>(Array)) {
        if (!jeandle::isProvenDefined(SI->getCondition()))
          return std::nullopt;
        auto T = planLength(SI->getTrueValue(), Use, Plan, Depth + 1);
        if (!T)
          return std::nullopt;
        auto F = planLength(SI->getFalseValue(), Use, Plan, Depth + 1);
        if (!F || Plan.Exprs.size() >= 64)
          return std::nullopt;
        Expr = {nullptr, SI, *T, *F};
        ++Plan.Selects;
      } else {
        if (!isa<PHINode>(Array))
          return std::nullopt;
        Expr.Length = commonLength(Array, Use, Plan.Budget);
        if (!Expr.Length)
          return std::nullopt;
      }
    }
    unsigned Index = Plan.Exprs.size();
    Plan.Indices.insert({Array, Index});
    Plan.Exprs.push_back(Expr);
    return Index;
  }

  Value *relatedLength(CallInst *CI, Value *Array) {
    if (!isa<SelectInst, PHINode>(Array))
      return nullptr;
    LengthPlan Plan;
    auto Root = planLength(Array, CI, Plan);
    if (!Root)
      return nullptr;
    uint64_t Added = Plan.Selects;
    for (LengthExpr &E : Plan.Exprs)
      Added += exitPhiCost(E.Choice ? E.Choice->getCondition() : E.Length,
                           CI->getParent());
    if (!reserveGrowth(CI, Added))
      return nullptr;
    IRBuilder<> Builder(CI);
    for (LengthExpr &E : Plan.Exprs) {
      if (!E.Choice)
        continue;
      Value *T = Plan.Exprs[E.True].Length;
      Value *F = Plan.Exprs[E.False].Length;
      E.Length = T == F ? T
                        : Builder.CreateSelect(E.Choice->getCondition(), T, F,
                                               "array.length");
      // Publish shared subgraphs only in the current dominance scope.
      if (E.Choice != Array)
        Available.insert(E.Choice, E.Length);
    }
    return Plan.Exprs[*Root].Length;
  }

  Value *translateArray(Value *Array, BasicBlock *BB, BasicBlock *Pred) {
    auto *PN = dyn_cast<PHINode>(Array);
    if (!PN || PN->getParent() != BB)
      return Array;
    // A loop-header receiver needs a per-iteration identity proof. Exit PHIs
    // can still be translated when they carry a receiver out of a loop.
    if (LI.isLoopHeader(BB))
      return nullptr;
    return getArrayIdentity(PN->getIncomingValueForBlock(Pred),
                            Pred->getTerminator());
  }

  // Certify the complete backward slice before SSAUpdater can insert PHIs.
  // Each block represents one receiver; conflicting translations fail rather
  // than conflating lengths of different arrays in the same SSA variable.
  bool
  collectAvailable(BasicBlock *UseBB, Value *Array,
                   SmallVectorImpl<std::pair<BasicBlock *, Value *>> &Sources) {
    DenseMap<BasicBlock *, Value *> Arrays;
    SmallVector<BasicBlock *, 16> Worklist;
    unsigned Budget = 512;
    auto AddPredecessors = [&](BasicBlock *BB, Value *Receiver) {
      if (pred_empty(BB))
        return false;
      for (BasicBlock *Pred : predecessors(BB)) {
        if (!Budget)
          return false;
        --Budget;
        Value *Incoming = translateArray(Receiver, BB, Pred);
        if (!Incoming || Pred == UseBB || Pred->isEHPad() ||
            !DT.isReachableFromEntry(Pred))
          return false;
        if (auto *I = dyn_cast<Instruction>(Incoming))
          if (!DT.dominates(I, Pred->getTerminator()))
            return false;
        auto It = Arrays.find(Pred);
        if (It != Arrays.end()) {
          if (It->second != Incoming)
            return false;
          continue;
        }
        if (Arrays.size() >= 64)
          return false;
        Arrays[Pred] = Incoming;
        Worklist.push_back(Pred);
      }
      return true;
    };
    if (!AddPredecessors(UseBB, Array))
      return false;
    for (unsigned Idx = 0; Idx != Worklist.size(); ++Idx) {
      BasicBlock *BB = Worklist[Idx];
      Value *Receiver = Arrays.lookup(BB);
      Value *Length = nullptr;
      for (Instruction &I : reverse(*BB)) {
        if (!Budget)
          return false;
        --Budget;
        CallInst *CI = getArrayLength(I);
        if (!CI || !canReuseLength(*CI))
          continue;
        Value *Operand = CI->getArgOperand(0);
        if ((CI->paramHasAttr(0, Attribute::NoUndef) ||
             jeandle::isProvenDefined(Operand)) &&
            getArrayIdentity(Operand, CI) == Receiver) {
          Length = CI;
          break;
        }
      }
      if (Length) {
        Sources.emplace_back(BB, Length);
      } else if (!AddPredecessors(BB, Receiver)) {
        return false;
      }
    }
    // Cycles are allowed only after all their incoming paths are certified.
    // Every visited block is reachable from entry, and an entry without a
    // source fails above, so a cycle cannot support its own initial value.
    return !Sources.empty();
  }

  Value *mergeAvailable(CallInst *CI, Value *Array) {
    BasicBlock *BB = CI->getParent();
    if (BB->isEHPad() || pred_empty(BB))
      return nullptr;
    SmallVector<std::pair<BasicBlock *, Value *>, 8> Sources;
    if (!collectAvailable(BB, Array, Sources))
      return nullptr;
    if (!Growth)
      Growth.emplace(*CI->getFunction());
    SmallVector<PHINode *, 4> Inserted;
    SSAUpdater SSA(&Inserted);
    SSA.Initialize(CI->getType(), "array.length");
    for (auto [SourceBB, Length] : Sources)
      SSA.AddAvailableValue(SourceBB, Length);
    Value *Length = SSA.GetValueInMiddleOfBlock(BB);
    uint64_t Added = Inserted.size() + exitPhiCost(Length, BB);
    for (PHINode *PN : Inserted)
      for (Use &U : PN->incoming_values())
        Added += exitPhiCost(U.get(), PN->getIncomingBlock(U));
    if (reserveGrowth(CI, Added))
      return Length;

    // Only the new PHIs can use one another until the read is replaced.
    for (PHINode *PN : Inserted)
      PN->dropAllReferences();
    for (PHINode *PN : Inserted)
      PN->eraseFromParent();
    return nullptr;
  }

public:
  LengthCSE(DominatorTree &DT, LoopInfo &LI, AssumptionCache &AC)
      : DT(DT), LI(LI), AC(AC) {}

  bool visit(DomTreeNode *Node, unsigned Depth = 0) {
    if (Depth == 256)
      return false;
    ScopedHashTableScope<Value *, Value *> Scope(Available);
    bool Changed = false;
    for (Instruction &I : make_early_inc_range(*Node->getBlock())) {
      CallInst *CI = getArrayLength(I);
      if (!CI)
        continue;
      Value *Operand = CI->getArgOperand(0);
      // Without noundef each use may choose a different array.
      if (!CI->paramHasAttr(0, Attribute::NoUndef) &&
          !jeandle::isProvenDefined(Operand))
        continue;
      Value *Array = getArrayIdentity(Operand, CI);
      Value *Earlier = Available.lookup(Array);
      if (Earlier) {
        if (!reserveGrowth(CI, exitPhiCost(Earlier, CI->getParent())))
          Earlier = nullptr;
      } else if (MergeAttempts++ < 128) {
        Earlier = relatedLength(CI, Array);
        if (!Earlier)
          Earlier = mergeAvailable(CI, Array);
      }
      if (Earlier) {
        Available.insert(Array, Earlier);
        CI->replaceAllUsesWith(Earlier);
        CI->eraseFromParent();
        Changed = true;
      } else if (canReuseLength(*CI)) {
        Available.insert(Array, CI);
      }
    }
    for (DomTreeNode *Child : *Node)
      Changed |= visit(Child, Depth + 1);
    return Changed;
  }
};

} // namespace

PreservedAnalyses ArrayLengthOptimization::run(Function &F,
                                               FunctionAnalysisManager &FAM) {
  if (F.isDeclaration() || !F.getParent()->getNamedMetadata(
                               jeandle::Metadata::JavaMethodCompilation))
    return PreservedAnalyses::all();

  auto &DT = FAM.getResult<DominatorTreeAnalysis>(F);
  auto &LI = FAM.getResult<LoopAnalysis>(F);
  auto &AC = FAM.getResult<AssumptionAnalysis>(F);
  const auto *CB = jeandle::getVMCallbacks();
  bool CanQueryTypes = CB && CB->ElementBasicTypeOfArrayKlass &&
                       CB->IsSubtype && CB->GetSecondarySupers &&
                       CB->IsEffectivelyFinal && CB->IsInterface &&
                       CB->GetCommonSuperKlass;
  bool Changed = false;
  // Visit inner loops first so a length may subsequently move past an outer
  // loop as well. Neither motion nor CSE changes CFG or array identity.
  SmallVector<Loop *, 8> Loops = LI.getLoopsInPreorder();
  for (Loop *L : reverse(Loops)) {
    BasicBlock *Preheader = L->getLoopPreheader();
    if (!Preheader)
      continue;
    Instruction *InsertPt = Preheader->getTerminator();
    DenseMap<Value *, bool> ArrayTypes;
    DenseMap<Value *, bool> GuardedFields;
    for (BasicBlock *BB : L->blocks()) {
      for (Instruction &I : make_early_inc_range(*BB)) {
        CallInst *CI = getArrayLength(I);
        if (!CI)
          continue;
        Value *Array = CI->getArgOperand(0);
        if (!L->isLoopInvariant(Array) || !DT.dominates(Array, InsertPt))
          continue;
        bool Safe =
            bool(jeandle::knownDefinedNonNull(Array, InsertPt, DT, AC, LI));
        // A checkcast inside the loop can establish the array type only on
        // the path to this use. Speculation needs that fact at the preheader.
        if (Safe && !isGuaranteedToExecuteForEveryIteration(CI, L)) {
          auto [It, Inserted] = ArrayTypes.try_emplace(Array, false);
          if (Inserted && CanQueryTypes) {
            LVINullEdgeOracle IsNullEdge{FAM.getResult<LazyValueAnalysis>(F)};
            auto Type = jeandle::getJavaType(Array, &DT, InsertPt, IsNullEdge);
            It->second = jeandle::elementTypeForArrayKlass(Type.Klass) !=
                         jeandle::JBasicType::Count;
          }
          Safe = It->second;
        }
        if (!Safe) {
          auto [It, Inserted] = GuardedFields.try_emplace(Array, false);
          if (Inserted)
            It->second = isGuardedArrayField(Array, Preheader, DT, AC, LI, CB);
          if (!It->second)
            continue;
        }
        moveLength(CI, InsertPt);
        Changed = true;
      }
    }
  }
  if (CanQueryTypes)
    Changed |= hoistRepeatedLengths(F, FAM, DT, LI, AC);
  Changed |= LengthCSE(DT, LI, AC).visit(DT.getRootNode());
  if (!Changed)
    return PreservedAnalyses::all();
  // Reusing a length can introduce uses across loop boundaries, including
  // through several nested loops. CFG and dominance remain unchanged.
  for (Loop *L : LI)
    formLCSSARecursively(*L, DT, &LI, nullptr);
  PreservedAnalyses PA;
  PA.preserveSet<CFGAnalyses>();
  return PA;
}
