# Jeandle
if ("X86" IN_LIST LLVM_TARGETS_TO_BUILD)
  add_compile_definitions(JEANDLE_HAS_X86)
  include_directories(
    ${LLVM_MAIN_SRC_DIR}/lib/Target/X86
    ${LLVM_BINARY_DIR}/lib/Target/X86
    )
  set(jeandle_target_deps X86CommonTableGen)
endif()

add_llvm_component_library(LLVMJeandle
  CodeGen.cpp
  Jeandle.cpp
  Pipeline.cpp

  ADDITIONAL_HEADER_DIRS
  ${LLVM_MAIN_INCLUDE_DIR}/llvm/Jeandle

  DEPENDS
  ${jeandle_target_deps}

  LINK_COMPONENTS
  Analysis
  CodeGen
  JeandleTransforms
  Core
  InstCombine
  Passes
  Scalar
  Support
  )
