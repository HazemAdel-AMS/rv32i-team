`timescale 1ns/1ps
module tb_bp_bench #(parameter bit BP_EN = 1'b1, parameter int WKLD = 0);
  logic clk = 1'b0, rst_n = 1'b0;
  core_top #(.BP_EN(BP_EN), .VM_EN(1'b0)) dut (.clk(clk), .rst_n(rst_n));
  always #5 clk <= ~clk;

  function automatic logic [31:0] enc_r(input logic [4:0] rd, rs1, rs2, input logic [2:0] f3, input logic [6:0] f7);
    return {f7, rs2, rs1, f3, rd, 7'b0110011};
  endfunction
  function automatic logic [31:0] enc_i(input logic [4:0] rd, rs1, input int imm, input logic [2:0] f3, input logic [6:0] opc);
    logic [11:0] o;
    o = 12'(imm);
    return {o, rs1, f3, rd, opc};
  endfunction
  function automatic logic [31:0] enc_b(input int imm, input logic [4:0] rs2, rs1, input logic [2:0] f3);
    logic [12:0] o;
    o = 13'(imm);
    return {o[12], o[10:5], rs2, rs1, f3, o[4:1], o[11], 7'b1100011};
  endfunction
  function automatic logic [31:0] enc_j(input logic [4:0] rd, input int imm);
    logic [20:0] o;
    o = 21'(imm);
    return {o[20], o[10:1], o[11], o[19:12], rd, 7'b1101111};
  endfunction

  int pc = 0, cycle_count = 0, retire_count = 0;
  bit sim_active = 1'b0;
  logic [31:0] expected_x10, last_x10 = 32'd0;

  task automatic emit(input logic [31:0] instr);
    dut.if_stage_inst.imem_inst.mem[pc >> 2] = instr;
    pc = pc + 4;
  endtask

  initial begin
    int loop_pc, inner_pc;
    pc = 0;
    if (WKLD == 0) begin
      expected_x10 = 32'd210;
      emit(enc_i(5'd1, 5'd0, 0,  3'b000, 7'b0010011));
      emit(enc_i(5'd2, 5'd0, 1,  3'b000, 7'b0010011));
      emit(enc_i(5'd3, 5'd0, 21, 3'b000, 7'b0010011));
      loop_pc = pc;
      emit(enc_r(5'd1, 5'd1, 5'd2, 3'b000, 7'b0000000));
      emit(enc_i(5'd2, 5'd2, 1,    3'b000, 7'b0010011));
      emit(enc_b(loop_pc - pc, 5'd3, 5'd2, 3'b001));
      emit(enc_r(5'd10, 5'd1, 5'd0, 3'b000, 7'b0000000));
      emit(32'h0010_0073);
    end else if (WKLD == 1) begin
      expected_x10 = 32'd96;
      emit(enc_i(5'd1, 5'd0, 0, 3'b000, 7'b0010011));
      emit(enc_i(5'd2, 5'd0, 0, 3'b000, 7'b0010011));
      emit(enc_i(5'd4, 5'd0, 8, 3'b000, 7'b0010011));
      loop_pc = pc;
      emit(enc_i(5'd3, 5'd0, 0, 3'b000, 7'b0010011));
      inner_pc = pc;
      emit(enc_i(5'd5, 5'd3, 1, 3'b111, 7'b0010011));
      emit(enc_b(12, 5'd0, 5'd5, 3'b000));
      emit(enc_i(5'd1, 5'd1, 1, 3'b000, 7'b0010011));
      emit(enc_j(5'd0, 8));
      emit(enc_i(5'd1, 5'd1, 2, 3'b000, 7'b0010011));
      emit(enc_i(5'd3, 5'd3, 1, 3'b000, 7'b0010011));
      emit(enc_b(inner_pc - pc, 5'd4, 5'd3, 3'b001));
      emit(enc_i(5'd2, 5'd2, 1, 3'b000, 7'b0010011));
      emit(enc_b(loop_pc - pc, 5'd4, 5'd2, 3'b001));
      emit(enc_r(5'd10, 5'd1, 5'd0, 3'b000, 7'b0000000));
      emit(32'h0010_0073);
    end else begin
      expected_x10 = 32'd48;
      emit(enc_i(5'd10, 5'd0, 0,  3'b000, 7'b0010011));
      emit(enc_i(5'd2,  5'd0, 0,  3'b000, 7'b0010011));
      emit(enc_i(5'd3,  5'd0, 16, 3'b000, 7'b0010011));
      loop_pc = pc;
      emit(enc_j(5'd1, 16));
      emit(enc_i(5'd2, 5'd2, 1, 3'b000, 7'b0010011));
      emit(enc_b(loop_pc - pc, 5'd3, 5'd2, 3'b001));
      emit(32'h0010_0073);
      emit(enc_i(5'd10, 5'd10, 3, 3'b000, 7'b0010011));
      emit(enc_i(5'd0, 5'd1, 0, 3'b000, 7'b1100111));
    end
    rst_n = 1'b0;
    repeat (2) @(posedge clk);
    rst_n = 1'b1;
    sim_active = 1'b1;
    while (cycle_count < 5000) begin @(posedge clk); cycle_count++; end
    $fatal(1, "FAIL: timeout WKLD=%0d BP_EN=%0d", WKLD, BP_EN);
  end

  always_ff @(posedge clk) begin
    if (sim_active && dut.memwb_valid_q) begin
      retire_count <= retire_count + 1;
      if (dut.wb_rd_we && (dut.wb_rd_addr == 5'd10)) last_x10 <= dut.wb_rd_data;
      if (dut.memwb_ctrl_q.is_ebreak) begin
        int unsigned br_t, br_m, j_t, j_m, tot_t, tot_m;
        real cpi, br_rate, tot_rate;
        if (last_x10 !== expected_x10)
          $fatal(1, "FAIL [WKLD=%0d BP=%0d]: x10=%0d exp=%0d", WKLD, BP_EN, last_x10, expected_x10);
        br_t = dut.bp_br_total_q; br_m = dut.bp_br_mispred_q;
        j_t  = dut.bp_j_total_q;  j_m  = dut.bp_j_mispred_q;
        tot_t = br_t + j_t; tot_m = br_m + j_m;
        cpi = real'(cycle_count) / real'(retire_count + 1);
        br_rate  = (br_t > 0) ? (100.0 * real'(br_m) / real'(br_t)) : 0.0;
        tot_rate = (tot_t > 0) ? (100.0 * real'(tot_m) / real'(tot_t)) : 0.0;
        $display("PASS [WKLD=%0d BP_EN=%0d] x10=%0d | cyc=%0d ret=%0d CPI=%.3f | br=%0d/%0d (%.1f%% miss) | j=%0d/%0d | all=%0d/%0d (%.1f%% miss)",
                 WKLD, BP_EN, last_x10, cycle_count, retire_count + 1, cpi, br_m, br_t, br_rate, j_m, j_t, tot_m, tot_t, tot_rate);
        $finish;
      end
    end
  end
endmodule
