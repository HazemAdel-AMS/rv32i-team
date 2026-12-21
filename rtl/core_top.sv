// ============================================================
// core_top.sv — 5-stage in-order RV32I pipeline top level.
//
// Retirement is observed by tb/tb_core.sv via hierarchical
// references into the MEM/WB registers (memwb_*_q). Do not
// rename those signals without updating tb/tb_core.sv.
// ============================================================
module core_top import rv32i_pkg::*; #(
    parameter bit          BP_EN       = 1'b1,
    parameter int          BP_ENTRIES  = 64,
    parameter bit          VM_EN       = 1'b0,
    parameter logic [31:0] PT_BASE     = 32'h0000_3000,
    parameter int          CACHE_SETS  = 16,
    parameter int          CACHE_BLK   = 16,
    parameter int          CACHE_ASSOC = 1
) (
    input logic clk,
    input logic rst_n
);

  // ================= Global Memory Stall / Fault =================
  logic        mem_stall;
  logic        mem_page_fault;
  /* verilator lint_off UNUSEDSIGNAL */
  logic [31:0] tlb_hit_count;
  logic [31:0] tlb_miss_count;
  /* verilator lint_on UNUSEDSIGNAL */

  // ============== Phase 2: Exceptions & Handler Redirect ==============
  // RISC-V cause codes (mcause values)
  localparam logic [31:0] CAUSE_ILLEGAL          = 32'd2;
  localparam logic [31:0] CAUSE_LOAD_MISALIGNED  = 32'd4;
  localparam logic [31:0] CAUSE_STORE_MISALIGNED = 32'd6;
  localparam logic [31:0] CAUSE_ECALL_M          = 32'd11;
  localparam logic [31:0] CAUSE_LOAD_PAGE_FAULT  = 32'd13;
  localparam logic [31:0] CAUSE_STORE_PAGE_FAULT = 32'd15;

  // CSR storage (implemented inline; no software CSR instructions)
  logic [31:0] mtvec_q;   // Trap vector base address (hardcoded 0x4)
  logic [31:0] mepc_q;    // PC of faulting instruction
  logic [31:0] mcause_q;  // Cause of exception

  // Exception sources (one per pipeline stage)
  logic        exc_mem;   // page fault from MEM stage (Phase 3)
  logic        exc_ex;    // misaligned load/store from EX stage
  logic        exc_id;    // ECALL / illegal from ID stage
  logic        exc_eff;   // effective exception (wins priority)
  logic [31:0] exc_eff_pc;
  logic [31:0] exc_eff_cause;
  logic        mret_valid;

  // PC redirect
  logic        pc_redirect;
  logic [31:0] pc_redirect_target;

  // Misaligned flag from EX stage
  logic        ex_mem_misaligned;

  // ============== Phase 2: Branch Predictor Signals & Counters ==============
  logic        pred_taken_if;
  logic [31:0] pred_target_if;
  logic        is_ctrl_flow_ex;
  logic        bp_update_en;
  logic        mispredict_ex;
  logic [31:0] actual_next_pc_ex;

  /* verilator lint_off UNUSEDSIGNAL */
  logic [31:0] bp_br_total_q;
  logic [31:0] bp_br_mispred_q;
  logic [31:0] bp_j_total_q;
  logic [31:0] bp_j_mispred_q;
  /* verilator lint_on UNUSEDSIGNAL */

  // ================= IF =================
  logic [31:0] if_pc, if_instr;
  logic        stall_if, stall_id, bubble_ex;
  logic        jump_taken_ex;
  logic [31:0] jump_target_ex;
  logic [31:0] idex_pc_q;

  if_stage if_stage_inst (
      .clk           (clk),
      .rst_n         (rst_n),
      .stall         (stall_if || mem_stall),
      .pc_sel_jump   (pc_redirect && !mem_stall),
      .pc_jump_target(pc_redirect_target),
      .pred_taken    (pred_taken_if),
      .pred_target   (pred_target_if),
      .pc_out        (if_pc),
      .instr_out     (if_instr)
  );

  branch_predictor #(
      .ENTRIES(BP_ENTRIES),
      .BP_EN  (BP_EN)
  ) bp_inst (
      .clk          (clk),
      .rst_n        (rst_n),
      .fetch_pc     (if_pc),
      .pred_taken   (pred_taken_if),
      .pred_target  (pred_target_if),
      .update_en    (bp_update_en),
      .update_pc    (idex_pc_q),
      .update_taken (jump_taken_ex),
      .update_target(jump_target_ex)
  );

  // ============== IF/ID register ==============
  logic        ifid_valid_q;
  logic [31:0] ifid_pc_q, ifid_instr_q;
  logic        ifid_pred_taken_q;
  logic [31:0] ifid_pred_target_q;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      ifid_valid_q       <= 1'b0;
      ifid_pc_q          <= 32'd0;
      ifid_instr_q       <= 32'h0000_0013; // NOP
      ifid_pred_taken_q  <= 1'b0;
      ifid_pred_target_q <= 32'd0;
    end else if (!mem_stall) begin
      if (pc_redirect) begin         // Flush on trap, mispredict, or MRET
        ifid_valid_q       <= 1'b0;
        ifid_pc_q          <= 32'd0;
        ifid_instr_q       <= 32'h0000_0013;
        ifid_pred_taken_q  <= 1'b0;
        ifid_pred_target_q <= 32'd0;
      end else if (!stall_id) begin
        ifid_valid_q       <= 1'b1;
        ifid_pc_q          <= if_pc;
        ifid_instr_q       <= if_instr;
        ifid_pred_taken_q  <= pred_taken_if;
        ifid_pred_target_q <= pred_target_if;
      end
    end
  end

  // ================= ID =================
  logic [4:0]  id_rs1_addr, id_rs2_addr, id_rd_addr;
  logic [31:0] id_rs1_data, id_rs2_data, id_imm;
  ctrl_t       id_ctrl;

  logic [4:0]  wb_rd_addr;
  logic [31:0] wb_rd_data;
  logic        wb_rd_we;

  id_stage id_stage_inst (
      .clk       (clk),
      .instr     (ifid_instr_q),
      .wb_rd_addr(wb_rd_addr),
      .wb_rd_data(wb_rd_data),
      .wb_rd_we  (wb_rd_we),
      .rs1_addr  (id_rs1_addr),
      .rs2_addr  (id_rs2_addr),
      .rd_addr   (id_rd_addr),
      .rs1_data  (id_rs1_data),
      .rs2_data  (id_rs2_data),
      .imm       (id_imm),
      .ctrl      (id_ctrl)
  );

  // ============== ID/EX register ==============
  logic        idex_valid_q;
  logic [31:0] idex_rs1_q, idex_rs2_q, idex_imm_q;
  logic [4:0]  idex_rs1_addr_q, idex_rs2_addr_q, idex_rd_addr_q;
  logic        idex_pred_taken_q;
  logic [31:0] idex_pred_target_q;
  ctrl_t       idex_ctrl_q;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      idex_valid_q       <= 1'b0;
      idex_ctrl_q        <= '0;
      idex_pc_q          <= 32'd0;
      idex_rs1_q         <= 32'd0;
      idex_rs2_q         <= 32'd0;
      idex_imm_q         <= 32'd0;
      idex_rs1_addr_q    <= 5'd0;
      idex_rs2_addr_q    <= 5'd0;
      idex_rd_addr_q     <= 5'd0;
      idex_pred_taken_q  <= 1'b0;
      idex_pred_target_q <= 32'd0;
    end else if (mem_stall) begin
      if (wb_rd_we && (wb_rd_addr != 5'd0)) begin
        if (wb_rd_addr == idex_rs1_addr_q) idex_rs1_q <= wb_rd_data;
        if (wb_rd_addr == idex_rs2_addr_q) idex_rs2_q <= wb_rd_data;
      end
    end else if (pc_redirect || bubble_ex) begin
      idex_valid_q       <= 1'b0;
      idex_ctrl_q        <= '0;
      idex_pc_q          <= 32'd0;
      idex_rs1_q         <= 32'd0;
      idex_rs2_q         <= 32'd0;
      idex_imm_q         <= 32'd0;
      idex_rs1_addr_q    <= 5'd0;
      idex_rs2_addr_q    <= 5'd0;
      idex_rd_addr_q     <= 5'd0;
      idex_pred_taken_q  <= 1'b0;
      idex_pred_target_q <= 32'd0;
    end else begin
      idex_valid_q       <= ifid_valid_q;
      idex_ctrl_q        <= ifid_valid_q ? id_ctrl : '0;
      idex_pc_q          <= ifid_pc_q;
      idex_rs1_q         <= id_rs1_data;
      idex_rs2_q         <= id_rs2_data;
      idex_imm_q         <= id_imm;
      idex_rs1_addr_q    <= id_rs1_addr;
      idex_rs2_addr_q    <= id_rs2_addr;
      idex_rd_addr_q     <= id_rd_addr;
      idex_pred_taken_q  <= ifid_pred_taken_q;
      idex_pred_target_q <= ifid_pred_target_q;
    end
  end

  // ================= EX =================
  logic [31:0] ex_alu_result, ex_store_data;
  logic [1:0]  fwd_a_sel, fwd_b_sel;
  logic [31:0] exmem_alu_result_q, exmem_pc4_q, exmem_fwd_data, memwb_wb_data_q;
  ctrl_t       exmem_ctrl_q;

  assign exmem_fwd_data = (exmem_ctrl_q.wb_sel == WB_PC4) ? exmem_pc4_q : exmem_alu_result_q;

  ex_stage ex_stage_inst (
      .ctrl          (idex_ctrl_q),
      .pc            (idex_pc_q),
      .rs1_data      (idex_rs1_q),
      .rs2_data      (idex_rs2_q),
      .imm           (idex_imm_q),
      .fwd_a_sel     (fwd_a_sel),
      .fwd_b_sel     (fwd_b_sel),
      .fwd_exmem_data(exmem_fwd_data),
      .fwd_memwb_data(memwb_wb_data_q),
      .alu_result    (ex_alu_result),
      .store_data    (ex_store_data),
      .jump_target   (jump_target_ex),
      .jump_taken    (jump_taken_ex),
      .mem_misaligned(ex_mem_misaligned)
  );

  // ============== Phase 2: Misprediction & Exception Priority ==============
  assign is_ctrl_flow_ex   = idex_valid_q && (idex_ctrl_q.is_branch || idex_ctrl_q.is_jump);
  assign actual_next_pc_ex = jump_taken_ex ? jump_target_ex : (idex_pc_q + 32'd4);
  assign mispredict_ex     = idex_valid_q && (
      (jump_taken_ex != idex_pred_taken_q) ||
      (jump_taken_ex && (jump_target_ex != idex_pred_target_q))
  );

  // Priority (oldest in pipeline wins):
  //   exc_mem (MEM) > exc_ex (EX) > mispredict_ex (EX) > exc_id (ID) > mret (ID)
  assign exc_mem = mem_page_fault;
  assign exc_ex  = idex_valid_q && ex_mem_misaligned;
  assign exc_id  = ifid_valid_q && (id_ctrl.is_ecall || id_ctrl.illegal);

  // Update BHT/BTB & counters only when EX instruction is not squashed/stalled
  assign bp_update_en = is_ctrl_flow_ex && !mem_stall && !exc_mem;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      bp_br_total_q   <= 32'd0;
      bp_br_mispred_q <= 32'd0;
      bp_j_total_q    <= 32'd0;
      bp_j_mispred_q  <= 32'd0;
    end else if (bp_update_en) begin
      if (idex_ctrl_q.is_branch) begin
        bp_br_total_q <= bp_br_total_q + 32'd1;
        if (mispredict_ex) bp_br_mispred_q <= bp_br_mispred_q + 32'd1;
      end else if (idex_ctrl_q.is_jump) begin
        bp_j_total_q <= bp_j_total_q + 32'd1;
        if (mispredict_ex) bp_j_mispred_q <= bp_j_mispred_q + 32'd1;
      end
    end
  end

  // Effective exception (winner among all sources) drives CSR writes.
  always_comb begin
    exc_eff       = 1'b0;
    exc_eff_pc    = 32'd0;
    exc_eff_cause = 32'd0;

    if (exc_mem) begin
      exc_eff       = 1'b1;
      exc_eff_pc    = exmem_pc4_q - 32'd4;
      exc_eff_cause = exmem_ctrl_q.mem_write ? CAUSE_STORE_PAGE_FAULT
                                             : CAUSE_LOAD_PAGE_FAULT;
    end else if (exc_ex) begin
      exc_eff       = 1'b1;
      exc_eff_pc    = idex_pc_q;
      exc_eff_cause = idex_ctrl_q.mem_write ? CAUSE_STORE_MISALIGNED
                                            : CAUSE_LOAD_MISALIGNED;
    end else if (mispredict_ex) begin
      // Older mispredicted branch/jump (EX) wins over any exception in ID.
      exc_eff = 1'b0;
    end else if (exc_id) begin
      exc_eff       = 1'b1;
      exc_eff_pc    = ifid_pc_q;
      exc_eff_cause = id_ctrl.illegal ? CAUSE_ILLEGAL : CAUSE_ECALL_M;
    end
  end

  // MRET valid only if no older event wins.
  assign mret_valid = ifid_valid_q && id_ctrl.is_mret
                      && !exc_mem && !exc_ex && !mispredict_ex && !exc_id;

  // Unified PC redirect
  assign pc_redirect = exc_mem || exc_ex || mispredict_ex || exc_id || mret_valid;

  assign pc_redirect_target =
      exc_mem       ? mtvec_q           :
      exc_ex        ? mtvec_q           :
      mispredict_ex ? actual_next_pc_ex :
      exc_id        ? mtvec_q           :
                      mepc_q;

  // CSR update on effective exception.
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      mtvec_q  <= 32'h0000_0004;  // Trap handler entry (test programs)
      mepc_q   <= 32'd0;
      mcause_q <= 32'd0;
    end else if (!mem_stall && exc_eff) begin
      mepc_q   <= exc_eff_pc;
      mcause_q <= exc_eff_cause;
    end
  end

  // ============== EX/MEM register ==============
  logic        exmem_valid_q;
  logic [31:0] exmem_store_data_q;
  logic [4:0]  exmem_rd_addr_q;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      exmem_valid_q      <= 1'b0;
      exmem_ctrl_q       <= '0;
      exmem_alu_result_q <= 32'd0;
      exmem_store_data_q <= 32'd0;
      exmem_pc4_q        <= 32'd0;
      exmem_rd_addr_q    <= 5'd0;
    end else if (!mem_stall) begin
      if (exc_ex || exc_mem) begin
        exmem_valid_q      <= 1'b0;
        exmem_ctrl_q       <= '0;
        exmem_alu_result_q <= 32'd0;
        exmem_store_data_q <= 32'd0;
        exmem_pc4_q        <= 32'd0;
        exmem_rd_addr_q    <= 5'd0;
      end else begin
        exmem_valid_q      <= idex_valid_q;
        exmem_ctrl_q       <= idex_ctrl_q;
        exmem_alu_result_q <= ex_alu_result;
        exmem_store_data_q <= ex_store_data;
        exmem_pc4_q        <= idex_pc_q + 32'd4;
        exmem_rd_addr_q    <= idex_rd_addr_q;
      end
    end
  end

  // ================= MEM =================
  logic [31:0] mem_rdata;

  mem_stage #(
      .CACHE_SETS (CACHE_SETS),
      .CACHE_BLK  (CACHE_BLK),
      .CACHE_ASSOC(CACHE_ASSOC)
  ) mem_stage_inst (
      .clk           (clk),
      .rst_n         (rst_n),
      .valid         (exmem_valid_q),
      .ctrl          (exmem_ctrl_q),
      .alu_result    (exmem_alu_result_q),
      .store_data    (exmem_store_data_q),
      .vm_en         (VM_EN),
      .tlb_flush     (1'b0),
      .pt_base       (PT_BASE),
      .mem_rdata     (mem_rdata),
      .mem_stall     (mem_stall),
      .page_fault    (mem_page_fault),
      .tlb_hit_count (tlb_hit_count),
      .tlb_miss_count(tlb_miss_count)
  );

  // ============== MEM/WB register ==============
  logic        memwb_valid_q;
  ctrl_t       memwb_ctrl_q;
  logic [31:0] memwb_alu_result_q, memwb_mem_rdata_q, memwb_pc4_q;
  logic [31:0] memwb_store_addr_q, memwb_store_data_q;
  logic [4:0]  memwb_rd_addr_q;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      memwb_valid_q       <= 1'b0;
      memwb_ctrl_q        <= '0;
      memwb_alu_result_q  <= 32'd0;
      memwb_mem_rdata_q   <= 32'd0;
      memwb_pc4_q         <= 32'd0;
      memwb_rd_addr_q     <= 5'd0;
      memwb_store_addr_q  <= 32'd0;
      memwb_store_data_q  <= 32'd0;
    end else if (mem_stall) begin
      memwb_valid_q       <= 1'b0;
    end else begin
      memwb_valid_q       <= exmem_valid_q && !mem_page_fault;
      memwb_ctrl_q        <= exmem_ctrl_q;
      memwb_alu_result_q  <= exmem_alu_result_q;
      memwb_mem_rdata_q   <= mem_rdata;
      memwb_pc4_q         <= exmem_pc4_q;
      memwb_rd_addr_q     <= exmem_rd_addr_q;
      memwb_store_addr_q  <= exmem_alu_result_q;
      memwb_store_data_q  <= exmem_store_data_q;
    end
  end

  // ================= WB =================
  wb_stage wb_stage_inst (
      .ctrl      (memwb_ctrl_q),
      .alu_result(memwb_alu_result_q),
      .mem_rdata (memwb_mem_rdata_q),
      .pc_plus4  (memwb_pc4_q),
      .wb_data   (memwb_wb_data_q)
  );

  assign wb_rd_addr = memwb_rd_addr_q;
  assign wb_rd_data = memwb_wb_data_q;
  assign wb_rd_we   = memwb_valid_q && memwb_ctrl_q.reg_write;

  // ================= Hazard Unit =================
  hazard_unit hazard_unit_inst (
      .id_rs1_addr    (id_rs1_addr),
      .id_rs2_addr    (id_rs2_addr),
      .idex_rs1_addr  (idex_rs1_addr_q),
      .idex_rs2_addr  (idex_rs2_addr_q),
      .idex_rd_addr   (idex_rd_addr_q),
      .idex_mem_read  (idex_valid_q && idex_ctrl_q.mem_read),
      .exmem_rd_addr  (exmem_rd_addr_q),
      .exmem_reg_write(exmem_valid_q && exmem_ctrl_q.reg_write),
      .memwb_rd_addr  (memwb_rd_addr_q),
      .memwb_reg_write(memwb_valid_q && memwb_ctrl_q.reg_write),
      .fwd_a_sel      (fwd_a_sel),
      .fwd_b_sel      (fwd_b_sel),
      .stall_if       (stall_if),
      .stall_id       (stall_id),
      .bubble_ex      (bubble_ex)
  );


  // ================= Bonus: Assertions =================
  logic chk_en_q, p_stall_q, p_bubble_q, p_trap_q;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      chk_en_q   <= 1'b0;
      p_stall_q  <= 1'b0;
      p_bubble_q <= 1'b0;
      p_trap_q   <= 1'b0;
    end else begin
      chk_en_q   <= 1'b1;
      p_stall_q  <= mem_stall;
      p_bubble_q <= bubble_ex && !mem_stall && !pc_redirect;
      p_trap_q   <= exc_eff && !mem_stall;

      // A1: no double retirement while MEM is stalled
      a_no_double_retire: assert (!(p_stall_q && memwb_valid_q));
      // A2: no forwarding from invalid/squashed slots
      a_fwd_valid: assert (!((fwd_a_sel == 2'b01 || fwd_b_sel == 2'b01) && !exmem_valid_q) &&
                           !((fwd_a_sel == 2'b10 || fwd_b_sel == 2'b10) && !memwb_valid_q));
      // A3: x0 is never forwarded
      a_no_x0_fwd: assert (!((fwd_a_sel == 2'b01 && exmem_rd_addr_q == 5'd0) ||
                             (fwd_b_sel == 2'b01 && exmem_rd_addr_q == 5'd0) ||
                             (fwd_a_sel == 2'b10 && memwb_rd_addr_q == 5'd0) ||
                             (fwd_b_sel == 2'b10 && memwb_rd_addr_q == 5'd0)));
      // A4: load-use stall lasts one cycle
      a_one_bubble: assert (!(p_bubble_q && bubble_ex));
      // A5: trap redirects to the handler by the next cycle
      a_trap_redirect: assert (!p_trap_q || (if_pc == mtvec_q && !ifid_valid_q));
    end
  end

  // ================= Bonus: Coverage =================
  c_fwd_exmem:  cover property (@(posedge clk) chk_en_q && (fwd_a_sel == 2'b01 || fwd_b_sel == 2'b01));
  c_fwd_memwb:  cover property (@(posedge clk) chk_en_q && (fwd_a_sel == 2'b10 || fwd_b_sel == 2'b10));
  c_load_use:   cover property (@(posedge clk) chk_en_q && bubble_ex);
  c_br_taken:   cover property (@(posedge clk) chk_en_q && bp_update_en && idex_ctrl_q.is_branch && jump_taken_ex);
  c_br_not:     cover property (@(posedge clk) chk_en_q && bp_update_en && idex_ctrl_q.is_branch && !jump_taken_ex);
  c_mispredict: cover property (@(posedge clk) chk_en_q && bp_update_en && mispredict_ex);
  c_pred_ok:    cover property (@(posedge clk) chk_en_q && bp_update_en && !mispredict_ex);
  c_illegal:    cover property (@(posedge clk) chk_en_q && exc_eff && exc_eff_cause == CAUSE_ILLEGAL);
  c_ecall:      cover property (@(posedge clk) chk_en_q && exc_eff && exc_eff_cause == CAUSE_ECALL_M);
  c_load_mis:   cover property (@(posedge clk) chk_en_q && exc_eff && exc_eff_cause == CAUSE_LOAD_MISALIGNED);
  c_store_mis:  cover property (@(posedge clk) chk_en_q && exc_eff && exc_eff_cause == CAUSE_STORE_MISALIGNED);
  c_page_fault: cover property (@(posedge clk) chk_en_q && mem_page_fault);
  c_mret:       cover property (@(posedge clk) chk_en_q && mret_valid);
  c_mem_stall:  cover property (@(posedge clk) chk_en_q && mem_stall);
  c_mem_done:   cover property (@(posedge clk) chk_en_q && exmem_valid_q && (exmem_ctrl_q.mem_read || exmem_ctrl_q.mem_write) && !mem_stall);
  c_tlb_hit:    cover property (@(posedge clk) chk_en_q && tlb_hit_count != 32'd0);
  c_tlb_miss:   cover property (@(posedge clk) chk_en_q && tlb_miss_count != 32'd0);

`ifdef VM_COV
  final $c("Verilated::threadContextp()->coveragep()->write(\"coverage.dat\");");
`endif

endmodule : core_top
