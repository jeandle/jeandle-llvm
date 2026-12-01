set(LLVM_LINK_COMPONENTS
  Analysis
  AsmParser
  Core
  Jeandle
  JeandleTransforms
  Passes
  Scalar
  TransformUtils
  )

add_llvm_unittest(JeandleTransformsTests
  AtomicMergedStoreGuardTest.cpp
  PartialEscapeIterativeTest.cpp
  )
