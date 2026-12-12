// ============================================================
// rv32i_pkg.sv — Shared types and control structs for RV32I
// ============================================================
package rv32i_pkg;

  typedef enum logic [3:0] {
    ALU_ADD,
    ALU_SUB,
    ALU_AND,
    ALU_OR,
    ALU_XOR,
    ALU_SLL,
    ALU_SRL,
    ALU_SRA,
    ALU_SLT,
    ALU_SLTU,
    ALU_LUI,
    ALU_COPY_B
  } alu_op_e;

  typedef enum logic [1:0] {
    WB_ALU,
    WB_MEM,
    WB_PC4
  } wb_sel_e;

  typedef enum logic {
    OP_A_RS1,
    OP_A_PC
  } opa_sel_e;

  typedef enum logic {
    OP_B_RS2,
    OP_B_IMM
  } opb_sel_e;

  // Decoded control signals for one instruction.
  // All-zero ('0) represents an inert pipeline bubble.
  typedef struct packed {
    logic        reg_write;
    logic        mem_read;
    logic        mem_write;
    logic [1:0]  mem_size;      // 00=byte, 01=half, 10=word
    logic        mem_unsigned;
    wb_sel_e     wb_sel;
    opa_sel_e    opa_sel;
    opb_sel_e    opb_sel;
    alu_op_e     alu_op;
    logic        is_jump;       // JAL / JALR
    logic        is_branch;     // Phase 2: BEQ/BNE/BLT/BGE/BLTU/BGEU
    logic [2:0]  branch_funct3; // Phase 2: funct3 for branch condition
    logic        is_ecall;      // Phase 2: ECALL exception
    logic        is_ebreak;     // Clean simulation halt
    logic        illegal;       // Phase 2: Illegal instruction exception
    logic        is_mret;       // Phase 2: MRET (return from trap handler)
  } ctrl_t;

endpackage : rv32i_pkg
