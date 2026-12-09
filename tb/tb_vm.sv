`timescale 1ns/1ps

module tb_vm;
  logic clk   = 1'b0;
  logic rst_n = 1'b0;

  core_top #(
      .VM_EN  (1'b1),
      .PT_BASE(32'h0000_3000)
  ) dut (
      .clk  (clk),
      .rst_n(rst_n)
  );

  always #5 clk <= ~clk;

  int          cycle_count  = 0;
  bit          sim_active   = 1'b0;
  int          retire_count = 0;
  logic [31:0] last_x10     = 32'd0;

  task automatic write_pte(input int vpn, input logic [19:0] ppn,
                           input logic w, input logic r, input logic v);
    logic [31:0] pte;
    int          addr;
    pte  = {ppn, 9'd0, w, r, v};
    addr = 32'h3000 + (vpn << 2);
    dut.mem_stage_inst.dmem_inst.mem[addr + 0] = pte[7:0];
    dut.mem_stage_inst.dmem_inst.mem[addr + 1] = pte[15:8];
    dut.mem_stage_inst.dmem_inst.mem[addr + 2] = pte[23:16];
    dut.mem_stage_inst.dmem_inst.mem[addr + 3] = pte[31:24];
  endtask

  function automatic logic [31:0] read_dmem_word(input int addr);
    return {dut.mem_stage_inst.dmem_inst.mem[addr + 3],
            dut.mem_stage_inst.dmem_inst.mem[addr + 2],
            dut.mem_stage_inst.dmem_inst.mem[addr + 1],
            dut.mem_stage_inst.dmem_inst.mem[addr + 0]};
  endfunction

  initial begin
    $readmemh("tb/programs/vm_test.hex", dut.if_stage_inst.imem_inst.mem);

    // VPN 0x10 -> PPN 0 (PA 0x0000), VPN 0x11 -> PPN 1 (PA 0x1000), VPN 0x12 -> PPN 2 (PA 0x2000)
    write_pte(16, 20'd0, 1'b1, 1'b1, 1'b1);
    write_pte(17, 20'd1, 1'b1, 1'b1, 1'b1);
    write_pte(18, 20'd2, 1'b1, 1'b1, 1'b1);

    rst_n = 1'b0;
    repeat (2) @(posedge clk);
    rst_n = 1'b1;
    sim_active = 1'b1;

    while (cycle_count < 2000) begin
      @(posedge clk);
      cycle_count++;
    end
    $fatal(1, "FAIL: tb_vm timed out");
  end

  always_ff @(posedge clk) begin
    if (sim_active && dut.memwb_valid_q) begin
      retire_count <= retire_count + 1;
      if (dut.wb_rd_we && (dut.wb_rd_addr == 5'd10)) begin
        last_x10 <= dut.wb_rd_data;
      end
      if (dut.memwb_ctrl_q.is_ebreak) begin
        logic [31:0] pa0, pa1, pa2;
        int unsigned hits, misses, total_mem;
        real hit_rate, cpi;

        pa0 = read_dmem_word(32'h0008);
        pa1 = read_dmem_word(32'h1008);
        pa2 = read_dmem_word(32'h2008);

        if (last_x10 !== 32'd180)
          $fatal(1, "FAIL: x10=%0d (expected 180)", last_x10);
        if (pa0 !== 32'd10 || pa1 !== 32'd20 || pa2 !== 32'd30)
          $fatal(1, "FAIL: PA translation mismatch pa0=%0d pa1=%0d pa2=%0d", pa0, pa1, pa2);

        hits      = dut.mem_stage_inst.tlb_inst.hit_count;
        misses    = dut.mem_stage_inst.tlb_inst.miss_count;
        total_mem = hits + misses;
        hit_rate  = (total_mem > 0) ? (100.0 * real'(hits) / real'(total_mem)) : 0.0;
        cpi       = real'(cycle_count) / real'(retire_count + 1);

        $display("============================================================");
        $display("PASS: End-to-End VM_EN=1 Core Test");
        $display("  x10 Sum        : %0d (expected 180)", last_x10);
        $display("  PA[0x0008/1008/2008] = %0d / %0d / %0d", pa0, pa1, pa2);
        $display("  Cycles         : %0d", cycle_count);
        $display("  Retired Instrs : %0d", retire_count + 1);
        $display("  CPI            : %.3f", cpi);
        $display("  TLB Hits       : %0d", hits);
        $display("  TLB Misses     : %0d", misses);
        $display("  TLB Hit Rate   : %.2f%%", hit_rate);
        $display("============================================================");
        $finish;
      end
    end
  end
endmodule
