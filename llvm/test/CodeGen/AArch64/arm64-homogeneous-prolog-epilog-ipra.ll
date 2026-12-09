; RUN: llc < %s -mtriple=aarch64-linux-android -enable-ipra -homogeneous-prolog-epilog | FileCheck %s

; llvm-pe: the homogeneous prolog/epilog lowering must not split the bottom-up
; function order of IPRA. The call of leaf gets leaf's register usage mask,
; so caller keeps %b in w1 across the calls and needs no callee-saved register.

; CHECK-LABEL: caller:
; CHECK:       stp x29, x30, [sp, #-16]!
; CHECK-NEXT:  bl leaf
; CHECK-NEXT:  add w0, w0, w1
; CHECK-NEXT:  bl leaf
; CHECK-NEXT:  add w0, w0, w1
; CHECK-NEXT:  b OUTLINED_FUNCTION_EPILOG_TAIL_x30x29

; The helpers are local to the image.
; CHECK:       .hidden OUTLINED_FUNCTION_EPILOG_TAIL_x30x29
; CHECK-NEXT:  .weak OUTLINED_FUNCTION_EPILOG_TAIL_x30x29

define internal i32 @leaf(i32 %a) noinline minsize nounwind {
  %b = mul i32 %a, %a
  ret i32 %b
}

define i32 @caller(i32 %a, i32 %b) minsize nounwind {
  %r = call i32 @leaf(i32 %a)
  %s = add i32 %r, %b
  %t = call i32 @leaf(i32 %s)
  %u = add i32 %t, %b
  ret i32 %u
}
