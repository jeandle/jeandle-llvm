//===- OopCast.h - Scalar Java reference conversions ----------------------===//
//
// Copyright (c) 2026, the Jeandle-LLVM Authors. All Rights Reserved.
//
// Part of the Jeandle-LLVM project, under the Apache License v2.0 with LLVM
// Exceptions. See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#ifndef LLVM_IR_JEANDLE_OOPCAST_H
#define LLVM_IR_JEANDLE_OOPCAST_H

#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/Jeandle/JeandleUtils.h"

#include <optional>

namespace llvm::jeandle {

inline bool isOopCast(Type *From, Type *To) {
  return (isWideOopType(From) && isNarrowOopType(To)) ||
         (isNarrowOopType(From) && isWideOopType(To));
}

/// A nullable Java reference is passed by value, including when its narrow
/// encoding is zero. It cannot carry an indirect argument ABI.
inline bool hasNullableOopParameter(const Function &F) {
  return F.arg_size() == 1 && !F.getArg(0)->hasPointeeInMemoryValueAttr() &&
         !F.hasParamAttribute(0, llvm::Attribute::NonNull) &&
         !F.getParamDereferenceableBytes(0);
}

/// Match the ordinary, null-preserving JavaOp after cast expansion.
inline Value *getOopConversionInput(const CallBase &Call) {
  const Function *F = Call.getCalledFunction();
  if (!F || !isa<CallInst>(Call) || F->isVarArg() || Call.arg_size() != 1 ||
      Call.getFunctionType() != F->getFunctionType() ||
      Call.getCallingConv() != CallingConv::Hotspot_JIT ||
      F->getCallingConv() != CallingConv::Hotspot_JIT ||
      !hasNullableOopParameter(*F) || !F->doesNotThrow() ||
      Call.isMustTailCall() || Call.hasOperandBundles() ||
      Call.paramHasAttr(0, llvm::Attribute::NonNull) ||
      Call.hasRetAttr(llvm::Attribute::NonNull) ||
      Call.paramHasAttr(0, llvm::Attribute::Dereferenceable) ||
      Call.getParamByRefType(0) || Call.getParamByValType(0) ||
      Call.getParamInAllocaType(0) || Call.getParamPreallocatedType(0) ||
      Call.getParamStructRetType(0) || Call.getRetDereferenceableBytes() ||
      !F->hasFnAttribute("gc-leaf-function") ||
      !F->hasFnAttribute(Attribute::LowerPhase) ||
      F->getFnAttribute(Attribute::LowerPhase).getValueAsString() != "9")
    return nullptr;
  Value *Input = Call.getArgOperand(0);
  if (!isOopCast(Input->getType(), Call.getType()) ||
      F->getName() != (isWideOopType(Call.getType())
                           ? "jeandle.decode_heap_oop"
                           : "jeandle.encode_heap_oop"))
    return nullptr;
  return Input;
}

/// The method compilation determines the encoding for its JavaOp templates.
inline bool moduleUsesCompressedOops(const Module &M) {
  const NamedMDNode *Mode = M.getNamedMetadata(Metadata::JavaMethodCompilation);
  if (!Mode)
    return false;
  if (Mode->getNumOperands() == 1) {
    const MDNode *Record = Mode->getOperand(0);
    if (Record->getNumOperands() >= 1)
      if (auto *Flag =
              mdconst::dyn_extract_or_null<ConstantInt>(Record->getOperand(0)))
        if (Flag->getType()->isIntegerTy(1))
          return !Flag->isZero();
  }
  // Older compilations record the encoding only on their Java methods.
  return llvm::any_of(M, [](const Function &F) {
    return isJeandleJavaMethod(F) &&
           F.hasFnAttribute(Attribute::UseCompressedOops);
  });
}

/// All functions in a method compilation share its reference encoding.
/// Runtime stubs have no compilation record and describe their own ABI.
inline bool functionUsesCompressedOops(const Function &F) {
  const Module &M = *F.getParent();
  if (M.getNamedMetadata(Metadata::JavaMethodCompilation))
    return moduleUsesCompressedOops(M);
  return F.hasFnAttribute(Attribute::UseCompressedOops);
}

/// The second flag of the compilation record says whether the heap base is
/// zero, i.e. whether decoding a reference adds a base register. It is
/// unknown for compilations that recorded only the compressed encoding.
inline std::optional<bool> moduleHasZeroHeapBase(const Module &M) {
  const NamedMDNode *Mode = M.getNamedMetadata(Metadata::JavaMethodCompilation);
  if (!Mode || Mode->getNumOperands() != 1)
    return std::nullopt;
  const MDNode *Record = Mode->getOperand(0);
  if (Record->getNumOperands() < 2)
    return std::nullopt;
  auto *Flag = mdconst::dyn_extract_or_null<ConstantInt>(Record->getOperand(1));
  if (!Flag || !Flag->getType()->isIntegerTy(1))
    return std::nullopt;
  return !Flag->isZero();
}

/// Construct a cast at a known Java reference storage boundary.
inline Value *createOopCast(IRBuilderBase &Builder, Value *V, Type *DestTy,
                            const Twine &Name = "") {
  if (V->getType() == DestTy)
    return V;
  assert(isOopCast(V->getType(), DestTy) && "expected a scalar oop cast");
  if (isa<ConstantPointerNull>(V))
    return ConstantPointerNull::get(cast<PointerType>(DestTy));
  return Builder.CreateAddrSpaceCast(V, DestTy, Name);
}

/// The old reference read from a Java heap slot by getAndSetReference or
/// compareAndExchangeReference.
/// The second cmpxchg component is its success bit.
inline bool isJavaHeapAtomicOop(Value *V) {
  if (!isJavaOopType(V->getType()))
    return false;
  if (auto *Xchg = dyn_cast<AtomicRMWInst>(V))
    return Xchg->getOperation() == AtomicRMWInst::Xchg &&
           Xchg->getPointerAddressSpace() == AddrSpace::JavaHeapAddrSpace;
  auto *Old = dyn_cast<ExtractValueInst>(V);
  if (!Old || Old->getIndices().size() != 1 || Old->getIndices()[0] != 0)
    return false;
  auto *CX = dyn_cast<AtomicCmpXchgInst>(Old->getAggregateOperand());
  return CX && CX->getPointerAddressSpace() == AddrSpace::JavaHeapAddrSpace;
}

/// Whether V originates at a Java object reference boundary. Derived heap
/// addresses also have AS1, but need not have a valid narrow encoding.
bool isJavaOopBase(Value *V);

} // namespace llvm::jeandle

#endif // LLVM_IR_JEANDLE_OOPCAST_H
