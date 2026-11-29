; RUN: opt -mtriple=x86_64-pc-windows-msvc -x86-internal-cc -passes='x86-internal-returns,function(sroa,tailcallelim)' -S < %s | FileCheck %s
; RUN: opt -mtriple=x86_64-pc-windows-msvc -passes=x86-internal-returns -S < %s | FileCheck %s --check-prefix=OFF
; RUN: opt -mtriple=x86_64-pc-windows-msvc -x86-internal-cc -x86-internal-cc-returns=false -passes=x86-internal-returns -S < %s | FileCheck %s --check-prefix=OFF
; RUN: opt -mtriple=x86_64-pc-windows-msvc -x86-internal-cc -passes='x86-internal-returns,function(sroa,tailcallelim)' < %s | llc -x86-internal-cc | FileCheck %s --check-prefix=ASM
; RUN: opt -mtriple=x86_64-pc-windows-msvc -x86-internal-cc -passes='default<O2>' -S < %s | FileCheck %s --check-prefix=PIPELINE
; RUN: opt -mtriple=x86_64-pc-windows-msvc -x86-internal-cc -passes='lto<O2>' -S < %s | FileCheck %s --check-prefix=PIPELINE

; llvm-pe: under -x86-internal-cc, a function only called directly from its
; module returns its sret aggregate of up to 16 bytes in registers: each
; eightbyte in RAX/RDX, or in XMM0/XMM1 when it holds only floats. The pass
; runs at the start of the compile and full LTO pipelines, while the sret
; attributes are still there.
; PIPELINE: define internal fastcc { ptr, i32 } @make_view(ptr %p, i32 %n)

target datalayout = "e-m:w-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-f80:128-n8:16:32:64-S128"
target triple = "x86_64-pc-windows-msvc"

%struct.View = type { ptr, i32 }
%struct.Rect = type { float, float, float, float }
%struct.Big = type { i64, i64, i64 }
%struct.Handle = type { i16, i16 }
%struct.Result = type { i8, %struct.Handle }

@escaped = global ptr null
@fp = global ptr @taken

declare void @use(ptr, i32)
declare void @fill(ptr captures(none))

; Passes its sret pointer on: returns in registers once @make_view does, and
; then jumps to it.
define internal void @forward(ptr dead_on_unwind noalias writable sret(%struct.View) align 8 %r, ptr %p) noinline nounwind {
  call void @make_view(ptr dead_on_unwind writable sret(%struct.View) align 8 %r, ptr %p, i32 7)
  ret void
}
; CHECK-LABEL: define internal { ptr, i32 } @forward(ptr %p)
; CHECK-NEXT: [[R:%.*]] = tail call { ptr, i32 } @make_view(ptr %p, i32 7)
; CHECK: ret { ptr, i32 }
; OFF-LABEL: define internal void @forward(ptr
; ASM-LABEL: forward:
; ASM: movl $7, %edx
; ASM-NEXT: jmp make_view

define internal void @make_view(ptr dead_on_unwind noalias writable sret(%struct.View) align 8 %r, ptr %p, i32 %n) noinline nounwind {
  store ptr %p, ptr %r, align 8
  %b = getelementptr inbounds i8, ptr %r, i64 8
  store i32 %n, ptr %b, align 8
  ret void
}
; CHECK-LABEL: define internal { ptr, i32 } @make_view(ptr %p, i32 %n)
; CHECK-NEXT: [[A:%.*]] = insertvalue { ptr, i32 } poison, ptr %p, 0
; CHECK-NEXT: [[B:%.*]] = insertvalue { ptr, i32 } [[A]], i32 %n, 1
; CHECK-NEXT: ret { ptr, i32 } [[B]]
; OFF-LABEL: define internal void @make_view(ptr
; ASM-LABEL: make_view:
; ASM: movq %rcx, %rax
; ASM-NEXT: retq

; The caller's slot goes away, and with it what kept @use from being a tail
; call.
define void @caller_view(ptr %p, i32 %n) nounwind {
  %v = alloca %struct.View, align 8
  call void @make_view(ptr dead_on_unwind writable sret(%struct.View) align 8 %v, ptr %p, i32 %n)
  %d = load ptr, ptr %v, align 8
  %b = getelementptr inbounds i8, ptr %v, i64 8
  %l = load i32, ptr %b, align 8
  call void @use(ptr %d, i32 %l)
  ret void
}
; CHECK-LABEL: define void @caller_view(
; CHECK-NOT: alloca
; CHECK: [[R:%.*]] = tail call { ptr, i32 } @make_view(ptr %p, i32 %n)
; CHECK-NEXT: [[D:%.*]] = extractvalue { ptr, i32 } [[R]], 0
; CHECK-NEXT: [[L:%.*]] = extractvalue { ptr, i32 } [[R]], 1
; CHECK-NEXT: tail call void @use(ptr [[D]], i32 [[L]])
; ASM-LABEL: caller_view:
; ASM: callq make_view
; ASM-NEXT: movq %rax, %rcx
; ASM-NOT: (%rsp)
; ASM: jmp use

; All floats: two XMM registers. The caller stores them where its sret
; pointer points.
define internal void @make_rect(ptr dead_on_unwind noalias writable sret(%struct.Rect) align 4 %r, float %a, float %b) noinline nounwind {
  store float %a, ptr %r, align 4
  %t = getelementptr inbounds i8, ptr %r, i64 4
  store float %b, ptr %t, align 4
  %s = fadd float %a, %b
  %rt = getelementptr inbounds i8, ptr %r, i64 8
  store float %s, ptr %rt, align 4
  %m = fmul float %a, %b
  %bt = getelementptr inbounds i8, ptr %r, i64 12
  store float %m, ptr %bt, align 4
  ret void
}
; CHECK-LABEL: define internal { <2 x float>, <2 x float> } @make_rect(float %a, float %b)
; ASM-LABEL: make_rect:
; ASM-NOT: (%r
; ASM: retq

define void @caller_rect(ptr %out, float %a) nounwind {
  call void @make_rect(ptr dead_on_unwind writable sret(%struct.Rect) align 4 %out, float %a, float 2.0)
  ret void
}
; CHECK-LABEL: define void @caller_rect(
; CHECK-NEXT: [[R:%.*]] = tail call { <2 x float>, <2 x float> } @make_rect(float %a, float 2.000000e+00)
; CHECK-NEXT: [[L:%.*]] = extractvalue { <2 x float>, <2 x float> } [[R]], 0
; CHECK-NEXT: store <2 x float> [[L]], ptr %out, align 4
; CHECK-NEXT: [[H:%.*]] = extractvalue { <2 x float>, <2 x float> } [[R]], 1
; CHECK-NEXT: [[P:%.*]] = getelementptr inbounds i8, ptr %out, i64 8
; CHECK-NEXT: store <2 x float> [[H]], ptr [[P]], align 4
; ASM-LABEL: caller_rect:
; ASM: callq make_rect
; ASM-DAG: movlps %xmm0, (%rsi)
; ASM-DAG: movlps %xmm1, 8(%rsi)

; A member function: the sret pointer follows `this`.
define internal void @member(ptr %this, ptr dead_on_unwind noalias writable sret(%struct.View) align 8 %r) noinline nounwind {
  %p = load ptr, ptr %this, align 8
  store ptr %p, ptr %r, align 8
  %b = getelementptr inbounds i8, ptr %r, i64 8
  store i32 1, ptr %b, align 8
  ret void
}
; CHECK-LABEL: define internal { ptr, i32 } @member(ptr %this)

; Captures its sret pointer: unchanged.
define internal void @captured(ptr dead_on_unwind noalias writable sret(%struct.View) align 8 %r) noinline nounwind {
  store ptr %r, ptr @escaped, align 8
  ret void
}
; CHECK-LABEL: define internal void @captured(ptr

; Without noalias the caller might read the object during the call: unchanged.
define internal void @aliased(ptr dead_on_unwind writable sret(%struct.View) align 8 %r) noinline nounwind {
  store i32 0, ptr %r, align 8
  ret void
}
; CHECK-LABEL: define internal void @aliased(ptr

; A padding byte and a member left unset are zero, not poison: the part is
; one integer, which an undefined byte would poison as a whole.
define internal void @make_result(ptr dead_on_unwind noalias writable sret(%struct.Result) align 2 %r, i8 %e, i16 %s) noinline nounwind {
  store i8 %e, ptr %r, align 2
  %h = getelementptr inbounds i8, ptr %r, i64 2
  store i16 %s, ptr %h, align 2
  ret void
}
; CHECK-LABEL: define internal i48 @make_result(i8 %e, i16 %s)
; CHECK: zext i8 0 to i48
; CHECK: ret i48
; ASM-LABEL: make_result:
; ASM: shll $16, %edx
; ASM-NEXT: movzbl %cl, %eax
; ASM-NEXT: orq %rdx, %rax
; ASM-NEXT: retq

; Hands its sret pointer to a tail call, which now gets the slot: no longer a
; tail call.
define internal void @filled(ptr dead_on_unwind noalias writable sret(%struct.View) align 8 %r) noinline nounwind {
  tail call void @fill(ptr %r)
  ret void
}
; CHECK-LABEL: define internal { ptr, i32 } @filled()
; CHECK-NOT: tail call
; CHECK: call void @fill(ptr
; CHECK: ret { ptr, i32 }

; More than 16 bytes: unchanged.
define internal void @big(ptr dead_on_unwind noalias writable sret(%struct.Big) align 8 %r) noinline nounwind {
  store i64 0, ptr %r, align 8
  ret void
}
; CHECK-LABEL: define internal void @big(ptr

; Address taken: unchanged.
define internal void @taken(ptr dead_on_unwind noalias writable sret(%struct.View) align 8 %r) noinline nounwind {
  store i32 0, ptr %r, align 8
  ret void
}
; CHECK-LABEL: define internal void @taken(ptr

define void @others(ptr %this) nounwind {
  %v = alloca %struct.View, align 8
  %w = alloca %struct.Big, align 8
  %x = alloca %struct.Result, align 2
  call void @forward(ptr dead_on_unwind writable sret(%struct.View) align 8 %v, ptr %this)
  call void @member(ptr %this, ptr dead_on_unwind writable sret(%struct.View) align 8 %v)
  call void @captured(ptr dead_on_unwind writable sret(%struct.View) align 8 %v)
  call void @aliased(ptr dead_on_unwind writable sret(%struct.View) align 8 %v)
  call void @big(ptr dead_on_unwind writable sret(%struct.Big) align 8 %w)
  call void @make_result(ptr dead_on_unwind writable sret(%struct.Result) align 2 %x, i8 1, i16 2)
  call void @filled(ptr dead_on_unwind writable sret(%struct.View) align 8 %v)
  ret void
}
