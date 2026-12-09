; RUN: llc -mtriple=aarch64-linux-android -enable-ipra < %s | FileCheck %s
; RUN: llc -mtriple=aarch64-linux-android -enable-ipra -aarch64-ipra-nocsr=false < %s | FileCheck %s --check-prefix=MASKS

; With -aarch64-ipra-nocsr=false, f saves the callee-saved registers that it
; writes, and IPRA uses the register masks alone.
; MASKS-LABEL: f:
; MASKS:       stp x20, x19, [sp, #16]
; MASKS:       ldp x20, x19, [sp, #16]

; llvm-pe: under IPRA, a local norecurse function that no call reaches as a
; tail call saves no callee-saved registers (its callers get its real register
; mask), but it must still save LR when it makes a call, and FP and the base
; pointer X19 when it writes them: a caller that uses them for its frame keeps
; them across a call whatever the call's mask says. AArch64 had no
; getIPRACSRegs, so such a function returned to its own call site forever and
; overwrote its callers' base pointer.

; f keeps %a in x19 and %b in x20 across its calls: it saves LR and x19, not
; x20.
; CHECK-LABEL: f:
; CHECK:       stp x30, x19, [sp, #-16]!
; CHECK-NOT:   x20, [sp
; CHECK:       bl ext
; CHECK:       bl ext
; CHECK-NOT:   x20, [sp
; CHECK:       ldp x30, x19, [sp], #16
; CHECK-NEXT:  ret
define internal i32 @f(i32 %a, i32 %b) noinline norecurse nounwind {
  %x = call i32 @ext(i32 %a)
  %y = call i32 @ext(i32 %b)
  %s = add i32 %x, %a
  %t = add i32 %s, %b
  %u = add i32 %t, %y
  ret i32 %u
}

; The caller keeps %c across the call of f in a register that f's mask has as
; preserved: x19, not x20.
; CHECK-LABEL: caller:
; CHECK-NOT:   w20
; CHECK:       bl f
; CHECK-NOT:   w20
; CHECK:       ret
define i32 @caller(i32 %a, i32 %b, i32 %c) nounwind {
  %r = call i32 @f(i32 %a, i32 %b)
  %s = add i32 %r, %c
  ret i32 %s
}

declare i32 @ext(i32)
