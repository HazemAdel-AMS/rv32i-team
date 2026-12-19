// ============================================================
// if_stage.sv — Program counter + instruction fetch + BP mux.
// ============================================================
module if_stage (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        stall,          // Hold PC (hazard/mem stall)
    input  logic        pc_sel_jump,    // 1 = redirect PC (trap/mispred/mret)
    input  logic [31:0] pc_jump_target,
    input  logic        pred_taken,     // From branch_predictor
    input  logic [31:0] pred_target,    // From branch_predictor
    output logic [31:0] pc_out,
    output logic [31:0] instr_out
);

  logic [31:0] pc_q, pc_d;
  logic [31:0] instr;

  imem #(.DEPTH(4096)) imem_inst (
      .addr (pc_q),
      .rdata(instr)
  );

  always_comb begin
    if (pc_sel_jump)     pc_d = pc_jump_target;
    else if (pred_taken) pc_d = pred_target;
    else                 pc_d = pc_q + 32'd4;
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n)           pc_q <= 32'd0;
    else if (pc_sel_jump) pc_q <= pc_jump_target; // Redirect overrides stall
    else if (!stall)      pc_q <= pc_d;
  end

  assign pc_out    = pc_q;
  assign instr_out = instr;

endmodule : if_stage
