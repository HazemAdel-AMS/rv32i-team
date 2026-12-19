# exception_in_shadow_test.s — Phase 2 precise-exception corner case.
# Verifies that an ECALL sitting in the *shadow* of a taken branch is
# flushed and never writes mcause/mepc.
#
# Expected: x1=5, x2=9 retire; the ECALL at 0x10 is flushed because
#           jump_taken_ex wins over exc_id in the same cycle.
#           Golden log == retire log (2 entries, no trap).

    j main               # 0x0: skip handler
    ebreak               # 0x4: trap handler (matches mtvec=0x4)
main:                    # 0x8
    addi x1, x0, 5       # 0x8:  x1 = 5
    beq  x1, x1, skip    # 0xc:  taken -> 0x14
    ecall                # 0x10: SHADOW — must be flushed, no trap
skip:                    # 0x14
    addi x2, x0, 9       # 0x14: x2 = 9
    ebreak               # 0x18: halt