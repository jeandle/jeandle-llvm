@jeandle.personality = global ptr null
define available_externally hotspotcc i32 @resolved_target(ptr addrspace(1) %receiver) #0 gc "hotspotgc" personality ptr @jeandle.personality {
entry:
  ret i32 42
}
attributes #0 = { "java-method"="201" }
!java-method-compilation = !{}
