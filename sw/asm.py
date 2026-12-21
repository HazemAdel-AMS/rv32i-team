#!/usr/bin/env python3
"""
asm.py — Lightweight standalone RV32I assembler (.s -> .hex).

No external riscv-gcc toolchain required. Supports:
  - Full RV32I base ISA:
      R-type: add, sub, and, or, xor, sll, srl, sra, slt, sltu
      I-type: addi, andi, ori, xori, slti, sltiu, slli, srli, srai
      Loads : lb, lh, lw, lbu, lhu
      Stores: sb, sh, sw
      Branch: beq, bne, blt, bge, bltu, bgeu
      Upper : lui, auipc
      Jumps : jal, jalr
      System: ecall, ebreak
  - Common pseudo-instructions:
      nop, mv rd, rs1, li rd, imm, j label, jr rs1, ret
  - ABI register aliases (zero, ra, sp, t0-t6, s0-s11, a0-a7, etc.)
  - Labels (e.g., `loop:`), `#` and `//` comments, `.word 0x...`

Usage:
    python3 sw/asm.py tb/programs/sample_hazards.s -o tb/programs/sample_hazards.hex
"""

import argparse
import re
import sys

ABI_REGS = {
    "zero": 0, "ra": 1, "sp": 2, "gp": 3, "tp": 4,
    "t0": 5, "t1": 6, "t2": 7,
    "s0": 8, "fp": 8, "s1": 9,
    "a0": 10, "a1": 11, "a2": 12, "a3": 13, "a4": 14, "a5": 15, "a6": 16, "a7": 17,
    "s2": 18, "s3": 19, "s4": 20, "s5": 21, "s6": 22, "s7": 23,
    "s8": 24, "s9": 25, "s10": 26, "s11": 27,
    "t3": 28, "t4": 29, "t5": 30, "t6": 31,
}


def parse_reg(tok: str) -> int:
    t = tok.strip().lower()
    if t in ABI_REGS:
        return ABI_REGS[t]
    if t.startswith("x") and t[1:].isdigit():
        idx = int(t[1:])
        if 0 <= idx <= 31:
            return idx
    raise ValueError(f"Invalid register: '{tok}'")


def parse_imm(tok: str, labels: dict, pc: int) -> int:
    t = tok.strip()
    if t in labels:
        return labels[t] - pc
    return int(t, 0)


def parse_mem_operand(tok: str):
    m = re.match(r"^\s*([^()]+)\(\s*([^()]+)\s*\)\s*$", tok)
    if not m:
        raise ValueError(f"Expected offset(rs1), got '{tok}'")
    return int(m.group(1).strip(), 0), parse_reg(m.group(2))


def enc_r(opcode, rd, funct3, rs1, rs2, funct7):
    return ((funct7 & 0x7F) << 25) | ((rs2 & 0x1F) << 20) | ((rs1 & 0x1F) << 15) | \
           ((funct3 & 0x7) << 12) | ((rd & 0x1F) << 7) | (opcode & 0x7F)


def enc_i(opcode, rd, funct3, rs1, imm):
    return ((imm & 0xFFF) << 20) | ((rs1 & 0x1F) << 15) | \
           ((funct3 & 0x7) << 12) | ((rd & 0x1F) << 7) | (opcode & 0x7F)


def enc_s(opcode, funct3, rs1, rs2, imm):
    imm11_5 = (imm >> 5) & 0x7F
    imm4_0 = imm & 0x1F
    return (imm11_5 << 25) | ((rs2 & 0x1F) << 20) | ((rs1 & 0x1F) << 15) | \
           ((funct3 & 0x7) << 12) | (imm4_0 << 7) | (opcode & 0x7F)


def enc_b(opcode, funct3, rs1, rs2, imm):
    if imm % 2 != 0:
        raise ValueError(f"Branch offset must be even, got {imm}")
    b12 = (imm >> 12) & 0x1
    b10_5 = (imm >> 5) & 0x3F
    b4_1 = (imm >> 1) & 0xF
    b11 = (imm >> 11) & 0x1
    return (b12 << 31) | (b10_5 << 25) | ((rs2 & 0x1F) << 20) | ((rs1 & 0x1F) << 15) | \
           ((funct3 & 0x7) << 12) | (b4_1 << 8) | (b11 << 7) | (opcode & 0x7F)


def enc_u(opcode, rd, imm):
    return (imm & 0xFFFFF000) | ((rd & 0x1F) << 7) | (opcode & 0x7F)


def enc_j(opcode, rd, imm):
    if imm % 2 != 0:
        raise ValueError(f"JAL offset must be even, got {imm}")
    j20 = (imm >> 20) & 0x1
    j10_1 = (imm >> 1) & 0x3FF
    j11 = (imm >> 11) & 0x1
    j19_12 = (imm >> 12) & 0xFF
    return (j20 << 31) | (j10_1 << 21) | (j11 << 20) | (j19_12 << 12) | \
           ((rd & 0x1F) << 7) | (opcode & 0x7F)


R_OPS = {
    "add":  (0x0, 0x00), "sub":  (0x0, 0x20),
    "sll":  (0x1, 0x00), "slt":  (0x2, 0x00), "sltu": (0x3, 0x00),
    "xor":  (0x4, 0x00), "srl":  (0x5, 0x00), "sra":  (0x5, 0x20),
    "or":   (0x6, 0x00), "and":  (0x7, 0x00),
}

I_OPS = {
    "addi": 0x0, "slti": 0x2, "sltiu": 0x3,
    "xori": 0x4, "ori":  0x6, "andi":  0x7,
}

SHIFT_I_OPS = {
    "slli": (0x1, 0x00), "srli": (0x5, 0x00), "srai": (0x5, 0x20),
}

LOAD_OPS = {"lb": 0x0, "lh": 0x1, "lw": 0x2, "lbu": 0x4, "lhu": 0x5}
STORE_OPS = {"sb": 0x0, "sh": 0x1, "sw": 0x2}
BRANCH_OPS = {"beq": 0x0, "bne": 0x1, "blt": 0x4, "bge": 0x5, "bltu": 0x6, "bgeu": 0x7}


def expand_pseudo(op: str, args: list):
    if op == "nop":
        return [("addi", ["x0", "x0", "0"])]
    if op == "mv":
        return [("addi", [args[0], args[1], "0"])]
    if op == "j":
        return [("jal", ["x0", args[0]])]
    if op == "jr":
        return [("jalr", ["x0", args[0], "0"])]
    if op == "ret":
        return [("jalr", ["x0", "x1", "0"])]
    if op == "li":
        rd = args[0]
        val = int(args[1], 0)
        if -2048 <= val <= 2047:
            return [("addi", [rd, "x0", str(val)])]
        upper = (val + 0x800) & 0xFFFFF000
        lower = val - upper
        return [("lui", [rd, hex(upper)]), ("addi", [rd, rd, str(lower)])]
    return [(op, args)]


def assemble(source: str):
    # Pass 1: strip comments, collect labels, expand pseudo-instructions
    items = []
    labels = {}
    pc = 0

    for lineno, raw_line in enumerate(source.splitlines(), start=1):
        line = re.sub(r"(#|//).*$", "", raw_line).strip()
        if not line:
            continue
        while ":" in line:
            label, rest = line.split(":", 1)
            label = label.strip()
            if label in labels:
                raise ValueError(f"Line {lineno}: duplicate label '{label}'")
            labels[label] = pc
            line = rest.strip()
        if not line:
            continue

        parts = line.split(None, 1)
        op = parts[0].lower()
        args = [a.strip() for a in parts[1].split(",")] if len(parts) > 1 else []

        for eop, eargs in expand_pseudo(op, args):
            items.append((lineno, pc, eop, eargs))
            pc += 4

    # Pass 2: encode each instruction
    words = []
    for lineno, pc, op, args in items:
        try:
            if op == ".word":
                word = int(args[0], 0) & 0xFFFFFFFF
            elif op in R_OPS:
                f3, f7 = R_OPS[op]
                word = enc_r(0b0110011, parse_reg(args[0]), f3,
                             parse_reg(args[1]), parse_reg(args[2]), f7)
            elif op in I_OPS:
                word = enc_i(0b0010011, parse_reg(args[0]), I_OPS[op],
                             parse_reg(args[1]), parse_imm(args[2], labels, pc))
            elif op in SHIFT_I_OPS:
                f3, f7 = SHIFT_I_OPS[op]
                shamt = parse_imm(args[2], labels, pc) & 0x1F
                word = enc_i(0b0010011, parse_reg(args[0]), f3,
                             parse_reg(args[1]), (f7 << 5) | shamt)
            elif op in LOAD_OPS:
                imm, rs1 = parse_mem_operand(args[1])
                word = enc_i(0b0000011, parse_reg(args[0]), LOAD_OPS[op], rs1, imm)
            elif op in STORE_OPS:
                imm, rs1 = parse_mem_operand(args[1])
                word = enc_s(0b0100011, STORE_OPS[op], rs1, parse_reg(args[0]), imm)
            elif op in BRANCH_OPS:
                imm = parse_imm(args[2], labels, pc)
                word = enc_b(0b1100011, BRANCH_OPS[op],
                             parse_reg(args[0]), parse_reg(args[1]), imm)
            elif op == "lui":
                imm = int(args[1], 0)
                if imm < 0x100000 and not args[1].lower().startswith("0x"):
                    imm <<= 12
                word = enc_u(0b0110111, parse_reg(args[0]), imm)
            elif op == "auipc":
                imm = int(args[1], 0)
                if imm < 0x100000 and not args[1].lower().startswith("0x"):
                    imm <<= 12
                word = enc_u(0b0010111, parse_reg(args[0]), imm)
            elif op == "jal":
                if len(args) == 1:
                    rd, target = 1, parse_imm(args[0], labels, pc)
                else:
                    rd, target = parse_reg(args[0]), parse_imm(args[1], labels, pc)
                word = enc_j(0b1101111, rd, target)
            elif op == "jalr":
                if len(args) == 2 and "(" in args[1]:
                    imm, rs1 = parse_mem_operand(args[1])
                    rd = parse_reg(args[0])
                else:
                    rd = parse_reg(args[0])
                    rs1 = parse_reg(args[1])
                    imm = parse_imm(args[2], labels, pc)
                word = enc_i(0b1100111, rd, 0x0, rs1, imm)
            elif op == "mret":
                word = 0x30200073
            elif op == "ecall":
                word = 0x00000073
            elif op == "ebreak":
                word = 0x00100073
            else:
                raise ValueError(f"Unknown instruction '{op}'")
        except Exception as exc:
            raise ValueError(f"Line {lineno} ({op} {', '.join(args)}): {exc}") from exc

        words.append(word & 0xFFFFFFFF)

    return words


def main():
    parser = argparse.ArgumentParser(description="Standalone RV32I assembler (.s -> .hex)")
    parser.add_argument("input", help="Input assembly file (.s)")
    parser.add_argument("-o", "--out", help="Output hex file (.hex)")
    args = parser.parse_args()

    out_path = args.out or re.sub(r"\.s$", ".hex", args.input, flags=re.IGNORECASE)
    if out_path == args.input:
        out_path = args.input + ".hex"

    with open(args.input, "r", encoding="utf-8") as f:
        words = assemble(f.read())

    with open(out_path, "w", encoding="utf-8") as f:
        for w in words:
            f.write(f"{w:08x}\n")

    print(f"asm.py: assembled {len(words)} instructions -> {out_path}")


if __name__ == "__main__":
    main()
