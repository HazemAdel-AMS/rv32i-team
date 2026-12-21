    addi x1, x0, 42
    sw x1, 64(x0)
    lw x2, 64(x0)
    add x3, x2, x2
    ebreak
