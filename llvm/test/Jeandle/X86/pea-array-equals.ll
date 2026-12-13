; RUN: opt -S -verify-each -passes='require<partial-escape-analysis>,partial-escape-transform' -jeandle-vm-callback-log=%S/../partial-escape/Inputs/primitive-copy-windows.cblog %s -o %t
; RUN: FileCheck %s --check-prefix=PEA < %t
; RUN: opt -S -verify-each -passes='default<O3>' -mcpu=icelake-server %t | FileCheck %s --check-prefix=SLP
;
; PEA-LABEL: @checked_payload(
; PEA-NOT: @jeandle.new_array
; PEA-NOT: select i1 {{.*}}, ptr
; PEA-NOT: @jeandle.memcmp
; PEA: ret i32
;
; SLP-LABEL: @checked_payload(
; SLP-DAG: load <8 x i64>, ptr %src
; SLP-DAG: load <8 x i64>, ptr addrspace(1) %real
; SLP: icmp ne <8 x i64>
; SLP: ret i32

target datalayout = "e-p:64:64-p1:64:64"
target triple = "x86_64-unknown-linux-gnu"
declare hotspotcc ptr addrspace(1) @jeandle.new_array(ptr, i32, i32, i32, i32, i1, i1)
declare hotspotcc i32 @jeandle.memcmp(ptr addrspace(1), ptr addrspace(1), i64)
!java-method-compilation = !{}
!0 = !{}
define i32 @checked_payload(ptr addrspace(1) noalias noundef dereferenceable(64) %real, ptr noalias noundef dereferenceable(64) %src) gc "hotspotgc" {
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 64, i32 80, i32 16, i32 100, i1 false, i1 false)
  %q0 = getelementptr i64, ptr %src, i64 0
  %v0 = load i64, ptr %q0, align 1, !noundef !0
  %p0 = getelementptr i8, ptr addrspace(1) %a, i64 16
  store i64 %v0, ptr addrspace(1) %p0, align 1
  %q1 = getelementptr i64, ptr %src, i64 1
  %v1 = load i64, ptr %q1, align 1, !noundef !0
  %p1 = getelementptr i8, ptr addrspace(1) %a, i64 24
  store i64 %v1, ptr addrspace(1) %p1, align 1
  %q2 = getelementptr i64, ptr %src, i64 2
  %v2 = load i64, ptr %q2, align 1, !noundef !0
  %p2 = getelementptr i8, ptr addrspace(1) %a, i64 32
  store i64 %v2, ptr addrspace(1) %p2, align 1
  %q3 = getelementptr i64, ptr %src, i64 3
  %v3 = load i64, ptr %q3, align 1, !noundef !0
  %p3 = getelementptr i8, ptr addrspace(1) %a, i64 40
  store i64 %v3, ptr addrspace(1) %p3, align 1
  %q4 = getelementptr i64, ptr %src, i64 4
  %v4 = load i64, ptr %q4, align 1, !noundef !0
  %p4 = getelementptr i8, ptr addrspace(1) %a, i64 48
  store i64 %v4, ptr addrspace(1) %p4, align 1
  %q5 = getelementptr i64, ptr %src, i64 5
  %v5 = load i64, ptr %q5, align 1, !noundef !0
  %p5 = getelementptr i8, ptr addrspace(1) %a, i64 56
  store i64 %v5, ptr addrspace(1) %p5, align 1
  %q6 = getelementptr i64, ptr %src, i64 6
  %v6 = load i64, ptr %q6, align 1, !noundef !0
  %p6 = getelementptr i8, ptr addrspace(1) %a, i64 64
  store i64 %v6, ptr addrspace(1) %p6, align 1
  %q7 = getelementptr i64, ptr %src, i64 7
  %v7 = load i64, ptr %q7, align 1, !noundef !0
  %p7 = getelementptr i8, ptr addrspace(1) %a, i64 72
  store i64 %v7, ptr addrspace(1) %p7, align 1
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %p0, ptr addrspace(1) %real, i64 64) "jeandle.memcmp.validated"
  ret i32 %r
}

; A temporary key initialized by repeatedly reading four volatile byte fields.
; The seq_cst loads stay separate. Independent bastores still allow a single
; wide comparison against the concrete array, even with possibly poison input.
; PEA-LABEL: @checked_bytes(
; PEA-NOT: @jeandle.new_array
; PEA-NOT: shl
; PEA: [[V:%.*]] = load i8, ptr addrspace(1) %real, align 1
; PEA: [[EQ:%.*]] = icmp eq i8 %v0, [[V]]
; PEA: [[SAFE:%.*]] = freeze i1 [[EQ]]
; PEA-NOT: select
; PEA-NOT: shl
; PEA: and i1 [[SAFE]],
; PEA-NOT: @jeandle.memcmp
; PEA-NOT: select
; PEA: ret i32
;
; SLP-LABEL: @checked_bytes(
; SLP-COUNT-64: load atomic i8, ptr addrspace(1) {{%.*}} seq_cst
; SLP: load <64 x i8>, ptr addrspace(1) %real
; SLP: [[NE:%.*]] = icmp ne <64 x i8>
; SLP: [[MASK:%.*]] = bitcast <64 x i1> [[NE]] to i64
; SLP: icmp ne i64 [[MASK]], 0
define i32 @checked_bytes(ptr addrspace(1) %real, ptr addrspace(1) %src, i32 %length) gc "hotspotgc" {
  %a = call hotspotcc ptr addrspace(1) @jeandle.new_array(ptr inttoptr (i64 10001 to ptr), i32 64, i32 80, i32 16, i32 100, i1 false, i1 false)
  %q0 = getelementptr i8, ptr addrspace(1) %src, i64 0
  %v0 = load atomic i8, ptr addrspace(1) %q0 seq_cst, align 1
  %p0 = getelementptr i8, ptr addrspace(1) %a, i64 16
  store atomic i8 %v0, ptr addrspace(1) %p0 unordered, align 1
  %q1 = getelementptr i8, ptr addrspace(1) %src, i64 1
  %v1 = load atomic i8, ptr addrspace(1) %q1 seq_cst, align 1
  %p1 = getelementptr i8, ptr addrspace(1) %a, i64 17
  store atomic i8 %v1, ptr addrspace(1) %p1 unordered, align 1
  %q2 = getelementptr i8, ptr addrspace(1) %src, i64 2
  %v2 = load atomic i8, ptr addrspace(1) %q2 seq_cst, align 1
  %p2 = getelementptr i8, ptr addrspace(1) %a, i64 18
  store atomic i8 %v2, ptr addrspace(1) %p2 unordered, align 1
  %q3 = getelementptr i8, ptr addrspace(1) %src, i64 3
  %v3 = load atomic i8, ptr addrspace(1) %q3 seq_cst, align 1
  %p3 = getelementptr i8, ptr addrspace(1) %a, i64 19
  store atomic i8 %v3, ptr addrspace(1) %p3 unordered, align 1
  %v4 = load atomic i8, ptr addrspace(1) %q0 seq_cst, align 1
  %p4 = getelementptr i8, ptr addrspace(1) %a, i64 20
  store atomic i8 %v4, ptr addrspace(1) %p4 unordered, align 1
  %v5 = load atomic i8, ptr addrspace(1) %q1 seq_cst, align 1
  %p5 = getelementptr i8, ptr addrspace(1) %a, i64 21
  store atomic i8 %v5, ptr addrspace(1) %p5 unordered, align 1
  %v6 = load atomic i8, ptr addrspace(1) %q2 seq_cst, align 1
  %p6 = getelementptr i8, ptr addrspace(1) %a, i64 22
  store atomic i8 %v6, ptr addrspace(1) %p6 unordered, align 1
  %v7 = load atomic i8, ptr addrspace(1) %q3 seq_cst, align 1
  %p7 = getelementptr i8, ptr addrspace(1) %a, i64 23
  store atomic i8 %v7, ptr addrspace(1) %p7 unordered, align 1
  %v8 = load atomic i8, ptr addrspace(1) %q0 seq_cst, align 1
  %p8 = getelementptr i8, ptr addrspace(1) %a, i64 24
  store atomic i8 %v8, ptr addrspace(1) %p8 unordered, align 1
  %v9 = load atomic i8, ptr addrspace(1) %q1 seq_cst, align 1
  %p9 = getelementptr i8, ptr addrspace(1) %a, i64 25
  store atomic i8 %v9, ptr addrspace(1) %p9 unordered, align 1
  %v10 = load atomic i8, ptr addrspace(1) %q2 seq_cst, align 1
  %p10 = getelementptr i8, ptr addrspace(1) %a, i64 26
  store atomic i8 %v10, ptr addrspace(1) %p10 unordered, align 1
  %v11 = load atomic i8, ptr addrspace(1) %q3 seq_cst, align 1
  %p11 = getelementptr i8, ptr addrspace(1) %a, i64 27
  store atomic i8 %v11, ptr addrspace(1) %p11 unordered, align 1
  %v12 = load atomic i8, ptr addrspace(1) %q0 seq_cst, align 1
  %p12 = getelementptr i8, ptr addrspace(1) %a, i64 28
  store atomic i8 %v12, ptr addrspace(1) %p12 unordered, align 1
  %v13 = load atomic i8, ptr addrspace(1) %q1 seq_cst, align 1
  %p13 = getelementptr i8, ptr addrspace(1) %a, i64 29
  store atomic i8 %v13, ptr addrspace(1) %p13 unordered, align 1
  %v14 = load atomic i8, ptr addrspace(1) %q2 seq_cst, align 1
  %p14 = getelementptr i8, ptr addrspace(1) %a, i64 30
  store atomic i8 %v14, ptr addrspace(1) %p14 unordered, align 1
  %v15 = load atomic i8, ptr addrspace(1) %q3 seq_cst, align 1
  %p15 = getelementptr i8, ptr addrspace(1) %a, i64 31
  store atomic i8 %v15, ptr addrspace(1) %p15 unordered, align 1
  %v16 = load atomic i8, ptr addrspace(1) %q0 seq_cst, align 1
  %p16 = getelementptr i8, ptr addrspace(1) %a, i64 32
  store atomic i8 %v16, ptr addrspace(1) %p16 unordered, align 1
  %v17 = load atomic i8, ptr addrspace(1) %q1 seq_cst, align 1
  %p17 = getelementptr i8, ptr addrspace(1) %a, i64 33
  store atomic i8 %v17, ptr addrspace(1) %p17 unordered, align 1
  %v18 = load atomic i8, ptr addrspace(1) %q2 seq_cst, align 1
  %p18 = getelementptr i8, ptr addrspace(1) %a, i64 34
  store atomic i8 %v18, ptr addrspace(1) %p18 unordered, align 1
  %v19 = load atomic i8, ptr addrspace(1) %q3 seq_cst, align 1
  %p19 = getelementptr i8, ptr addrspace(1) %a, i64 35
  store atomic i8 %v19, ptr addrspace(1) %p19 unordered, align 1
  %v20 = load atomic i8, ptr addrspace(1) %q0 seq_cst, align 1
  %p20 = getelementptr i8, ptr addrspace(1) %a, i64 36
  store atomic i8 %v20, ptr addrspace(1) %p20 unordered, align 1
  %v21 = load atomic i8, ptr addrspace(1) %q1 seq_cst, align 1
  %p21 = getelementptr i8, ptr addrspace(1) %a, i64 37
  store atomic i8 %v21, ptr addrspace(1) %p21 unordered, align 1
  %v22 = load atomic i8, ptr addrspace(1) %q2 seq_cst, align 1
  %p22 = getelementptr i8, ptr addrspace(1) %a, i64 38
  store atomic i8 %v22, ptr addrspace(1) %p22 unordered, align 1
  %v23 = load atomic i8, ptr addrspace(1) %q3 seq_cst, align 1
  %p23 = getelementptr i8, ptr addrspace(1) %a, i64 39
  store atomic i8 %v23, ptr addrspace(1) %p23 unordered, align 1
  %v24 = load atomic i8, ptr addrspace(1) %q0 seq_cst, align 1
  %p24 = getelementptr i8, ptr addrspace(1) %a, i64 40
  store atomic i8 %v24, ptr addrspace(1) %p24 unordered, align 1
  %v25 = load atomic i8, ptr addrspace(1) %q1 seq_cst, align 1
  %p25 = getelementptr i8, ptr addrspace(1) %a, i64 41
  store atomic i8 %v25, ptr addrspace(1) %p25 unordered, align 1
  %v26 = load atomic i8, ptr addrspace(1) %q2 seq_cst, align 1
  %p26 = getelementptr i8, ptr addrspace(1) %a, i64 42
  store atomic i8 %v26, ptr addrspace(1) %p26 unordered, align 1
  %v27 = load atomic i8, ptr addrspace(1) %q3 seq_cst, align 1
  %p27 = getelementptr i8, ptr addrspace(1) %a, i64 43
  store atomic i8 %v27, ptr addrspace(1) %p27 unordered, align 1
  %v28 = load atomic i8, ptr addrspace(1) %q0 seq_cst, align 1
  %p28 = getelementptr i8, ptr addrspace(1) %a, i64 44
  store atomic i8 %v28, ptr addrspace(1) %p28 unordered, align 1
  %v29 = load atomic i8, ptr addrspace(1) %q1 seq_cst, align 1
  %p29 = getelementptr i8, ptr addrspace(1) %a, i64 45
  store atomic i8 %v29, ptr addrspace(1) %p29 unordered, align 1
  %v30 = load atomic i8, ptr addrspace(1) %q2 seq_cst, align 1
  %p30 = getelementptr i8, ptr addrspace(1) %a, i64 46
  store atomic i8 %v30, ptr addrspace(1) %p30 unordered, align 1
  %v31 = load atomic i8, ptr addrspace(1) %q3 seq_cst, align 1
  %p31 = getelementptr i8, ptr addrspace(1) %a, i64 47
  store atomic i8 %v31, ptr addrspace(1) %p31 unordered, align 1
  %v32 = load atomic i8, ptr addrspace(1) %q0 seq_cst, align 1
  %p32 = getelementptr i8, ptr addrspace(1) %a, i64 48
  store atomic i8 %v32, ptr addrspace(1) %p32 unordered, align 1
  %v33 = load atomic i8, ptr addrspace(1) %q1 seq_cst, align 1
  %p33 = getelementptr i8, ptr addrspace(1) %a, i64 49
  store atomic i8 %v33, ptr addrspace(1) %p33 unordered, align 1
  %v34 = load atomic i8, ptr addrspace(1) %q2 seq_cst, align 1
  %p34 = getelementptr i8, ptr addrspace(1) %a, i64 50
  store atomic i8 %v34, ptr addrspace(1) %p34 unordered, align 1
  %v35 = load atomic i8, ptr addrspace(1) %q3 seq_cst, align 1
  %p35 = getelementptr i8, ptr addrspace(1) %a, i64 51
  store atomic i8 %v35, ptr addrspace(1) %p35 unordered, align 1
  %v36 = load atomic i8, ptr addrspace(1) %q0 seq_cst, align 1
  %p36 = getelementptr i8, ptr addrspace(1) %a, i64 52
  store atomic i8 %v36, ptr addrspace(1) %p36 unordered, align 1
  %v37 = load atomic i8, ptr addrspace(1) %q1 seq_cst, align 1
  %p37 = getelementptr i8, ptr addrspace(1) %a, i64 53
  store atomic i8 %v37, ptr addrspace(1) %p37 unordered, align 1
  %v38 = load atomic i8, ptr addrspace(1) %q2 seq_cst, align 1
  %p38 = getelementptr i8, ptr addrspace(1) %a, i64 54
  store atomic i8 %v38, ptr addrspace(1) %p38 unordered, align 1
  %v39 = load atomic i8, ptr addrspace(1) %q3 seq_cst, align 1
  %p39 = getelementptr i8, ptr addrspace(1) %a, i64 55
  store atomic i8 %v39, ptr addrspace(1) %p39 unordered, align 1
  %v40 = load atomic i8, ptr addrspace(1) %q0 seq_cst, align 1
  %p40 = getelementptr i8, ptr addrspace(1) %a, i64 56
  store atomic i8 %v40, ptr addrspace(1) %p40 unordered, align 1
  %v41 = load atomic i8, ptr addrspace(1) %q1 seq_cst, align 1
  %p41 = getelementptr i8, ptr addrspace(1) %a, i64 57
  store atomic i8 %v41, ptr addrspace(1) %p41 unordered, align 1
  %v42 = load atomic i8, ptr addrspace(1) %q2 seq_cst, align 1
  %p42 = getelementptr i8, ptr addrspace(1) %a, i64 58
  store atomic i8 %v42, ptr addrspace(1) %p42 unordered, align 1
  %v43 = load atomic i8, ptr addrspace(1) %q3 seq_cst, align 1
  %p43 = getelementptr i8, ptr addrspace(1) %a, i64 59
  store atomic i8 %v43, ptr addrspace(1) %p43 unordered, align 1
  %v44 = load atomic i8, ptr addrspace(1) %q0 seq_cst, align 1
  %p44 = getelementptr i8, ptr addrspace(1) %a, i64 60
  store atomic i8 %v44, ptr addrspace(1) %p44 unordered, align 1
  %v45 = load atomic i8, ptr addrspace(1) %q1 seq_cst, align 1
  %p45 = getelementptr i8, ptr addrspace(1) %a, i64 61
  store atomic i8 %v45, ptr addrspace(1) %p45 unordered, align 1
  %v46 = load atomic i8, ptr addrspace(1) %q2 seq_cst, align 1
  %p46 = getelementptr i8, ptr addrspace(1) %a, i64 62
  store atomic i8 %v46, ptr addrspace(1) %p46 unordered, align 1
  %v47 = load atomic i8, ptr addrspace(1) %q3 seq_cst, align 1
  %p47 = getelementptr i8, ptr addrspace(1) %a, i64 63
  store atomic i8 %v47, ptr addrspace(1) %p47 unordered, align 1
  %v48 = load atomic i8, ptr addrspace(1) %q0 seq_cst, align 1
  %p48 = getelementptr i8, ptr addrspace(1) %a, i64 64
  store atomic i8 %v48, ptr addrspace(1) %p48 unordered, align 1
  %v49 = load atomic i8, ptr addrspace(1) %q1 seq_cst, align 1
  %p49 = getelementptr i8, ptr addrspace(1) %a, i64 65
  store atomic i8 %v49, ptr addrspace(1) %p49 unordered, align 1
  %v50 = load atomic i8, ptr addrspace(1) %q2 seq_cst, align 1
  %p50 = getelementptr i8, ptr addrspace(1) %a, i64 66
  store atomic i8 %v50, ptr addrspace(1) %p50 unordered, align 1
  %v51 = load atomic i8, ptr addrspace(1) %q3 seq_cst, align 1
  %p51 = getelementptr i8, ptr addrspace(1) %a, i64 67
  store atomic i8 %v51, ptr addrspace(1) %p51 unordered, align 1
  %v52 = load atomic i8, ptr addrspace(1) %q0 seq_cst, align 1
  %p52 = getelementptr i8, ptr addrspace(1) %a, i64 68
  store atomic i8 %v52, ptr addrspace(1) %p52 unordered, align 1
  %v53 = load atomic i8, ptr addrspace(1) %q1 seq_cst, align 1
  %p53 = getelementptr i8, ptr addrspace(1) %a, i64 69
  store atomic i8 %v53, ptr addrspace(1) %p53 unordered, align 1
  %v54 = load atomic i8, ptr addrspace(1) %q2 seq_cst, align 1
  %p54 = getelementptr i8, ptr addrspace(1) %a, i64 70
  store atomic i8 %v54, ptr addrspace(1) %p54 unordered, align 1
  %v55 = load atomic i8, ptr addrspace(1) %q3 seq_cst, align 1
  %p55 = getelementptr i8, ptr addrspace(1) %a, i64 71
  store atomic i8 %v55, ptr addrspace(1) %p55 unordered, align 1
  %v56 = load atomic i8, ptr addrspace(1) %q0 seq_cst, align 1
  %p56 = getelementptr i8, ptr addrspace(1) %a, i64 72
  store atomic i8 %v56, ptr addrspace(1) %p56 unordered, align 1
  %v57 = load atomic i8, ptr addrspace(1) %q1 seq_cst, align 1
  %p57 = getelementptr i8, ptr addrspace(1) %a, i64 73
  store atomic i8 %v57, ptr addrspace(1) %p57 unordered, align 1
  %v58 = load atomic i8, ptr addrspace(1) %q2 seq_cst, align 1
  %p58 = getelementptr i8, ptr addrspace(1) %a, i64 74
  store atomic i8 %v58, ptr addrspace(1) %p58 unordered, align 1
  %v59 = load atomic i8, ptr addrspace(1) %q3 seq_cst, align 1
  %p59 = getelementptr i8, ptr addrspace(1) %a, i64 75
  store atomic i8 %v59, ptr addrspace(1) %p59 unordered, align 1
  %v60 = load atomic i8, ptr addrspace(1) %q0 seq_cst, align 1
  %p60 = getelementptr i8, ptr addrspace(1) %a, i64 76
  store atomic i8 %v60, ptr addrspace(1) %p60 unordered, align 1
  %v61 = load atomic i8, ptr addrspace(1) %q1 seq_cst, align 1
  %p61 = getelementptr i8, ptr addrspace(1) %a, i64 77
  store atomic i8 %v61, ptr addrspace(1) %p61 unordered, align 1
  %v62 = load atomic i8, ptr addrspace(1) %q2 seq_cst, align 1
  %p62 = getelementptr i8, ptr addrspace(1) %a, i64 78
  store atomic i8 %v62, ptr addrspace(1) %p62 unordered, align 1
  %v63 = load atomic i8, ptr addrspace(1) %q3 seq_cst, align 1
  %p63 = getelementptr i8, ptr addrspace(1) %a, i64 79
  store atomic i8 %v63, ptr addrspace(1) %p63 unordered, align 1
  %match = icmp eq i32 %length, 64
  br i1 %match, label %compare, label %different

different:
  ret i32 1

compare:
  %r = call hotspotcc i32 @jeandle.memcmp(ptr addrspace(1) %p0, ptr addrspace(1) %real, i64 64) "jeandle.memcmp.validated"
  ret i32 %r
}
