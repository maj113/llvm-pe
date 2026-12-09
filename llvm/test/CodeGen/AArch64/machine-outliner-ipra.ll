; RUN: llc -mtriple=aarch64-linux-android -enable-ipra -enable-machine-outliner %s -o - | FileCheck %s
; RUN: llc -mtriple=aarch64-linux-android -enable-ipra -enable-machine-outliner -aarch64-outliner-ipra-regsave=false %s -o - | FileCheck %s --check-prefix=OFF

; llvm-pe: with IPRA, the callers of f1, f2 and f4 were allocated with the
; register usage masks that the collector made before the machine outliner
; ran. The outliner must not save LR in a register that such a mask has as
; preserved (g reads x2 after the call of f1; OFF shows the register that it
; picked before). A PLT stub or a linker range thunk clobbers x16 and x17
; inside any call, so g must not keep a value in them across the call.

; OFF-LABEL: f1:
; OFF:       mov x2, x30
; OFF-NEXT:  bl OUTLINED_FUNCTION_0

; CHECK-LABEL: g:
; CHECK-NOT:   {{x1[67]}}
; CHECK:       bl f1
; CHECK-NOT:   {{x1[67]}}
; CHECK:       madd x0, {{x[0-9]+}}, x2,
; CHECK-NOT:   {{x1[67]}}
; CHECK:       ret

; CHECK-LABEL: f1:
; CHECK-NOT:   mov {{x[0-9]+}}, x30
; CHECK:       str x30, [sp, #-16]!
; CHECK-NEXT:  bl OUTLINED_FUNCTION_0
; CHECK-NEXT:  ldr x30, [sp], #16

; CHECK-LABEL: f2:
; CHECK-NOT:   mov {{x[0-9]+}}, x30
; CHECK:       bl OUTLINED_FUNCTION_0

; CHECK-LABEL: f4:
; CHECK-NOT:   mov {{x[0-9]+}}, x30
; CHECK:       bl OUTLINED_FUNCTION_0

@sink = external local_unnamed_addr global [16 x i64], align 8

define i64 @g(ptr %p, ptr %q, i64 %a) #0 {
entry:
  %0 = load i64, ptr %q, align 8
  %arrayidx1 = getelementptr inbounds nuw i8, ptr %q, i64 8
  %1 = load i64, ptr %arrayidx1, align 8
  %arrayidx2 = getelementptr inbounds nuw i8, ptr %q, i64 16
  %2 = load i64, ptr %arrayidx2, align 8
  %arrayidx3 = getelementptr inbounds nuw i8, ptr %q, i64 24
  %3 = load i64, ptr %arrayidx3, align 8
  %arrayidx4 = getelementptr inbounds nuw i8, ptr %q, i64 32
  %4 = load i64, ptr %arrayidx4, align 8
  %arrayidx5 = getelementptr inbounds nuw i8, ptr %q, i64 40
  %5 = load i64, ptr %arrayidx5, align 8
  %arrayidx6 = getelementptr inbounds nuw i8, ptr %q, i64 48
  %6 = load i64, ptr %arrayidx6, align 8
  %arrayidx7 = getelementptr inbounds nuw i8, ptr %q, i64 56
  %7 = load i64, ptr %arrayidx7, align 8
  %arrayidx8 = getelementptr inbounds nuw i8, ptr %q, i64 64
  %8 = load i64, ptr %arrayidx8, align 8
  %call = tail call fastcc i64 @f1(ptr %p, i64 %a)
  %mul = mul nsw i64 %1, %0
  %mul9 = mul nsw i64 %3, %2
  %mul11 = mul nsw i64 %5, %4
  %mul13 = mul nsw i64 %7, %6
  %mul15 = mul nsw i64 %8, %a
  %add = add i64 %mul9, %mul
  %add10 = add i64 %add, %mul11
  %add12 = add i64 %add10, %mul13
  %add14 = add i64 %add12, %call
  %add16 = add nsw i64 %add14, %mul15
  ret i64 %add16
}

define internal fastcc i64 @f1(ptr %p, i64 %a) #1 {
entry:
  %arrayidx = getelementptr inbounds nuw i8, ptr %p, i64 56
  %0 = load i64, ptr %arrayidx, align 8
  %arrayidx1 = getelementptr inbounds nuw i8, ptr %p, i64 8
  %1 = load i64, ptr %arrayidx1, align 8
  %mul = mul nsw i64 %1, %a
  %arrayidx2 = getelementptr inbounds nuw i8, ptr %p, i64 16
  %2 = load i64, ptr %arrayidx2, align 8
  %add = add nsw i64 %mul, %2
  store i64 %add, ptr @sink, align 8
  %arrayidx3 = getelementptr inbounds nuw i8, ptr %p, i64 24
  %3 = load i64, ptr %arrayidx3, align 8
  %xor = xor i64 %3, %a
  store i64 %xor, ptr getelementptr inbounds nuw (i8, ptr @sink, i64 8), align 8
  %arrayidx4 = getelementptr inbounds nuw i8, ptr %p, i64 32
  %4 = load i64, ptr %arrayidx4, align 8
  %arrayidx5 = getelementptr inbounds nuw i8, ptr %p, i64 40
  %5 = load i64, ptr %arrayidx5, align 8
  %sub = sub nsw i64 %4, %5
  store i64 %sub, ptr getelementptr inbounds nuw (i8, ptr @sink, i64 16), align 8
  %arrayidx6 = getelementptr inbounds nuw i8, ptr %p, i64 48
  %6 = load i64, ptr %arrayidx6, align 8
  %add7 = add nsw i64 %6, %a
  store i64 %add7, ptr getelementptr inbounds nuw (i8, ptr @sink, i64 24), align 8
  tail call void asm sideeffect "", "~{memory}"()
  %mul8 = mul nsw i64 %0, 3
  %add9 = add nsw i64 %mul8, %a
  ret i64 %add9
}

define i64 @h2(ptr %p, i64 %a) #0 {
entry:
  %call = tail call fastcc i64 @f2(ptr %p, i64 %a)
  %call1 = tail call fastcc i64 @f3(ptr %p, i64 %a)
  %add = add nsw i64 %call1, %call
  %call2 = tail call fastcc i64 @f4(ptr %p, i64 %a)
  %add3 = add nsw i64 %add, %call2
  ret i64 %add3
}

define internal fastcc i64 @f2(ptr %p, i64 %a) #1 {
entry:
  %arrayidx = getelementptr inbounds nuw i8, ptr %p, i64 64
  %0 = load i64, ptr %arrayidx, align 8
  %arrayidx1 = getelementptr inbounds nuw i8, ptr %p, i64 8
  %1 = load i64, ptr %arrayidx1, align 8
  %mul = mul nsw i64 %1, %a
  %arrayidx2 = getelementptr inbounds nuw i8, ptr %p, i64 16
  %2 = load i64, ptr %arrayidx2, align 8
  %add = add nsw i64 %mul, %2
  store i64 %add, ptr @sink, align 8
  %arrayidx3 = getelementptr inbounds nuw i8, ptr %p, i64 24
  %3 = load i64, ptr %arrayidx3, align 8
  %xor = xor i64 %3, %a
  store i64 %xor, ptr getelementptr inbounds nuw (i8, ptr @sink, i64 8), align 8
  %arrayidx4 = getelementptr inbounds nuw i8, ptr %p, i64 32
  %4 = load i64, ptr %arrayidx4, align 8
  %arrayidx5 = getelementptr inbounds nuw i8, ptr %p, i64 40
  %5 = load i64, ptr %arrayidx5, align 8
  %sub = sub nsw i64 %4, %5
  store i64 %sub, ptr getelementptr inbounds nuw (i8, ptr @sink, i64 16), align 8
  %arrayidx6 = getelementptr inbounds nuw i8, ptr %p, i64 48
  %6 = load i64, ptr %arrayidx6, align 8
  %add7 = add nsw i64 %6, %a
  store i64 %add7, ptr getelementptr inbounds nuw (i8, ptr @sink, i64 24), align 8
  tail call void asm sideeffect "", "~{memory}"()
  %sub8 = add i64 %a, -5
  %add9 = add i64 %sub8, %0
  ret i64 %add9
}

define internal fastcc i64 @f3(ptr %p, i64 %a) #1 {
entry:
  %arrayidx = getelementptr inbounds nuw i8, ptr %p, i64 72
  %0 = load i64, ptr %arrayidx, align 8
  %arrayidx1 = getelementptr inbounds nuw i8, ptr %p, i64 8
  %1 = load i64, ptr %arrayidx1, align 8
  %mul = mul nsw i64 %1, %a
  %arrayidx2 = getelementptr inbounds nuw i8, ptr %p, i64 16
  %2 = load i64, ptr %arrayidx2, align 8
  %add = add nsw i64 %mul, %2
  store i64 %add, ptr @sink, align 8
  %arrayidx3 = getelementptr inbounds nuw i8, ptr %p, i64 24
  %3 = load i64, ptr %arrayidx3, align 8
  %xor = xor i64 %3, %a
  store i64 %xor, ptr getelementptr inbounds nuw (i8, ptr @sink, i64 8), align 8
  %arrayidx4 = getelementptr inbounds nuw i8, ptr %p, i64 32
  %4 = load i64, ptr %arrayidx4, align 8
  %arrayidx5 = getelementptr inbounds nuw i8, ptr %p, i64 40
  %5 = load i64, ptr %arrayidx5, align 8
  %sub = sub nsw i64 %4, %5
  store i64 %sub, ptr getelementptr inbounds nuw (i8, ptr @sink, i64 16), align 8
  %arrayidx6 = getelementptr inbounds nuw i8, ptr %p, i64 48
  %6 = load i64, ptr %arrayidx6, align 8
  %add7 = add nsw i64 %6, %a
  store i64 %add7, ptr getelementptr inbounds nuw (i8, ptr @sink, i64 24), align 8
  tail call void asm sideeffect "", "~{memory}"()
  %div = sdiv i64 %0, 7
  %add8 = add nsw i64 %div, %a
  ret i64 %add8
}

define internal fastcc i64 @f4(ptr %p, i64 %a) #1 {
entry:
  %arrayidx = getelementptr inbounds nuw i8, ptr %p, i64 80
  %0 = load i64, ptr %arrayidx, align 8
  %arrayidx1 = getelementptr inbounds nuw i8, ptr %p, i64 8
  %1 = load i64, ptr %arrayidx1, align 8
  %mul = mul nsw i64 %1, %a
  %arrayidx2 = getelementptr inbounds nuw i8, ptr %p, i64 16
  %2 = load i64, ptr %arrayidx2, align 8
  %add = add nsw i64 %mul, %2
  store i64 %add, ptr @sink, align 8
  %arrayidx3 = getelementptr inbounds nuw i8, ptr %p, i64 24
  %3 = load i64, ptr %arrayidx3, align 8
  %xor = xor i64 %3, %a
  store i64 %xor, ptr getelementptr inbounds nuw (i8, ptr @sink, i64 8), align 8
  %arrayidx4 = getelementptr inbounds nuw i8, ptr %p, i64 32
  %4 = load i64, ptr %arrayidx4, align 8
  %arrayidx5 = getelementptr inbounds nuw i8, ptr %p, i64 40
  %5 = load i64, ptr %arrayidx5, align 8
  %sub = sub nsw i64 %4, %5
  store i64 %sub, ptr getelementptr inbounds nuw (i8, ptr @sink, i64 16), align 8
  %arrayidx6 = getelementptr inbounds nuw i8, ptr %p, i64 48
  %6 = load i64, ptr %arrayidx6, align 8
  %add7 = add nsw i64 %6, %a
  store i64 %add7, ptr getelementptr inbounds nuw (i8, ptr @sink, i64 24), align 8
  tail call void asm sideeffect "", "~{memory}"()
  %shl = shl i64 %0, 2
  %add8 = add nsw i64 %shl, %a
  ret i64 %add8
}

attributes #0 = { minsize nounwind }
attributes #1 = { minsize noinline nounwind }
