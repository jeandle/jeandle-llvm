@jeandle.personality = global ptr null

define available_externally hotspotcc ptr addrspace(1) @identity(ptr addrspace(1) %receiver) #0 gc "hotspotgc" personality ptr @jeandle.personality {
entry:
  ret ptr addrspace(1) %receiver
}

define available_externally hotspotcc i32 @resolved_target(ptr addrspace(1) %receiver) #1 gc "hotspotgc" personality ptr @jeandle.personality {
entry:
  ret i32 42
}

attributes #0 = { "java-method"="101" }
attributes #1 = { "java-method"="201" }

!java-method-compilation = !{}
