`timescale 1ns/1ps
module tb_phase3_vm_fault #(parameter int CASE = 0);
  logic clk = 1'b0, rst_n = 1'b0;
  core_top #(.VM_EN(1'b1), .PT_BASE(32'h0000_3000)) dut (.clk(clk), .rst_n(rst_n));
  always #5 clk <= ~clk;

  function automatic logic [31:0] enc_i(input logic [4:0] rd, rs1, input int imm, input logic [2:0] f3, input logic [6:0] opc);
    logic [11:0] o; o = 12'(imm); return {o, rs1, f3, rd, opc};
  endfunction
  function automatic logic [31:0] enc_s(input logic [4:0] rs2, rs1, input int imm, input logic [2:0] f3);
    logic [11:0] o; o = 12'(imm); return {o[11:5], rs2, rs1, f3, o[4:0], 7'b0100011};
  endfunction
  function automatic logic [31:0] enc_u(input logic [4:0] rd, input int imm20);
    return {20'(imm20), rd, 7'b0110111};
  endfunction
  function automatic logic [31:0] enc_j(input logic [4:0] rd, input int imm);
    logic [20:0] o; o = 21'(imm); return {o[20], o[10:1], o[11], o[19:12], rd, 7'b1101111};
  endfunction
  task automatic write_pte(input int vpn, input logic [19:0] ppn, input logic w, r, v);
    logic [31:0] pte; int a; pte = {ppn, 9'd0, w, r, v}; a = 32'h3000 + (vpn << 2);
    for (int i = 0; i < 4; i++) dut.mem_stage_inst.dmem_inst.mem[a + i] = pte[i*8 +: 8];
  endtask
  task automatic write_dmem_word(input int a, input logic [31:0] d);
    for (int i = 0; i < 4; i++) dut.mem_stage_inst.dmem_inst.mem[a + i] = d[i*8 +: 8];
  endtask
  function automatic logic [31:0] read_dmem_word(input int a);
    return {dut.mem_stage_inst.dmem_inst.mem[a+3], dut.mem_stage_inst.dmem_inst.mem[a+2],
            dut.mem_stage_inst.dmem_inst.mem[a+1], dut.mem_stage_inst.dmem_inst.mem[a+0]};
  endfunction

  int pc = 0, cycle_count = 0;
  bit sim_active = 1'b0, saw_fault = 1'b0;
  logic [31:0] exp_cause, exp_mepc, last_x10 = 32'd0, last_x11 = 32'd0;
  task automatic emit(input logic [31:0] ins);
    dut.if_stage_inst.imem_inst.mem[pc >> 2] = ins; pc = pc + 4;
  endtask

  initial begin
    emit(enc_j(5'd0, 16)); emit(32'h0010_0073); emit(32'h0000_0013); emit(32'h0000_0013);
    if (CASE == 0) begin
      exp_cause = 32'd13; exp_mepc = 32'h18;
      write_pte(16, 20'd0, 1'b1, 1'b1, 1'b0);            // V=0 load fault
      emit(enc_u(5'd10, 32'h12345)); emit(enc_u(5'd2, 32'h10));
      emit(enc_i(5'd10, 5'd2, 0, 3'b010, 7'b0000011));
      emit(enc_i(5'd10, 5'd0, 99, 3'b000, 7'b0010011)); emit(32'h0010_0073);
    end else if (CASE == 1) begin
      exp_cause = 32'd15; exp_mepc = 32'h18;
      write_dmem_word(32'h0008, 32'hCAFE_BABE);
      write_pte(16, 20'd0, 1'b0, 1'b1, 1'b1);            // RO cold store fault
      emit(enc_u(5'd2, 32'h10)); emit(enc_i(5'd3, 5'd0, 77, 3'b000, 7'b0010011));
      emit(enc_s(5'd3, 5'd2, 8, 3'b010));
      emit(enc_i(5'd10, 5'd0, 99, 3'b000, 7'b0010011)); emit(32'h0010_0073);
    end else if (CASE == 2) begin
      exp_cause = 32'd15; exp_mepc = 32'h18;
      write_dmem_word(32'h1008, 32'hAAAA_5555);
      write_pte(17, 20'd1, 1'b1, 1'b1, 1'b0);            // V=0 store fault
      emit(enc_u(5'd2, 32'h11)); emit(enc_i(5'd3, 5'd0, 55, 3'b000, 7'b0010011));
      emit(enc_s(5'd3, 5'd2, 8, 3'b010));
      emit(enc_i(5'd10, 5'd0, 99, 3'b000, 7'b0010011)); emit(32'h0010_0073);
    end else begin
      exp_cause = 32'd15; exp_mepc = 32'h1c;
      write_dmem_word(32'h0008, 32'h1122_3344);
      write_pte(16, 20'd0, 1'b0, 1'b1, 1'b1);            // Load fills TLB, store hits & faults
      emit(enc_u(5'd2, 32'h10)); emit(enc_i(5'd11, 5'd2, 8, 3'b010, 7'b0000011));
      emit(enc_i(5'd3, 5'd0, 88, 3'b000, 7'b0010011)); emit(enc_s(5'd3, 5'd2, 8, 3'b010));
      emit(enc_i(5'd10, 5'd0, 99, 3'b000, 7'b0010011)); emit(32'h0010_0073);
    end
    rst_n = 1'b0; repeat (2) @(posedge clk); rst_n = 1'b1; sim_active = 1'b1;
    while (cycle_count < 200) begin @(posedge clk); cycle_count++; end
    $fatal(1, "FAIL [CASE=%0d]: timeout", CASE);
  end

  always_ff @(posedge clk) if (sim_active) begin
    if (dut.mem_page_fault) begin
      saw_fault <= 1'b1;
      if (dut.mem_stall) $fatal(1, "FAIL [CASE=%0d]: mem_stall=1 with page_fault=1", CASE);
    end
    if (dut.memwb_valid_q) begin
      if (dut.wb_rd_we && dut.wb_rd_addr == 5'd10) last_x10 <= dut.wb_rd_data;
      if (dut.wb_rd_we && dut.wb_rd_addr == 5'd11) last_x11 <= dut.wb_rd_data;
      if (dut.memwb_ctrl_q.is_ebreak) begin
        if ((dut.memwb_pc4_q - 32'd4) !== 32'h4) $fatal(1, "FAIL [CASE=%0d]: bad handler PC", CASE);
        if (!saw_fault || dut.mcause_q !== exp_cause || dut.mepc_q !== exp_mepc)
          $fatal(1, "FAIL [CASE=%0d]: saw=%0d mcause=%0d mepc=%08h", CASE, saw_fault, dut.mcause_q, dut.mepc_q);
        if (CASE == 0 && last_x10 !== 32'h1234_5000) $fatal(1, "FAIL [CASE=0]: x10=%08h", last_x10);
        if (CASE == 1 && read_dmem_word(32'h0008) !== 32'hCAFE_BABE) $fatal(1, "FAIL [CASE=1]: dmem modified");
        if (CASE == 2 && read_dmem_word(32'h1008) !== 32'hAAAA_5555) $fatal(1, "FAIL [CASE=2]: dmem modified");
        if (CASE == 3 && (last_x11 !== 32'h1122_3344 || read_dmem_word(32'h0008) !== 32'h1122_3344 ||
            dut.mem_stage_inst.tlb_inst.hit_count !== 32'd1 || dut.mem_stage_inst.tlb_inst.miss_count !== 32'd1))
          $fatal(1, "FAIL [CASE=3]: x11/dmem/TLB mismatch");
        if (last_x10 == 32'd99) $fatal(1, "FAIL [CASE=%0d]: post-fault instr not squashed", CASE);
        $display("PASS [VM_FAULT CASE=%0d] mcause=%0d mepc=%08h cyc=%0d tlb_hit=%0d tlb_miss=%0d",
                 CASE, dut.mcause_q, dut.mepc_q, cycle_count,
                 dut.mem_stage_inst.tlb_inst.hit_count, dut.mem_stage_inst.tlb_inst.miss_count);
        $finish;
      end
    end
  end
endmodule
