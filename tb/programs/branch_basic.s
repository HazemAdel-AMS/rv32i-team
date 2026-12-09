    addi x1, x0, 5
    addi x2, x0, 5
    addi x3, x0, -1
    nop
    nop
    nop
    beq  x1, x2, t_beq
    addi x10, x0, 0x7F
    addi x10, x0, 0x7F
t_beq:
    addi x11, x0, 1
    bne  x1, x2, bad1
    addi x12, x0, 2
    nop
    nop
    nop
    blt  x3, x1, t_blt
    addi x13, x0, 0x7F
    addi x13, x0, 0x7F
t_blt:
    addi x13, x0, 3
    bltu x3, x1, bad2
    addi x14, x0, 4
    nop
    nop
    nop
    bge  x1, x2, t_bge
    addi x15, x0, 0x7F
    addi x15, x0, 0x7F
t_bge:
    addi x15, x0, 5
    bgeu x3, x1, t_bgeu
    addi x16, x0, 0x7F
    addi x16, x0, 0x7F
t_bgeu:
    addi x16, x0, 6
    addi x20, x0, 0
    addi x21, x0, 0
    addi x22, x0, 4
    nop
    nop
    nop
loop:
    add  x20, x20, x21
    addi x21, x21, 1
    nop
    nop
    nop
    bne  x21, x22, loop
    sw   x20, 4(x0)
    ebreak
bad1:
    addi x30, x0, 0x7F
    ebreak
bad2:
    addi x30, x0, 0x7F
    ebreak
