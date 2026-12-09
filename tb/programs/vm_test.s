    addi x1, x0, 16
    slli x1, x1, 12        # x1 = 0x10000 (VPN 0x10 -> PA 0x0000)
    addi x2, x0, 17
    slli x2, x2, 12        # x2 = 0x11000 (VPN 0x11 -> PA 0x1000)
    addi x3, x0, 18
    slli x3, x3, 12        # x3 = 0x12000 (VPN 0x12 -> PA 0x2000)
    addi x4, x0, 10
    addi x5, x0, 20
    addi x6, x0, 30
    addi x10, x0, 0
    sw   x4, 0(x1)
    sw   x5, 0(x2)
    sw   x6, 0(x3)
    lw   x7, 0(x1)
    lw   x8, 0(x2)
    lw   x9, 0(x3)
    add  x10, x10, x7
    add  x10, x10, x8
    add  x10, x10, x9
    sw   x4, 4(x1)
    sw   x5, 4(x2)
    sw   x6, 4(x3)
    lw   x7, 4(x1)
    lw   x8, 4(x2)
    lw   x9, 4(x3)
    add  x10, x10, x7
    add  x10, x10, x8
    add  x10, x10, x9
    sw   x4, 8(x1)
    sw   x5, 8(x2)
    sw   x6, 8(x3)
    lw   x7, 8(x1)
    lw   x8, 8(x2)
    lw   x9, 8(x3)
    add  x10, x10, x7
    add  x10, x10, x8
    add  x10, x10, x9
    ebreak
