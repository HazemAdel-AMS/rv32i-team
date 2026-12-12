# ecall_test.s — Verifies ECALL exception + handler redirect to mtvec=0x4.
# Expected: main retires x1, x2, x3, then ECALL traps,
#           PC jumps to 0x4 (handler = ebreak), pipeline halts.

    j main               # 0x0: jump over the trap handler
    ebreak               # 0x4: TRAP HANDLER (matches mtvec=0x4)
main:                    # 0x8
    addi x1, x0, 5       # x1 = 5
    addi x2, x0, 7       # x2 = 7
    add  x3, x1, x2      # x3 = 12
    ecall                # 0x14: trap -> PC=0x4 -> ebreak -> halt
    ebreak               # 0x18: unreachable