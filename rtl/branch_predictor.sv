// ============================================================
// branch_predictor.sv — Phase 2: 2-bit BHT + Tagged BTB
// ------------------------------------------------------------
// - BP_EN = 1: Dynamic prediction (2-bit saturating-counter BHT
//              initialized to weakly not-taken 2'b01 + tagged BTB)
// - BP_EN = 0: Static always-not-taken baseline (for CPI compare)
// - Indexed by PC[IDX_W+1:2] (PC[7:2] for ENTRIES=64)
// - Full upper PC tag prevents cross-PC target aliasing
// ============================================================
module branch_predictor #(
    parameter int ENTRIES = 64,
    parameter bit BP_EN   = 1'b1
) (
    input  logic        clk,
    input  logic        rst_n,

    // Fetch-stage prediction query
    input  logic [31:0] fetch_pc,
    output logic        pred_taken,
    output logic [31:0] pred_target,

    // Execute-stage resolution update
    input  logic        update_en,
    input  logic [31:0] update_pc,
    input  logic        update_taken,
    input  logic [31:0] update_target
);

  localparam int IDX_W = $clog2(ENTRIES);
  localparam int TAG_W = 32 - IDX_W - 2;

  /* verilator lint_off UNUSEDSIGNAL */
  logic [1:0] fetch_pc_lo_unused, update_pc_lo_unused;
  assign fetch_pc_lo_unused  = fetch_pc[1:0];
  assign update_pc_lo_unused = update_pc[1:0];
  /* verilator lint_on UNUSEDSIGNAL */

  // BHT: 00 = strongly NT, 01 = weakly NT, 10 = weakly T, 11 = strongly T
  logic [1:0]       bht_q        [0:ENTRIES-1];
  logic             btb_valid_q  [0:ENTRIES-1];
  logic [TAG_W-1:0] btb_tag_q    [0:ENTRIES-1];
  logic [31:0]      btb_target_q [0:ENTRIES-1];

  logic [IDX_W-1:0] fetch_idx, upd_idx;
  logic [TAG_W-1:0] fetch_tag, upd_tag;
  logic             btb_hit;

  assign fetch_idx = fetch_pc[IDX_W+1 : 2];
  assign fetch_tag = fetch_pc[31 : IDX_W+2];
  assign upd_idx   = update_pc[IDX_W+1 : 2];
  assign upd_tag   = update_pc[31 : IDX_W+2];

  assign btb_hit = btb_valid_q[fetch_idx] && (btb_tag_q[fetch_idx] == fetch_tag);

  always_comb begin
    if (!BP_EN) begin
      pred_taken  = 1'b0;
      pred_target = fetch_pc + 32'd4;
    end else begin
      pred_taken  = btb_hit && bht_q[fetch_idx][1];
      pred_target = pred_taken ? btb_target_q[fetch_idx] : (fetch_pc + 32'd4);
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      for (int i = 0; i < ENTRIES; i++) begin
        bht_q[i]        <= 2'b01; // weakly not-taken
        btb_valid_q[i]  <= 1'b0;
        btb_tag_q[i]    <= '0;
        btb_target_q[i] <= 32'd0;
      end
    end else if (BP_EN && update_en) begin
      // Update 2-bit saturating counter
      if (update_taken) begin
        if (bht_q[upd_idx] != 2'b11)
          bht_q[upd_idx] <= bht_q[upd_idx] + 2'd1;
        // Allocate/update BTB on taken branches and jumps
        btb_valid_q[upd_idx]  <= 1'b1;
        btb_tag_q[upd_idx]    <= upd_tag;
        btb_target_q[upd_idx] <= update_target;
      end else begin
        if (bht_q[upd_idx] != 2'b00)
          bht_q[upd_idx] <= bht_q[upd_idx] - 2'd1;
      end
    end
  end

endmodule : branch_predictor
