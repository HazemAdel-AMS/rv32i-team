#!/usr/bin/env python3
"""
golden_model.py — Expanded RV32I reference simulator (Phases 1–3).

Executes a $readmemh-format .hex program starting at PC = 0x0 and
writes a retirement trace in the exact format produced by tb/tb_core.sv:

    <pc_hex> R <rd_dec> <wdata_hex>          (register writes, rd != 0)
    <pc_hex> M <addr_hex> <data_hex> <size>  (stores: 0=byte, 1=half, 2=word)

Supported ISA (all phases):
  - Phase 1: R-type, I-type ALU, loads, stores, LUI, AUIPC, JAL, JALR, EBREAK
  - Phase 2: Branches (BEQ, BNE, BLT, BGE, BLTU, BGEU) and precise traps
             (ECALL, illegal instruction, misaligned load/store) redirecting
             to --trap-vector (optional; default stops on trap).
  - Phase 3: Cache & TLB timing do not change architectural retirement order,
             so the same golden trace validates Phase 3 functional correctness.

Usage:
    python3 sw/golden_model.py <program.hex> [--max-instrs N] [--out FILE] [--trap-vector 0x100]
"""

import argparse
import sys


def sext(value: int, bits: int) -> int:
    sign_bit = 1 << (bits - 1)
    return (value & (sign_bit - 1)) - (value & sign_bit)


def to_u32(value: int) -> int:
    return value & 0xFFFFFFFF


class Halt(Exception):
    pass


class Trap(Exception):
    def __init__(self, cause: str, pc: int):
        super().__init__(f"{cause} at PC=0x{pc:08x}")
        self.cause = cause
        self.pc = pc


class RV32ICore:
    def __init__(self, program_words, trap_vector=None):
        self.imem = program_words
        self.mem = bytearray(16384)
        self.regs = [0] * 32
        self.pc = 0
        self.mepc = 0
        self.trap_vector = trap_vector
        self.log_lines = []

    def fetch(self):
        if self.pc % 4 != 0:
            raise Trap("instruction address misaligned", self.pc)
        idx = self.pc // 4
        if idx < 0 or idx >= len(self.imem):
            raise Halt(f"PC 0x{self.pc:08x} past end of program")
        return self.imem[idx]

    def read_reg(self, r):
        return 0 if r == 0 else self.regs[r]

    def write_reg(self, r, value):
        if r != 0:
            self.regs[r] = to_u32(value)

    def load(self, addr, size, is_unsigned):
        addr = to_u32(addr)
        nbytes = {0: 1, 1: 2, 2: 4}[size]
        if addr % nbytes != 0:
            raise Trap(f"load address misaligned (0x{addr:08x})", self.pc)
        raw = int.from_bytes(self.mem[addr:addr + nbytes], "little")
        if is_unsigned or nbytes == 4:
            return raw
        return to_u32(sext(raw, nbytes * 8))

    def store(self, addr, size, value):
        addr = to_u32(addr)
        nbytes = {0: 1, 1: 2, 2: 4}[size]
        if addr % nbytes != 0:
            raise Trap(f"store address misaligned (0x{addr:08x})", self.pc)
        self.mem[addr:addr + nbytes] = to_u32(value).to_bytes(nbytes, "little")

    def log_reg_write(self, pc, rd, value):
        if rd != 0:
            self.log_lines.append(f"{pc:08x} R {rd} {to_u32(value):08x}")

    def log_mem_write(self, pc, addr, value, size):
        self.log_lines.append(f"{pc:08x} M {addr:08x} {to_u32(value):08x} {size}")

    def step(self):
        instr = self.fetch()
        pc = self.pc
        opcode = instr & 0x7F
        rd = (instr >> 7) & 0x1F
        funct3 = (instr >> 12) & 0x7
        rs1 = (instr >> 15) & 0x1F
        rs2 = (instr >> 20) & 0x1F
        funct7 = (instr >> 25) & 0x7F

        imm_i = sext(instr >> 20, 12)
        imm_s = sext(((instr >> 25) << 5) | ((instr >> 7) & 0x1F), 12)
        imm_b = sext(
            ((instr >> 31) << 12)
            | (((instr >> 7) & 0x1) << 11)
            | (((instr >> 25) & 0x3F) << 5)
            | (((instr >> 8) & 0xF) << 1),
            13,
        )
        imm_u = instr & 0xFFFFF000
        imm_j = sext(
            ((instr >> 31) << 20)
            | (((instr >> 21) & 0x3FF) << 1)
            | (((instr >> 20) & 0x1) << 11)
            | (((instr >> 12) & 0xFF) << 12),
            21,
        )

        next_pc = to_u32(pc + 4)

        if opcode == 0b0110011:  # R-type
            a, b = self.read_reg(rs1), self.read_reg(rs2)
            ops = {
                (0x00, 0x0): lambda: to_u32(a + b),
                (0x20, 0x0): lambda: to_u32(a - b),
                (0x00, 0x7): lambda: a & b,
                (0x00, 0x6): lambda: a | b,
                (0x00, 0x4): lambda: a ^ b,
                (0x00, 0x1): lambda: to_u32(a << (b & 0x1F)),
                (0x00, 0x5): lambda: a >> (b & 0x1F),
                (0x20, 0x5): lambda: to_u32(sext(a, 32) >> (b & 0x1F)),
                (0x00, 0x2): lambda: int(sext(a, 32) < sext(b, 32)),
                (0x00, 0x3): lambda: int(a < b),
            }
            if (funct7, funct3) not in ops:
                raise Trap(f"illegal R-type ({funct7:#x}, {funct3:#x})", pc)
            result = ops[(funct7, funct3)]()
            self.write_reg(rd, result)
            self.log_reg_write(pc, rd, result)

        elif opcode == 0b0010011:  # I-type ALU
            a = self.read_reg(rs1)
            shamt = imm_i & 0x1F
            ops = {
                0x0: lambda: to_u32(a + imm_i),
                0x7: lambda: a & to_u32(imm_i),
                0x6: lambda: a | to_u32(imm_i),
                0x4: lambda: a ^ to_u32(imm_i),
                0x2: lambda: int(sext(a, 32) < imm_i),
                0x3: lambda: int(a < to_u32(imm_i)),
                0x1: lambda: to_u32(a << shamt),
                0x5: lambda: (a >> shamt) if (funct7 & 0x20) == 0
                             else to_u32(sext(a, 32) >> shamt),
            }
            if funct3 not in ops:
                raise Trap(f"illegal I-type funct3={funct3}", pc)
            result = ops[funct3]()
            self.write_reg(rd, result)
            self.log_reg_write(pc, rd, result)

        elif opcode == 0b0000011:  # Loads
            addr = to_u32(self.read_reg(rs1) + imm_i)
            size = funct3 & 0x3
            is_unsigned = bool(funct3 & 0x4)
            if funct3 not in (0, 1, 2, 4, 5):
                raise Trap(f"illegal load funct3={funct3}", pc)
            value = self.load(addr, size, is_unsigned)
            self.write_reg(rd, value)
            self.log_reg_write(pc, rd, value)

        elif opcode == 0b0100011:  # Stores
            addr = to_u32(self.read_reg(rs1) + imm_s)
            size = funct3 & 0x3
            if funct3 not in (0, 1, 2):
                raise Trap(f"illegal store funct3={funct3}", pc)
            value = self.read_reg(rs2)
            self.store(addr, size, value)
            self.log_mem_write(pc, addr, value, size)

        elif opcode == 0b1100011:  # Branches (Phase 2)
            a, b = self.read_reg(rs1), self.read_reg(rs2)
            conds = {
                0x0: a == b,                          # BEQ
                0x1: a != b,                          # BNE
                0x4: sext(a, 32) < sext(b, 32),       # BLT
                0x5: sext(a, 32) >= sext(b, 32),      # BGE
                0x6: a < b,                           # BLTU
                0x7: a >= b,                          # BGEU
            }
            if funct3 not in conds:
                raise Trap(f"illegal branch funct3={funct3}", pc)
            if conds[funct3]:
                next_pc = to_u32(pc + imm_b)

        elif opcode == 0b0110111:  # LUI
            self.write_reg(rd, imm_u)
            self.log_reg_write(pc, rd, imm_u)

        elif opcode == 0b0010111:  # AUIPC
            result = to_u32(pc + imm_u)
            self.write_reg(rd, result)
            self.log_reg_write(pc, rd, result)

        elif opcode == 0b1101111:  # JAL
            self.write_reg(rd, next_pc)
            self.log_reg_write(pc, rd, next_pc)
            next_pc = to_u32(pc + imm_j)

        elif opcode == 0b1100111:  # JALR
            target = to_u32((self.read_reg(rs1) + imm_i) & ~1)
            self.write_reg(rd, next_pc)
            self.log_reg_write(pc, rd, next_pc)
            next_pc = target

        elif opcode == 0b1110011:  # SYSTEM
            if instr == 0x00100073:  # EBREAK
                raise Halt(f"EBREAK at PC=0x{pc:08x}")
            if instr == 0x30200073:  # MRET
                self.pc = self.mepc
                return
            if instr == 0x00000073:  # ECALL
                raise Trap("ECALL", pc)
            raise Trap(f"illegal SYSTEM instr 0x{instr:08x}", pc)

        else:
            raise Trap(f"illegal opcode {opcode:#09b}", pc)

        self.pc = next_pc


def load_hex(path):
    words = []
    with open(path, "r", encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("//") or line.startswith("#"):
                continue
            words.append(int(line, 16))
    return words


def main():
    parser = argparse.ArgumentParser(description="RV32I Golden Reference Simulator")
    parser.add_argument("program", help="Path to .hex program file")
    parser.add_argument("--max-instrs", type=int, default=1000)
    parser.add_argument("--out", default="golden_log.txt")
    parser.add_argument("--trap-vector", type=lambda x: int(x, 0), default=None,
                        help="Optional hex handler PC on trap (Phase 2)")
    args = parser.parse_args()

    program = load_hex(args.program)
    core = RV32ICore(program, trap_vector=args.trap_vector)

    if core.trap_vector is None and 0x30200073 in program:
        core.trap_vector = 0x4  # same as mtvec in core_top

    for _ in range(args.max_instrs):
        try:
            core.step()
        except Halt as h:
            print(f"golden_model: halted ({h})")
            break
        except Trap as t:
            if core.trap_vector is not None:
                core.mepc = t.pc
                core.pc = core.trap_vector
            else:
                print(f"golden_model: trap ({t})", file=sys.stderr)
                break

    with open(args.out, "w", encoding="utf-8") as f:
        f.write("\n".join(core.log_lines))
        if core.log_lines:
            f.write("\n")

    print(f"golden_model: {len(core.log_lines)} retirements written to {args.out}")


if __name__ == "__main__":
    main()
