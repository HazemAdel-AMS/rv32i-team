// ============================================================
// ex_stage.sv — ALU, forwarding muxes, and JAL/JALR target
// resolution.
//
// fwd_a_sel / fwd_b_sel encodings (from hazard_unit.sv):
//   2'b00 = no forwarding (use ID/EX register value)
//   2'b01 = forward from EX/MEM stage
//   2'b10 = forward from MEM/WB stage
// ============================================================
module ex_stage import rv32i_pkg::*; (
    input  ctrl_t       ctrl,
    input  logic [31:0] pc,
    input  logic [31:0] rs1_data,
    input  logic [31:0] rs2_data,
    input  logic [31:0] imm,
    input  logic [1:0]  fwd_a_sel,
    input  logic [1:0]  fwd_b_sel,
    input  logic [31:0] fwd_exmem_data,
    input  logic [31:0] fwd_memwb_data,
    output logic [31:0] alu_result,
    output logic [31:0] store_data,
    output logic [31:0] jump_target,
    output logic        jump_taken,
    output logic        mem_misaligned   // Phase 2: misaligned load/store flag
);

  logic [31:0] rs1_fwd, rs2_fwd;
  logic [31:0] op_a, op_b;

  always_comb begin
    unique case (fwd_a_sel)
      2'b01:   rs1_fwd = fwd_exmem_data;
      2'b10:   rs1_fwd = fwd_memwb_data;
      default: rs1_fwd = rs1_data;
    endcase
    unique case (fwd_b_sel)
      2'b01:   rs2_fwd = fwd_exmem_data;
      2'b10:   rs2_fwd = fwd_memwb_data;
      default: rs2_fwd = rs2_data;
    endcase
  end

  assign store_data = rs2_fwd;

  always_comb begin
    op_a = (ctrl.opa_sel == OP_A_PC)  ? pc  : rs1_fwd;
    op_b = (ctrl.opb_sel == OP_B_IMM) ? imm : rs2_fwd;
  end

  alu alu_inst (
      .op    (ctrl.alu_op),
      .a     (op_a),
      .b     (op_b),
      .result(alu_result)
  );

  logic branch_cond, branch_taken;
  always_comb begin
    unique case (ctrl.branch_funct3)
      3'b000:  branch_cond = (rs1_fwd == rs2_fwd);
      3'b001:  branch_cond = (rs1_fwd != rs2_fwd);
      3'b100:  branch_cond = ($signed(rs1_fwd) <  $signed(rs2_fwd));
      3'b101:  branch_cond = ($signed(rs1_fwd) >= $signed(rs2_fwd));
      3'b110:  branch_cond = (rs1_fwd <  rs2_fwd);
      3'b111:  branch_cond = (rs1_fwd >= rs2_fwd);
      default: branch_cond = 1'b0;
    endcase
  end
  assign branch_taken = ctrl.is_branch && branch_cond;

  // JAL target  = PC + imm
  // JALR target = (rs1 + imm) & ~1
  // Phase 2: Add branch comparator using rs1_fwd, rs2_fwd, ctrl.branch_funct3
  always_comb begin
    jump_taken = ctrl.is_jump || branch_taken;
    if (ctrl.opa_sel == OP_A_RS1) jump_target = (rs1_fwd + imm) & ~32'd1;
    else                          jump_target = pc + imm;
  end

  // Phase 2: Misaligned load/store detection on effective address.
  //   byte     (size=00): always aligned
  //   halfword (size=01): bit 0 must be 0
  //   word     (size=10): bits 1:0 must be 00
  always_comb begin
    mem_misaligned = 1'b0;
    if (ctrl.mem_read || ctrl.mem_write) begin
      unique case (ctrl.mem_size)
        2'b00:   mem_misaligned = 1'b0;
        2'b01:   mem_misaligned = alu_result[0];
        2'b10:   mem_misaligned = |alu_result[1:0];
        default: mem_misaligned = 1'b0;
      endcase
    end
  end

endmodule : ex_stage
