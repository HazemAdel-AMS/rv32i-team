// ============================================================
// tb_cache.sv — Standalone Testbench for rtl/cache.sv
// Matches repo style (tb_tlb.sv) and dmem.sv timing.
// ============================================================
module tb_cache #(
    parameter int NUM_SETS   = 16,
    parameter int BLOCK_SIZE = 16,
    parameter int ASSOC      = 1
);
  logic        clk = 1'b0;
  logic        rst_n;

  logic        req_valid;
  logic        req_we;
  logic [31:0] req_addr;
  logic [31:0] req_wdata;
  logic [1:0]  req_size;
  logic [31:0] resp_rdata;
  logic        resp_ready;

  logic        mem_req_valid;
  logic        mem_req_we;
  logic [31:0] mem_req_addr;
  logic [31:0] mem_req_wdata;
  logic [31:0] mem_resp_rdata;
  logic        mem_resp_ready;

  initial forever #5 clk = ~clk;

  cache #(
      .NUM_SETS  (NUM_SETS),
      .BLOCK_SIZE(BLOCK_SIZE),
      .ASSOC     (ASSOC)
  ) dut (.*);

  // Byte-addressed backing memory matching dmem.sv (comb read, posedge write)
  localparam int MEM_BYTES = 16384;
  localparam int ADDR_W    = $clog2(MEM_BYTES);
  logic [7:0] ref_mem [0:MEM_BYTES-1];

  function automatic logic [31:0] read_word(input logic [31:0] addr);
    logic [ADDR_W-1:0] a0, a1, a2, a3;
    a0 = addr[ADDR_W-1:0];
    a1 = a0 + ADDR_W'(1);
    a2 = a0 + ADDR_W'(2);
    a3 = a0 + ADDR_W'(3);
    return {ref_mem[a3], ref_mem[a2], ref_mem[a1], ref_mem[a0]};
  endfunction

  function automatic logic [31:0] next_rng(input logic [31:0] s);
    logic [31:0] x;
    x = s;
    x ^= x << 13;
    x ^= x >> 17;
    x ^= x << 5;
    return x;
  endfunction

  // Poison value when mem_resp_ready==0 to catch invalid sampling
  always_comb begin
    if (mem_req_valid && !mem_req_we && mem_resp_ready)
      mem_resp_rdata = read_word(mem_req_addr);
    else
      mem_resp_rdata = 32'hDEAD_BEEF;
  end

  always_ff @(posedge clk) begin
    if (mem_req_valid && mem_req_we && mem_resp_ready) begin
      unique case (req_size)
        2'b00: begin
          ref_mem[mem_req_addr[ADDR_W-1:0]] <= mem_req_wdata[7:0];
        end
        2'b01: begin
          ref_mem[mem_req_addr[ADDR_W-1:0]]              <= mem_req_wdata[7:0];
          ref_mem[mem_req_addr[ADDR_W-1:0] + ADDR_W'(1)] <= mem_req_wdata[15:8];
        end
        default: begin
          ref_mem[mem_req_addr[ADDR_W-1:0]]              <= mem_req_wdata[7:0];
          ref_mem[mem_req_addr[ADDR_W-1:0] + ADDR_W'(1)] <= mem_req_wdata[15:8];
          ref_mem[mem_req_addr[ADDR_W-1:0] + ADDR_W'(2)] <= mem_req_wdata[23:16];
          ref_mem[mem_req_addr[ADDR_W-1:0] + ADDR_W'(3)] <= mem_req_wdata[31:24];
        end
      endcase
    end
  end

  int total_ops    = 0;
  int total_stalls = 0;

  task automatic do_op(
      input  logic        we,
      input  logic [31:0] addr,
      input  logic [31:0] wdata,
      input  logic [1:0]  sz,
      input  int          ptw_busy_cycles,
      output logic [31:0] rdata_out,
      output int          stalls
  );
    int busy_left;
    busy_left = ptw_busy_cycles;
    stalls    = 0;
    rdata_out = 32'd0;

    req_valid      = 1'b1;
    req_we         = we;
    req_addr       = addr;
    req_wdata      = wdata;
    req_size       = sz;
    mem_resp_ready = (busy_left == 0);
    #1;

    while (!resp_ready) begin
      stalls++;
      if (stalls > 50) $fatal(1, "TIMEOUT addr=%h we=%b", addr, we);
      @(posedge clk); #1;
      if (busy_left > 0) busy_left--;
      mem_resp_ready = (busy_left == 0);
      #1;
    end

    rdata_out = resp_rdata;
    @(posedge clk);
    #1;
    req_valid      = 1'b0;
    mem_resp_ready = 1'b1;
    #1;

    total_ops++;
    total_stalls += stalls;
  endtask

  task automatic check_read(
      input string       name,
      input logic [31:0] addr,
      input int          exp_stalls,
      input int          ptw_busy_cycles
  );
    logic [31:0] got, exp;
    int cyc;
    exp = read_word(addr);
    do_op(1'b0, addr, 32'd0, 2'b10, ptw_busy_cycles, got, cyc);
    if (got !== exp)
      $fatal(1, "FAIL [%s]: addr=%h got=%h exp=%h", name, addr, got, exp);
    if (exp_stalls >= 0 && cyc != exp_stalls)
      $fatal(1, "FAIL [%s]: addr=%h stalls=%0d exp=%0d", name, addr, cyc, exp_stalls);
    $display("PASS [%s]: addr=%h data=%h stalls=%0d", name, addr, got, cyc);
  endtask

  logic [31:0] dummy, got_w, exp_w, rng;
  int          cyc;

  initial begin
    $dumpfile("cache_dump.vcd");
    $dumpvars(0, tb_cache);

    // Seed backing memory with distinct words
    for (int i = 0; i < MEM_BYTES; i += 4) begin
      logic [31:0] w;
      w = 32'hA000_0000 ^ (32'(i) * 32'h9E37_79B1);
      ref_mem[i]     = w[7:0];
      ref_mem[i + 1] = w[15:8];
      ref_mem[i + 2] = w[23:16];
      ref_mem[i + 3] = w[31:24];
    end

    rst_n          = 1'b0;
    req_valid      = 1'b0;
    req_we         = 1'b0;
    req_addr       = 32'd0;
    req_wdata      = 32'd0;
    req_size       = 2'b10;
    mem_resp_ready = 1'b1;

    repeat (2) @(posedge clk);
    rst_n = 1'b1;
    @(posedge clk);
    #1;

    // 1. Cold miss + read hit
    check_read("1_cold_miss", 32'h0000_0004, 5, 0);
    check_read("1_read_hit",  32'h0000_0004, 0, 0);

    // 2. Spatial locality (same 16-byte line 0x000..0x00C)
    check_read("2_spatial_w0", 32'h0000_0000, 0, 0);
    check_read("2_spatial_w2", 32'h0000_0008, 0, 0);
    check_read("2_spatial_w3", 32'h0000_000C, 0, 0);

    // 3. Conflict test: 0x000 and 0x100 share set 0
    check_read("3_conflict_B", 32'h0000_0100, 5, 0);
    check_read("3_conflict_A", 32'h0000_0000, (ASSOC == 1) ? 5 : 0, 0);

    // 4. Store hits (sw / sh / sb) + readback coherence
    do_op(1'b1, 32'h0000_0000, 32'h1234_5678, 2'b10, 0, dummy, cyc);
    if (cyc != 0) $fatal(1, "FAIL [4_sw_hit]: stalls=%0d", cyc);
    do_op(1'b1, 32'h0000_0002, 32'h0000_BEEF, 2'b01, 0, dummy, cyc);
    if (cyc != 0) $fatal(1, "FAIL [4_sh_hit]: stalls=%0d", cyc);
    do_op(1'b1, 32'h0000_0001, 32'h0000_00AA, 2'b00, 0, dummy, cyc);
    if (cyc != 0) $fatal(1, "FAIL [4_sb_hit]: stalls=%0d", cyc);
    check_read("4_after_subword_stores", 32'h0000_0000, 0, 0);

    // 5. Store miss (write-through, no-write-allocate: must keep 0x000)
    do_op(1'b1, 32'h0000_0200, 32'hCAFE_BABE, 2'b10, 0, dummy, cyc);
    if (cyc != 0) $fatal(1, "FAIL [5_sw_miss]: stalls=%0d", cyc);
    check_read("5_kept_0x000",   32'h0000_0000, 0, 0);
    check_read("5_read_0x200",   32'h0000_0200, 5, 0);

    // 6. PTW contention (mem_resp_ready=0 with poisoned data)
    // Read miss spends 1 busy cycle in S_IDLE (no dmem read) + 1 busy cycle in S_FILL => 5 + 1 = 6 stalls
    check_read("6_ptw_busy_refill", 32'h0000_0304, 6, 2);
    do_op(1'b1, 32'h0000_0304, 32'h55AA_1122, 2'b10, 2, dummy, cyc);
    if (cyc != 2) $fatal(1, "FAIL [6_ptw_busy_store]: stalls=%0d", cyc);
    check_read("6_after_ptw_store", 32'h0000_0304, 0, 0);

    // 7. Randomized stress test (500 aligned accesses in 1 KB)
    rng = 32'h1357_2468;
    for (int i = 0; i < 500; i++) begin
      logic [31:0] base, addr;
      rng  = next_rng(rng);
      base = {22'd0, rng[7:0], 2'b00};
      if (rng[10:9] == 2'b00) begin
        // Store (word/half/byte)
        if (rng[12:11] == 2'b00) begin
          addr = base + {30'd0, rng[14:13]};
          do_op(1'b1, addr, rng, 2'b00, 0, dummy, cyc);
        end else if (rng[12:11] == 2'b01) begin
          addr = base + {30'd0, rng[13], 1'b0};
          do_op(1'b1, addr, rng, 2'b01, 0, dummy, cyc);
        end else begin
          do_op(1'b1, base, rng, 2'b10, 0, dummy, cyc);
        end
      end else begin
        exp_w = read_word(base);
        do_op(1'b0, base, 32'd0, 2'b10, 0, got_w, cyc);
        if (got_w !== exp_w)
          $fatal(1, "FAIL [7_rand_%0d]: addr=%h got=%h exp=%h", i, base, got_w, exp_w);
      end
    end
    $display("PASS [7_random_500]: 500 randomized accesses matched");

    // Verify internal performance counters match exact counts
    if ((dut.hit_count_q + dut.miss_count_q) !== 32'(total_ops))
      $fatal(1, "FAIL [counters]: hits(%0d)+misses(%0d) != ops(%0d)",
             dut.hit_count_q, dut.miss_count_q, total_ops);
    if (dut.stall_cycle_count_q !== 32'(total_stalls))
      $fatal(1, "FAIL [stall_counter]: got=%0d exp=%0d",
             dut.stall_cycle_count_q, total_stalls);

    $display("ALL CACHE TESTS PASSED! (ASSOC=%0d, ops=%0d, hits=%0d, misses=%0d, hit_rate=%.1f%%, stalls=%0d)",
             ASSOC, total_ops, dut.hit_count_q, dut.miss_count_q,
             100.0 * real'(dut.hit_count_q) / real'(total_ops),
             dut.stall_cycle_count_q);
    $finish;
  end
endmodule
