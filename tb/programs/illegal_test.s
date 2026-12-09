# illegal_test.s — Verifies illegal-instruction exception (mcause=2).
# Expected: main retires x1=3, then 0xFFFFFFFF traps, PC -> 0x4 -> ebreak.

    j main
    ebreak
main:
    addi x1, x0, 3       # 0x8: x1 = 3
    .word 0xFFFFFFFF     # 0xc: illegal instruction -> trap
    ebreak