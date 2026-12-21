# Phase 0: hazard-free smoke test (ALU, lui, sw, lw)
    addi x1, x0, 5
    addi x2, x0, 7
    lui  x3, 0x12345
    nop
    nop
    nop
    add  x4, x1, x2
    sub  x5, x2, x1
    xor  x6, x1, x2
    nop
    nop
    nop
    sw   x4, 64(x0)
    nop
    nop
    nop
    lw   x7, 64(x0)
    ebreak
