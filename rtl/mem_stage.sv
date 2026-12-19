// ============================================================
// mem_stage.sv — Phase 3 Data Memory Stage
// Pipeline order (PIPT): MEM (vaddr) -> TLB -> Cache -> dmem
// PTW reads PTEs directly from dmem while tlb_stall == 1.
// ============================================================
module mem_stage import rv32i_pkg::*; #(
    parameter int CACHE_SETS  = 16,
    parameter int CACHE_BLK   = 16,
    parameter int CACHE_ASSOC = 1
) (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        valid,
    input  ctrl_t       ctrl,
    input  logic [31:0] alu_result,     // Virtual byte address
    input  logic [31:0] store_data,

    // Virtual memory controls
    input  logic        vm_en,
    input  logic        tlb_flush,
    input  logic [31:0] pt_base,

    // Outputs to pipeline / exception unit / counters
    output logic [31:0] mem_rdata,
    output logic        mem_stall,
    output logic        page_fault,
    output logic [31:0] tlb_hit_count,
    output logic [31:0] tlb_miss_count
);

  logic        mem_req;
  /* verilator lint_off UNUSEDSIGNAL */
  logic        tlb_hit_unused;
  /* verilator lint_on UNUSEDSIGNAL */
  logic        tlb_valid, tlb_stall;
  logic [31:0] paddr;

  logic        ptw_req;
  logic [31:0] ptw_addr, ptw_rdata;

  logic        cache_req_valid, cache_resp_ready, cache_stall;
  logic [31:0] cache_resp_rdata;
  logic        cache_mem_req_valid, cache_mem_req_we;
  logic [31:0] cache_mem_req_addr, cache_mem_req_wdata;

  logic [7:0]  load_byte;
  logic [15:0] load_half;

  logic [31:0] dmem_addr, dmem_wdata, dmem_rdata;
  logic        dmem_we, dmem_unsigned;
  logic [1:0]  dmem_size;

  assign mem_req = valid && (ctrl.mem_read || ctrl.mem_write);

  // ---------------- TLB + Single-Level PTW ----------------
  tlb #(
      .ENTRIES  (8),
      .PAGE_BITS(12)
  ) tlb_inst (
      .clk         (clk),
      .rst_n       (rst_n),
      .vm_en       (vm_en),
      .tlb_flush   (tlb_flush),
      .pt_base     (pt_base),
      .stall_in    (cache_stall),
      .lookup_valid(mem_req),
      .is_write    (ctrl.mem_write),
      .vaddr       (alu_result),
      .tlb_hit     (tlb_hit_unused),
      .tlb_valid   (tlb_valid),
      .tlb_stall   (tlb_stall),
      .page_fault  (page_fault),
      .paddr       (paddr),
      .ptw_req     (ptw_req),
      .ptw_addr    (ptw_addr),
      .ptw_rdata   (ptw_rdata),
      .ptw_ready   (1'b1),
      .hit_count   (tlb_hit_count),
      .miss_count  (tlb_miss_count)
  );

  // ---------------- Configurable Cache (DM / 2-Way) ----------------
  assign cache_req_valid = mem_req && tlb_valid && !page_fault;

  cache #(
      .NUM_SETS  (CACHE_SETS),
      .BLOCK_SIZE(CACHE_BLK),
      .ASSOC     (CACHE_ASSOC)
  ) cache_inst (
      .clk           (clk),
      .rst_n         (rst_n),
      .req_valid     (cache_req_valid),
      .req_we        (ctrl.mem_write),
      .req_addr      (paddr),
      .req_wdata     (store_data),
      .req_size      (ctrl.mem_size),
      .resp_rdata    (cache_resp_rdata),
      .resp_ready    (cache_resp_ready),
      .mem_req_valid (cache_mem_req_valid),
      .mem_req_we    (cache_mem_req_we),
      .mem_req_addr  (cache_mem_req_addr),
      .mem_req_wdata (cache_mem_req_wdata),
      .mem_resp_rdata(dmem_rdata),
      .mem_resp_ready(!ptw_req)
  );

  assign cache_stall = cache_req_valid && !cache_resp_ready;
  assign mem_stall   = tlb_stall || cache_stall;

  // Subword load extract/extend (cache always returns full aligned 32-bit word)
  always_comb begin
    unique case (paddr[1:0])
      2'b00:   load_byte = cache_resp_rdata[7:0];
      2'b01:   load_byte = cache_resp_rdata[15:8];
      2'b10:   load_byte = cache_resp_rdata[23:16];
      default: load_byte = cache_resp_rdata[31:24];
    endcase
    load_half = paddr[1] ? cache_resp_rdata[31:16] : cache_resp_rdata[15:0];

    unique case (ctrl.mem_size)
      2'b00:   mem_rdata = ctrl.mem_unsigned ? {24'd0, load_byte}  : {{24{load_byte[7]}},  load_byte};
      2'b01:   mem_rdata = ctrl.mem_unsigned ? {16'd0, load_half}  : {{16{load_half[15]}}, load_half};
      default: mem_rdata = cache_resp_rdata;
    endcase
  end

  // ---------------- dmem Address/Control Mux (PTW vs Cache) ----------------
  // Force full 32-bit word reads for PTW and cache refills; only writes use ctrl.mem_size
  assign dmem_addr     = ptw_req ? ptw_addr : cache_mem_req_addr;
  assign dmem_wdata    = ptw_req ? 32'd0    : cache_mem_req_wdata;
  assign dmem_we       = ptw_req ? 1'b0     : (cache_mem_req_valid && cache_mem_req_we);
  assign dmem_size     = (ptw_req || !cache_mem_req_we) ? 2'b10 : ctrl.mem_size;
  assign dmem_unsigned = 1'b0;
  assign ptw_rdata     = dmem_rdata;

  dmem #(.BYTES(16384)) dmem_inst (
      .clk        (clk),
      .addr       (dmem_addr),
      .wdata      (dmem_wdata),
      .we         (dmem_we),
      .size       (dmem_size),
      .is_unsigned(dmem_unsigned),
      .rdata      (dmem_rdata)
  );

endmodule : mem_stage
