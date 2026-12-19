`timescale 1ns/1ps
module tb_phase3_bench #(parameter int WKLD = 0, parameter int CACHE_SETS = 16, parameter int CACHE_BLK = 16, parameter int CACHE_ASSOC = 1);
  logic clk = 1'b0, rst_n = 1'b0;
  core_top #(.BP_EN(1'b1), .VM_EN(1'b1), .PT_BASE(32'h0000_3000), .CACHE_SETS(CACHE_SETS), .CACHE_BLK(CACHE_BLK), .CACHE_ASSOC(CACHE_ASSOC)) dut (.clk(clk), .rst_n(rst_n));
  always #5 clk <= ~clk;

  function automatic logic [31:0] enc_r(input logic [4:0] rd, rs1, rs2, input logic [2:0] f3, input logic [6:0] f7);
    return {f7, rs2, rs1, f3, rd, 7'b0110011};
  endfunction
  function automatic logic [31:0] enc_i(input logic [4:0] rd, rs1, input int imm, input logic [2:0] f3, input logic [6:0] opc);
    logic [11:0] o; o = 12'(imm); return {o, rs1, f3, rd, opc};
  endfunction
  function automatic logic [31:0] enc_b(input int imm, input logic [4:0] rs2, rs1, input logic [2:0] f3);
    logic [12:0] o; o = 13'(imm); return {o[12], o[10:5], rs2, rs1, f3, o[4:1], o[11], 7'b1100011};
  endfunction
  function automatic logic [31:0] enc_u(input logic [4:0] rd, input int imm20);
    return {20'(imm20), rd, 7'b0110111};
  endfunction
  task automatic write_pte(input int vpn, input logic [19:0] ppn, input logic w, r, v);
    logic [31:0] pte; int a; pte = {ppn, 9'd0, w, r, v}; a = 32'h3000 + (vpn << 2);
    for (int i = 0; i < 4; i++) dut.mem_stage_inst.dmem_inst.mem[a + i] = pte[i*8 +: 8];
  endtask
  task automatic write_dmem_word(input int a, input logic [31:0] d);
    for (int i = 0; i < 4; i++) dut.mem_stage_inst.dmem_inst.mem[a + i] = d[i*8 +: 8];
  endtask

  int pc = 0, cycle_count = 0, retire_count = 0;
  bit sim_active = 1'b0;
  logic [31:0] expected_x10, last_x10 = 32'd0;
  task automatic emit(input logic [31:0] ins);
    dut.if_stage_inst.imem_inst.mem[pc >> 2] = ins; pc = pc + 4;
  endtask

  initial begin
    int loop_pc;
    if (WKLD == 0) begin
      // High locality: 2 pages, 3 non-conflicting cache lines (sets 0, 1, 2), 8 passes
      expected_x10 = 32'd656;
      write_pte(16, 20'd0, 1'b1, 1'b1, 1'b1); write_pte(17, 20'd1, 1'b1, 1'b1, 1'b1);
      for (int i = 0; i < 8; i++) write_dmem_word(i * 4, 32'(i + 1));
      for (int i = 0; i < 4; i++) write_dmem_word(32'h1020 + i * 4, 32'(10 + i));
      emit(enc_i(5'd1, 5'd0, 0, 3'b000, 7'b0010011));
      emit(enc_u(5'd2, 32'h10)); emit(enc_u(5'd3, 32'h11));
      emit(enc_i(5'd4, 5'd0, 0, 3'b000, 7'b0010011)); emit(enc_i(5'd5, 5'd0, 8, 3'b000, 7'b0010011));
      loop_pc = pc;
      for (int i = 0; i < 8; i++) begin
        emit(enc_i(5'd6, 5'd2, i * 4, 3'b010, 7'b0000011)); emit(enc_r(5'd1, 5'd1, 5'd6, 3'b000, 7'b0000000));
      end
      for (int i = 0; i < 4; i++) begin
        emit(enc_i(5'd6, 5'd3, 32 + i * 4, 3'b010, 7'b0000011)); emit(enc_r(5'd1, 5'd1, 5'd6, 3'b000, 7'b0000000));
      end
      emit(enc_i(5'd4, 5'd4, 1, 3'b000, 7'b0010011)); emit(enc_b(loop_pc - pc, 5'd5, 5'd4, 3'b001));
      emit(enc_r(5'd10, 5'd1, 5'd0, 3'b000, 7'b0000000)); emit(32'h0010_0073);
    end else if (WKLD == 1) begin
      // 256B conflict thrash: 0x10000 & 0x10100 alias in 16x1 DM, fit in 8x2 2-way (both 256B)
      expected_x10 = 32'd528;
      write_pte(16, 20'd0, 1'b1, 1'b1, 1'b1);
      write_dmem_word(32'h0000, 32'd11); write_dmem_word(32'h0100, 32'd22);
      emit(enc_i(5'd1, 5'd0, 0, 3'b000, 7'b0010011)); emit(enc_u(5'd2, 32'h10));
      emit(enc_i(5'd4, 5'd0, 0, 3'b000, 7'b0010011)); emit(enc_i(5'd5, 5'd0, 16, 3'b000, 7'b0010011));
      loop_pc = pc;
      emit(enc_i(5'd6, 5'd2, 0, 3'b010, 7'b0000011));   emit(enc_r(5'd1, 5'd1, 5'd6, 3'b000, 7'b0000000));
      emit(enc_i(5'd6, 5'd2, 256, 3'b010, 7'b0000011)); emit(enc_r(5'd1, 5'd1, 5'd6, 3'b000, 7'b0000000));
      emit(enc_i(5'd4, 5'd4, 1, 3'b000, 7'b0010011));   emit(enc_b(loop_pc - pc, 5'd5, 5'd4, 3'b001));
      emit(enc_r(5'd10, 5'd1, 5'd0, 3'b000, 7'b0000000)); emit(32'h0010_0073);
    end else begin
      // TLB thrash: 10 distinct VPNs > 8-entry True-LRU TLB across 2 passes
      expected_x10 = 32'd110;
      for (int k = 0; k < 10; k++) begin
        int vpn, ppn; vpn = 16 + k; ppn = vpn % 3;
        write_pte(vpn, 20'(ppn), 1'b1, 1'b1, 1'b1);
        write_dmem_word(ppn * 32'h1000 + k * 16, 32'(k + 1));
      end
      emit(enc_i(5'd1, 5'd0, 0, 3'b000, 7'b0010011));
      emit(enc_i(5'd4, 5'd0, 0, 3'b000, 7'b0010011)); emit(enc_i(5'd5, 5'd0, 2, 3'b000, 7'b0010011));
      loop_pc = pc;
      for (int k = 0; k < 10; k++) begin
        emit(enc_u(5'd2, 16 + k)); emit(enc_i(5'd6, 5'd2, k * 16, 3'b010, 7'b0000011));
        emit(enc_r(5'd1, 5'd1, 5'd6, 3'b000, 7'b0000000));
      end
      emit(enc_i(5'd4, 5'd4, 1, 3'b000, 7'b0010011)); emit(enc_b(loop_pc - pc, 5'd5, 5'd4, 3'b001));
      emit(enc_r(5'd10, 5'd1, 5'd0, 3'b000, 7'b0000000)); emit(32'h0010_0073);
    end
    rst_n = 1'b0; repeat (2) @(posedge clk); rst_n = 1'b1; sim_active = 1'b1;
    while (cycle_count < 10000) begin @(posedge clk); cycle_count++; end
    $fatal(1, "FAIL: timeout WKLD=%0d", WKLD);
  end

  always_ff @(posedge clk) if (sim_active && dut.memwb_valid_q) begin
    retire_count <= retire_count + 1;
    if (dut.wb_rd_we && dut.wb_rd_addr == 5'd10) last_x10 <= dut.wb_rd_data;
    if (dut.memwb_ctrl_q.is_ebreak) begin
      int unsigned ch, cm, cs, th, tm;
      real cpi, chr, thr;
      if (last_x10 !== expected_x10) $fatal(1, "FAIL [WKLD=%0d %0dx%0d]: x10=%0d exp=%0d", WKLD, CACHE_SETS, CACHE_ASSOC, last_x10, expected_x10);
      ch = dut.mem_stage_inst.cache_inst.hit_count_q; cm = dut.mem_stage_inst.cache_inst.miss_count_q;
      cs = dut.mem_stage_inst.cache_inst.stall_cycle_count_q;
      th = dut.mem_stage_inst.tlb_inst.hit_count; tm = dut.mem_stage_inst.tlb_inst.miss_count;
      cpi = real'(cycle_count) / real'(retire_count + 1);
      chr = ((ch + cm) > 0) ? (100.0 * real'(ch) / real'(ch + cm)) : 0.0;
      thr = ((th + tm) > 0) ? (100.0 * real'(th) / real'(th + tm)) : 0.0;
      $display("PASS [WKLD=%0d %0dsets %0dway] x10=%0d | cyc=%0d ret=%0d CPI=%.3f | cache=%0d/%0d (%.1f%% hit, %0d stalls) | TLB=%0d/%0d (%.1f%% hit)",
               WKLD, CACHE_SETS, CACHE_ASSOC, last_x10, cycle_count, retire_count + 1, cpi, ch, ch + cm, chr, cs, th, th + tm, thr);
      $finish;
    end
  end
endmodule
