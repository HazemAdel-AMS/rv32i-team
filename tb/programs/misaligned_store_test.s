# misaligned_store_test.s — Verifies misaligned store exception (mcause=6).
# Expected: x1 = 0x1002, x2 = 42, then sw traps in EX.

    j main
    ebreak
main:
    li   x1, 0x1002      # lui x1,0x1000 + addi x1,x1,2
    addi x2, x0, 42
    sw   x2, 0(x1)       # misaligned store -> trap in EX
    ebreak