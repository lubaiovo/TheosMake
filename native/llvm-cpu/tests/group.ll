; Real verified SSA/CFG for the complete original GroupByComplexity fixture.
; Outer -> inner -> sequential loop headers are mutually dominance-ordered.
source_filename = "native-group-complexity-fixture.c"
target datalayout = "e-m:o-i64:64-i128:128-n32:64-S128"
target triple = "arm64-apple-ios14.0.0"

declare i64 @opaque2(i64, i64)

define i64 @group_fixture(i64 %a, i64 %b, i64 %c, i32 %n, ptr %p, ptr %q) {
entry:
  %ua0 = call i64 @opaque2(i64 %a, i64 %b)
  %ub0 = call i64 @opaque2(i64 %b, i64 %c)
  %uc0 = call i64 @opaque2(i64 %c, i64 %a)
  %ua1 = call i64 @opaque2(i64 %ua0, i64 %ua0)
  %ub1 = call i64 @opaque2(i64 %ub0, i64 %ub0)
  %uc1 = call i64 @opaque2(i64 %uc0, i64 %uc0)
  %ua2 = call i64 @opaque2(i64 %ua1, i64 %ua1)
  %ub2 = call i64 @opaque2(i64 %ub1, i64 %ub1)
  %uc2 = call i64 @opaque2(i64 %uc1, i64 %uc1)
  %ua3 = call i64 @opaque2(i64 %ua2, i64 %ua2)
  %ub3 = call i64 @opaque2(i64 %ub2, i64 %ub2)
  %uc3 = call i64 @opaque2(i64 %uc2, i64 %uc2)
  br label %outer.header
outer.header:
  %outer.iv = phi i64 [ 0, %entry ], [ %outer.next, %outer.latch ]
  %uo = call i64 @opaque2(i64 %ua3, i64 %outer.iv)
  br label %inner.header
inner.header:
  %inner.iv = phi i64 [ 0, %outer.header ], [ %inner.next, %inner.latch ]
  %ui = call i64 @opaque2(i64 %ub3, i64 %inner.iv)
  br label %inner.latch
inner.latch:
  %inner.next = add i64 %inner.iv, 1
  %inner.more = icmp ult i64 %inner.next, 3
  br i1 %inner.more, label %inner.header, label %outer.latch
outer.latch:
  %outer.next = add i64 %outer.iv, 1
  %outer.more = icmp ult i64 %outer.next, 8
  br i1 %outer.more, label %outer.header, label %between
between:
  br label %second.header
second.header:
  %second.iv = phi i64 [ 0, %between ], [ %second.next, %second.latch ]
  %us = call i64 @opaque2(i64 %uc3, i64 %second.iv)
  br label %second.latch
second.latch:
  %second.next = add i64 %second.iv, 1
  %second.more = icmp ult i64 %second.next, 9
  br i1 %second.more, label %second.header, label %exit
exit:
  %sum = add i64 %a, %b
  ret i64 %sum
}
