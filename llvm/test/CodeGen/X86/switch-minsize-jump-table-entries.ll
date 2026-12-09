; RUN: llc -mtriple=x86_64-unknown-linux-gnu < %s | FileCheck %s --check-prefix=DEFAULT
; RUN: llc -mtriple=x86_64-unknown-linux-gnu -x86-minsize-jump-table-entries=10 < %s | FileCheck %s --check-prefix=TEN

; llvm-pe: -x86-minsize-jump-table-entries sets the fewest cases of a jump
; table in minsize functions alone; the other functions keep the generic
; number (4).

; DEFAULT-LABEL: small:
; DEFAULT:       jmpq *
; TEN-LABEL:     small:
; TEN-NOT:       jmpq *
; TEN:           retq
define i32 @small(i32 %x) minsize nounwind {
entry:
  switch i32 %x, label %d [
    i32 0, label %a
    i32 1, label %b
    i32 2, label %c
    i32 3, label %e
    i32 4, label %f
  ]
a:
  ret i32 10
b:
  ret i32 21
c:
  ret i32 32
e:
  ret i32 43
f:
  ret i32 54
d:
  ret i32 0
}

; DEFAULT-LABEL: fast:
; DEFAULT:       jmpq *
; TEN-LABEL:     fast:
; TEN:           jmpq *
define i32 @fast(i32 %x) nounwind {
entry:
  switch i32 %x, label %d [
    i32 0, label %a
    i32 1, label %b
    i32 2, label %c
    i32 3, label %e
    i32 4, label %f
  ]
a:
  tail call void @g(i32 10)
  ret i32 10
b:
  tail call void @g(i32 21)
  ret i32 21
c:
  tail call void @g(i32 32)
  ret i32 32
e:
  tail call void @g(i32 43)
  ret i32 43
f:
  tail call void @g(i32 54)
  ret i32 54
d:
  ret i32 0
}

declare void @g(i32)
