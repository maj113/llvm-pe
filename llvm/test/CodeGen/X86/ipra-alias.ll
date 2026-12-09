; RUN: llc -mtriple=x86_64-unknown-linux-gnu -enable-ipra < %s | FileCheck %s

; llvm-pe: IPRA gives a call of an alias the register usage of its aliasee,
; for a call of the alias and for a library call by its symbol (memcpy). An
; alias that the link may replace (weak) keeps the calling convention's mask.

define internal void @impl(ptr %p, ptr %q, i64 %n) noinline nounwind {
  store i8 0, ptr %p
  ret void
}

@leaf = alias void (ptr, ptr, i64), ptr @impl
@memcpy = alias void (ptr, ptr, i64), ptr @impl
@weak_leaf = weak alias void (ptr, ptr, i64), ptr @impl

declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)

; CHECK-LABEL: calls_alias:
; CHECK-NOT:   rbx
; CHECK:       movl %esi, %eax
; CHECK-NOT:   rbx
; CHECK:       callq leaf@PLT
; CHECK-NOT:   rbx
; CHECK:       retq
define i32 @calls_alias(ptr %p, i32 %a) nounwind {
  call void @leaf(ptr %p, ptr %p, i64 1)
  ret i32 %a
}

; CHECK-LABEL: calls_memcpy:
; CHECK-NOT:   rbx
; CHECK:       callq memcpy@PLT
; CHECK-NEXT:  movl %ecx, %eax
define i32 @calls_memcpy(ptr %p, ptr %q, i64 %n, i32 %a) nounwind {
  call void @llvm.memcpy.p0.p0.i64(ptr %p, ptr %q, i64 %n, i1 false)
  ret i32 %a
}

; CHECK-LABEL: calls_weak:
; CHECK:       pushq %rbx
; CHECK:       callq weak_leaf
; CHECK-NEXT:  movl %ebx, %eax
define i32 @calls_weak(ptr %p, i32 %a) nounwind {
  call void @weak_leaf(ptr %p, ptr %p, i64 1)
  ret i32 %a
}
