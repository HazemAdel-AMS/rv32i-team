# misaligned_load_test.s — Verifies misaligned load exception (mcause=4).
# Expected: x1 = 0x1001 via lui+addi (from li pseudo), then lw traps in EX.

    j main
    ebreak
main:
    li   x1, 0x1001      # expands to lui x1,0x1000 + addi x1,x1,1
    lw   x2, 0(x1)       # misaligned load -> trap in EX
    ebreak