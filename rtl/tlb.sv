// ============================================================
// tlb.sv — Phase 3: Fully-Associative TLB + Single-Level PTW
// ------------------------------------------------------------
// - Configurable ENTRIES (default 8), 4 KB pages (PAGE_BITS=12)
// - True-LRU replacement policy
// - Single-level Page Table Walker (PTW):
//     PTE address = pt_base + (VPN << 2)
//     PTE format  = {PPN[31:12], reserved[11:3], W[2], R[1], V[0]}
// - Supports vm_en=0 identity pass-through for non-VM tests
// ============================================================
module tlb #(
    parameter int ENTRIES   = 8,
    parameter int PAGE_BITS = 12  // 4 KB pages
) (
    input  logic        clk,
    input  logic        rst_n,

    // Control
    input  logic        vm_en,        // 0 = identity bypass, 1 = translate
    input  logic        tlb_flush,    // 1 = invalidate all entries
    input  logic [31:0] pt_base,      // Physical base address of page table
    input  logic        stall_in,     // Downstream stall (e.g. cache_stall) to avoid double-counting hits

    // CPU / MEM-stage lookup interface
    input  logic        lookup_valid, // 1 = memory read or write active
    input  logic        is_write,     // 0 = read, 1 = write
    input  logic [31:0] vaddr,
    output logic        tlb_hit,      // 1 = VPN matched in TLB (combinational)
    output logic        tlb_valid,    // 1 = translation valid & permitted (gate cache_req with this)
    output logic        tlb_stall,    // 1 = PTW in progress (freeze pipeline)
    output logic        page_fault,   // 1 = invalid PTE or permission violation (tlb_stall=0)
    output logic [31:0] paddr,

    // Page Table Walker (PTW) direct memory read interface
    output logic        ptw_req,
    output logic [31:0] ptw_addr,
    input  logic [31:0] ptw_rdata,
    input  logic        ptw_ready,

    // Performance counters (for Phase 3 report)
    output logic [31:0] hit_count,
    output logic [31:0] miss_count
);

  localparam int VPN_BITS = 32 - PAGE_BITS;
  localparam int IDX_W    = $clog2(ENTRIES);

  // ---------------- TLB Storage ----------------
  logic                entry_valid [0:ENTRIES-1];
  logic                entry_r     [0:ENTRIES-1];
  logic                entry_w     [0:ENTRIES-1];
  logic [VPN_BITS-1:0] entry_vpn   [0:ENTRIES-1];
  logic [VPN_BITS-1:0] entry_ppn   [0:ENTRIES-1];
  logic [IDX_W-1:0]    lru_age     [0:ENTRIES-1]; // 0 = MRU, ENTRIES-1 = LRU

  // ---------------- PTW FSM ----------------
  typedef enum logic [1:0] {
    S_IDLE  = 2'd0,
    S_WALK  = 2'd1,
    S_FAULT = 2'd2
  } state_t;

  state_t              state_q;
  logic [VPN_BITS-1:0] walk_vpn_q;
  logic                walk_is_write_q;
  logic                just_refilled_q;

  // ---------------- Combinational Lookup ----------------
  logic [VPN_BITS-1:0]  req_vpn;
  logic [PAGE_BITS-1:0] req_off;
  assign req_vpn = vaddr[31:PAGE_BITS];
  assign req_off = vaddr[PAGE_BITS-1:0];

  logic             hit_found;
  logic [IDX_W-1:0] hit_idx;
  logic             has_free;
  logic [IDX_W-1:0] free_idx;
  logic [IDX_W-1:0] lru_idx;
  logic [IDX_W-1:0] victim_idx;

  always_comb begin
    hit_found = 1'b0;
    hit_idx   = '0;
    has_free  = 1'b0;
    free_idx  = '0;
    lru_idx   = '0;

    for (int i = 0; i < ENTRIES; i++) begin
      if (entry_valid[i] && (entry_vpn[i] == req_vpn)) begin
        hit_found = 1'b1;
        hit_idx   = IDX_W'(i);
      end
      if (!entry_valid[i] && !has_free) begin
        has_free = 1'b1;
        free_idx = IDX_W'(i);
      end
      if (lru_age[i] == IDX_W'(ENTRIES - 1)) begin
        lru_idx = IDX_W'(i);
      end
    end

    victim_idx = has_free ? free_idx : lru_idx;
  end

  logic hit_perm_ok;
  assign hit_perm_ok = is_write ? entry_w[hit_idx] : entry_r[hit_idx];

  // ---------------- Outputs ----------------
  always_comb begin
    tlb_hit    = 1'b0;
    tlb_valid  = 1'b0;
    tlb_stall  = 1'b0;
    page_fault = 1'b0;
    paddr      = vaddr;
    ptw_req    = 1'b0;
    ptw_addr   = pt_base + {{(PAGE_BITS-2){1'b0}}, walk_vpn_q, 2'b00};

    if (!vm_en) begin
      // Virtual memory disabled: 0-cycle identity pass-through
      tlb_hit   = lookup_valid;
      tlb_valid = lookup_valid;
      paddr     = vaddr;
    end else begin
      unique case (state_q)
        S_IDLE: begin
          if (lookup_valid) begin
            if (hit_found) begin
              tlb_hit = 1'b1;
              paddr   = {entry_ppn[hit_idx], req_off};
              if (hit_perm_ok) begin
                tlb_valid = 1'b1;
              end else begin
                page_fault = 1'b1;
              end
            end else begin
              // TLB miss -> stall pipeline and start PTW on next cycle
              tlb_stall = 1'b1;
            end
          end
        end

        S_WALK: begin
          tlb_stall = 1'b1;
          ptw_req   = 1'b1;
        end

        S_FAULT: begin
          // Present page fault for 1 cycle with tlb_stall=0
          page_fault = 1'b1;
        end

        default: begin
          tlb_stall = 1'b0;
        end
      endcase
    end
  end

  // ---------------- PTE Decode ----------------
  /* verilator lint_off UNUSEDSIGNAL */
  logic [31:0] pte_word;
  assign pte_word = ptw_rdata;
  /* verilator lint_on UNUSEDSIGNAL */

  logic                pte_v, pte_r, pte_w, pte_perm_ok;
  logic [VPN_BITS-1:0] pte_ppn;

  assign pte_v       = pte_word[0];
  assign pte_r       = pte_word[1];
  assign pte_w       = pte_word[2];
  assign pte_ppn     = pte_word[31:PAGE_BITS];
  assign pte_perm_ok = pte_v && (walk_is_write_q ? pte_w : pte_r);

  // ---------------- Sequential State & LRU Update ----------------
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state_q         <= S_IDLE;
      walk_vpn_q      <= '0;
      walk_is_write_q <= 1'b0;
      just_refilled_q <= 1'b0;
      hit_count       <= 32'd0;
      miss_count      <= 32'd0;
      for (int i = 0; i < ENTRIES; i++) begin
        entry_valid[i] <= 1'b0;
        entry_r[i]     <= 1'b0;
        entry_w[i]     <= 1'b0;
        entry_vpn[i]   <= '0;
        entry_ppn[i]   <= '0;
        lru_age[i]     <= IDX_W'(i);
      end
    end else if (tlb_flush) begin
      state_q         <= S_IDLE;
      just_refilled_q <= 1'b0;
      for (int i = 0; i < ENTRIES; i++) begin
        entry_valid[i] <= 1'b0;
        lru_age[i]     <= IDX_W'(i);
      end
    end else if (vm_en) begin
      unique case (state_q)
        S_IDLE: begin
          if (lookup_valid) begin
            if (hit_found) begin
              // Update LRU on hit (skip if downstream cache is stalling the same access)
              if (!stall_in) begin
                if (!just_refilled_q) begin
                  hit_count <= hit_count + 32'd1;
                end
                just_refilled_q <= 1'b0;
                for (int i = 0; i < ENTRIES; i++) begin
                  if (IDX_W'(i) == hit_idx) begin
                    lru_age[i] <= '0;
                  end else if (lru_age[i] < lru_age[hit_idx]) begin
                    lru_age[i] <= lru_age[i] + IDX_W'(1);
                  end
                end
              end
            end else begin
              // Miss: launch Page Table Walk
              walk_vpn_q      <= req_vpn;
              walk_is_write_q <= is_write;
              miss_count      <= miss_count + 32'd1;
              just_refilled_q <= 1'b0;
              state_q         <= S_WALK;
            end
          end else begin
            just_refilled_q <= 1'b0;
          end
        end

        S_WALK: begin
          if (ptw_ready) begin
            if (pte_perm_ok) begin
              // Install PTE into victim slot and mark as MRU
              entry_valid[victim_idx] <= 1'b1;
              entry_r[victim_idx]     <= pte_r;
              entry_w[victim_idx]     <= pte_w;
              entry_vpn[victim_idx]   <= walk_vpn_q;
              entry_ppn[victim_idx]   <= pte_ppn;
              for (int i = 0; i < ENTRIES; i++) begin
                if (IDX_W'(i) == victim_idx) begin
                  lru_age[i] <= '0;
                end else if (lru_age[i] < lru_age[victim_idx]) begin
                  lru_age[i] <= lru_age[i] + IDX_W'(1);
                end
              end
              just_refilled_q <= 1'b1;
              state_q         <= S_IDLE;
            end else begin
              state_q <= S_FAULT;
            end
          end
        end

        S_FAULT: begin
          just_refilled_q <= 1'b0;
          state_q         <= S_IDLE;
        end

        default: begin
          state_q <= S_IDLE;
        end
      endcase
    end
  end

endmodule : tlb
