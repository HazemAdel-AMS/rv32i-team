    beq  x0, x0, main
handler:                 # address 0x4 = mtvec
    addi x5, x5, 1
    addi x6, x0, 2
    beq  x5, x6, done
    mret                 # back to ecall
main:
    addi x5, x0, 0
    ecall
done:
    ebreak
