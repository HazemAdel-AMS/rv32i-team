module tb_tlb;
  logic        clk = 1'b0;
  logic        rst_n;
  logic        vm_en;
  logic        tlb_flush;
  logic [31:0] pt_base;
  logic        stall_in;

  logic        lookup_valid;
  logic        is_write;
  logic [31:0] vaddr;
  logic        tlb_hit;
  logic        tlb_valid;
  logic        tlb_stall;
  logic        page_fault;
  logic [31:0] paddr;

  logic        ptw_req;
  logic [31:0] ptw_addr;
  logic [31:0] ptw_rdata;
  logic        ptw_ready;

  logic [31:0] hit_count;
  logic [31:0] miss_count;

  initial forever #5 clk = ~clk;

  tlb #(.ENTRIES(8), .PAGE_BITS(12)) dut (.*);

  // Mock page table in memory (64 entries at pt_base = 0x3000)
  logic [31:0] pt_mem [0:63];
  assign ptw_ready = 1'b1;
  assign ptw_rdata = ptw_req ? pt_mem[(ptw_addr - pt_base) >> 2] : 32'd0;

  function automatic logic [31:0] make_pte(logic [19:0] ppn, logic w, logic r, logic v);
    return {ppn, 9'd0, w, r, v};
  endfunction

  task automatic do_lookup(
      input  logic [31:0] va,
      input  logic        wr,
      output logic [31:0] out_pa,
      output logic        out_fault,
      output logic        out_hit,
      output logic        out_valid,
      output int          cycles
  );
    cycles       = 0;
    lookup_valid = 1'b1;
    is_write     = wr;
    vaddr        = va;
    #1;
    while (tlb_stall) begin
      cycles++;
      @(posedge clk);
      #1;
    end
    out_pa    = paddr;
    out_fault = page_fault;
    out_hit   = tlb_hit;
    out_valid = tlb_valid;
    @(posedge clk);
    #1;
    lookup_valid = 1'b0;
  endtask

  logic [31:0] pa;
  logic        flt, hit, val;
  int          cyc;

  initial begin
    // VPN 0..15 -> PPN = VPN + 0x10 (R/W valid)
    // VPN 20    -> PPN = 0x55 (Read-Only: R=1, W=0, V=1)
    // VPN 21    -> Invalid (V=0)
    for (int i = 0; i < 64; i++) pt_mem[i] = 32'd0;
    for (int i = 0; i < 16; i++) pt_mem[i] = make_pte(20'(i + 16), 1'b1, 1'b1, 1'b1);
    pt_mem[20] = make_pte(20'h00055, 1'b0, 1'b1, 1'b1);
    pt_mem[21] = make_pte(20'h00066, 1'b1, 1'b1, 1'b0);

    rst_n        = 1'b0;
    vm_en        = 1'b0;
    tlb_flush    = 1'b0;
    pt_base      = 32'h0000_3000;
    stall_in     = 1'b0;
    lookup_valid = 1'b0;
    is_write     = 1'b0;
    vaddr        = 32'd0;

    repeat (2) @(posedge clk);
    rst_n = 1'b1;
    @(posedge clk);

    // 1. VM disabled bypass test
    do_lookup(32'h0000_1234, 1'b0, pa, flt, hit, val, cyc);
    if (pa !== 32'h0000_1234 || flt || !hit || !val || cyc != 0)
      $fatal(1, "FAIL: VM bypass");
    $display("PASS 1: VM disabled identity bypass");

    vm_en = 1'b1;

    // 2. Cold miss -> PTW -> refill (VPN 2 -> PPN 0x12)
    do_lookup(32'h0000_2ABC, 1'b0, pa, flt, hit, val, cyc);
    if (pa !== 32'h0001_2ABC || flt || !hit || !val || cyc != 2)
      $fatal(1, "FAIL: Cold miss pa=%h flt=%b cyc=%0d", pa, flt, cyc);
    $display("PASS 2: Cold miss + PTW refill (pa=%h, stall_cycles=%0d)", pa, cyc);

    // 3. Same page hit -> 0 stall cycles
    do_lookup(32'h0000_2004, 1'b1, pa, flt, hit, val, cyc);
    if (pa !== 32'h0001_2004 || flt || !hit || !val || cyc != 0)
      $fatal(1, "FAIL: TLB hit pa=%h flt=%b cyc=%0d", pa, flt, cyc);
    $display("PASS 3: TLB hit (pa=%h, stall_cycles=%0d)", pa, cyc);

    // 4. Read-Only page: read succeeds, write faults on cached TLB entry
    do_lookup(32'h0001_4010, 1'b0, pa, flt, hit, val, cyc);
    if (pa !== 32'h0005_5010 || flt || !val) $fatal(1, "FAIL: RO read");
    do_lookup(32'h0001_4010, 1'b1, pa, flt, hit, val, cyc);
    if (!flt || val || cyc != 0) $fatal(1, "FAIL: RO write should fault on hit");
    $display("PASS 4: Read-Only permission fault detected");

    // 5. Invalid PTE page fault (VPN 21)
    do_lookup(32'h0001_5000, 1'b0, pa, flt, hit, val, cyc);
    if (!flt || val) $fatal(1, "FAIL: Invalid PTE did not fault");
    $display("PASS 5: Invalid PTE (V=0) page fault detected");

    // 6. Flush + True-LRU eviction test
    tlb_flush = 1'b1; @(posedge clk); #1; tlb_flush = 1'b0; @(posedge clk); #1;
    for (int i = 0; i < 8; i++) begin
      do_lookup({20'(i), 12'h000}, 1'b0, pa, flt, hit, val, cyc);
      if (cyc != 2 || !val) $fatal(1, "FAIL: Fill VPN %0d expected miss", i);
    end
    // Touch VPN 0 so VPN 1 becomes LRU
    do_lookup(32'h0000_0008, 1'b0, pa, flt, hit, val, cyc);
    if (cyc != 0) $fatal(1, "FAIL: VPN 0 should hit");
    // Insert VPN 8 -> should evict VPN 1, keeping VPN 0
    do_lookup(32'h0000_8000, 1'b0, pa, flt, hit, val, cyc);
    if (cyc != 2) $fatal(1, "FAIL: VPN 8 should miss");
    // Verify VPN 0 still hits and VPN 1 misses
    do_lookup(32'h0000_0010, 1'b0, pa, flt, hit, val, cyc);
    if (cyc != 0) $fatal(1, "FAIL: LRU evicted VPN 0 instead of VPN 1");
    do_lookup(32'h0000_1000, 1'b0, pa, flt, hit, val, cyc);
    if (cyc != 2) $fatal(1, "FAIL: VPN 1 should have been evicted");
    $display("PASS 6: True-LRU eviction verified");

    $display("ALL TLB TESTS PASSED! (hits=%0d, misses=%0d)", hit_count, miss_count);
    $finish;
  end
endmodule
