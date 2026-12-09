; RUN: llc -mtriple=x86_64-pc-windows-msvc -mattr=+avx -x86-internal-cc < %s | FileCheck %s
; RUN: llc -mtriple=x86_64-pc-windows-msvc -mattr=+avx -x86-internal-cc -x86-vex-only-callees=false < %s | FileCheck %s --check-prefix=OFF
; RUN: llc -mtriple=x86_64-pc-windows-msvc -mattr=+avx < %s | FileCheck %s --check-prefix=OFF
; RUN: llc -mtriple=x86_64-pc-windows-msvc -mattr=+avx -x86-internal-cc -x86-vex-only-symbols=memcpy,ext < %s | FileCheck %s --check-prefix=LIST
; RUN: llc -mtriple=x86_64-unknown-linux-gnu -mattr=+avx -x86-vex-only-callees < %s | FileCheck %s
; RUN: llc -mtriple=x86_64-unknown-linux-gnu -mattr=+avx < %s | FileCheck %s --check-prefix=OFF
; RUN: llc -mtriple=x86_64-unknown-linux-gnu -mattr=+avx -x86-vex-only-callees -x86-vex-only-symbols=memcpy,ext < %s | FileCheck %s --check-prefix=LIST

; llvm-pe: under -x86-vex-only-callees (on by default with -x86-internal-cc),
; a direct call of a function whose final code, and that of everything it
; calls, is VEX-encoded needs no vzeroupper, on Windows and SysV alike.
; The callees come first: code generation marks a function after its own
; vzeroupper insertion, so its callers see the mark.

declare void @ext()

; Only VEX code, and a call of more of it.
define internal void @leaf(ptr %p) noinline nounwind {
  %v = load <8 x float>, ptr %p
  %w = fadd <8 x float> %v, %v
  store <8 x float> %w, ptr %p
  ret void
}
define internal void @calls_leaf(ptr %p) noinline nounwind {
  call void @leaf(ptr %p)
  ret void
}
; Calls code outside the module, which may be SSE-encoded.
define internal void @calls_ext() noinline nounwind {
  call void @ext()
  ret void
}
; A memcpy the C library does: its code is not the module's.
define internal void @copies(ptr %d, ptr %s, i64 %n) noinline nounwind {
  call void @llvm.memcpy.p0.p0.i64(ptr %d, ptr %s, i64 %n, i1 false)
  ret void
}
; Inline assembly may be SSE-encoded.
define internal void @asm() noinline nounwind {
  call void asm sideeffect "nop", ""()
  ret void
}

define void @caller(ptr %p, ptr %q, i64 %n) nounwind {
  %v = load <8 x float>, ptr %p
  %w = fmul <8 x float> %v, %v
  store <8 x float> %w, ptr %p
  call void @leaf(ptr %p)
  call void @calls_leaf(ptr %p)
  store <8 x float> %w, ptr %p
  call void @calls_ext()
  store <8 x float> %w, ptr %p
  call void @copies(ptr %p, ptr %q, i64 %n)
  store <8 x float> %w, ptr %p
  call void @asm()
  store <8 x float> %w, ptr %p
  call void @ext()
  ret void
}
; CHECK-LABEL: caller:
; CHECK: vmulps
; CHECK-NOT: vzeroupper
; CHECK: callq leaf
; CHECK-NOT: vzeroupper
; CHECK: callq calls_leaf
; CHECK: vzeroupper
; CHECK-NEXT: callq calls_ext
; CHECK: vzeroupper
; CHECK-NEXT: callq copies
; CHECK: vzeroupper
; CHECK-NEXT: callq asm
; CHECK: vzeroupper
; CHECK-NEXT: callq ext
; OFF-LABEL: caller:
; OFF: vzeroupper
; OFF-NEXT: callq leaf

; -x86-vex-only-symbols states that memcpy and ext only run VEX code: their
; callers are marked too, and only the inline assembly and the return keep a
; vzeroupper.
; LIST-LABEL: caller:
; LIST: vmulps
; LIST-NOT: vzeroupper
; LIST: callq copies
; LIST: vzeroupper
; LIST-NEXT: callq asm
; LIST-NOT: vzeroupper
; LIST: callq ext
; LIST: vzeroupper
; LIST-NEXT: retq
