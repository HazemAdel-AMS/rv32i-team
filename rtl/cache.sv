// ============================================================
// cache.sv — Phase 3 Configurable Cache (DM / 2-Way Set-Assoc)
// ------------------------------------------------------------
// - Write policy: write-through, no-write-allocate
// - Replacement:  1-bit LRU per set when ASSOC == 2
// - Supported:    ASSOC = 1 or 2; power-of-2 NUM_SETS and
//                 BLOCK_SIZE (BLOCK_SIZE >= 4)
// - Read output:  full 32-bit aligned word (subword load
//                 extract/extend belongs in mem_stage.sv since
//                 there is no req_unsigned port)
// - Counters:     hit_count_q, miss_count_q, stall_cycle_count_q
// ============================================================
module cache #(
    parameter int NUM_SETS   = 16,
    parameter int BLOCK_SIZE = 16, // bytes per cache line
    parameter int ASSOC      = 1   // 1 = direct-mapped, 2 = 2-way
) (
    input  logic        clk,
    input  logic        rst_n,

    // CPU-side request interface
    input  logic        req_valid,
    input  logic        req_we,
    input  logic [31:0] req_addr,
    input  logic [31:0] req_wdata,
    input  logic [1:0]  req_size,
    output logic [31:0] resp_rdata,
    output logic        resp_ready,

    // Backing-memory interface
    output logic        mem_req_valid,
    output logic        mem_req_we,
    output logic [31:0] mem_req_addr,
    output logic [31:0] mem_req_wdata,
    input  logic [31:0] mem_resp_rdata,
    input  logic        mem_resp_ready
);

  localparam int WORDS_PER_BLOCK = BLOCK_SIZE / 4;
  localparam int BYTE_OFF_W      = 2;
  localparam int OFFSET_W        = $clog2(BLOCK_SIZE);
  localparam int WORD_OFF_W      = (WORDS_PER_BLOCK > 1) ? $clog2(WORDS_PER_BLOCK) : 1;
  localparam int REAL_INDEX_W    = (NUM_SETS > 1) ? $clog2(NUM_SETS) : 0;
  localparam int INDEX_W         = (NUM_SETS > 1) ? $clog2(NUM_SETS) : 1;
  localparam int TAG_W           = 32 - REAL_INDEX_W - OFFSET_W;
  localparam int WAY_W           = (ASSOC > 1) ? $clog2(ASSOC) : 1;
  localparam logic [WORD_OFF_W-1:0] LAST_WORD = WORD_OFF_W'(WORDS_PER_BLOCK - 1);

  typedef enum logic [1:0] {
    S_IDLE = 2'd0,
    S_FILL = 2'd1,
    S_DONE = 2'd2
  } state_t;

  state_t state_q, state_d;

  // Storage arrays
  logic             valid_q [NUM_SETS][ASSOC];
  logic [TAG_W-1:0] tag_q   [NUM_SETS][ASSOC];
  logic [31:0]      data_q  [NUM_SETS][ASSOC][WORDS_PER_BLOCK];
  /* verilator lint_off UNUSEDSIGNAL */
  logic             lru_q   [NUM_SETS]; // way to evict next (when ASSOC == 2)
  /* verilator lint_on UNUSEDSIGNAL */

  // Latched miss metadata
  logic [TAG_W-1:0]      miss_tag_q;
  logic [INDEX_W-1:0]    miss_index_q;
  logic [WORD_OFF_W-1:0] miss_word_q;
  logic [WAY_W-1:0]      victim_way_q;
  logic [WORD_OFF_W-1:0] fill_word_q;

  // Performance counters (inspectable in waveforms / testbench)
  /* verilator lint_off UNUSEDSIGNAL */
  logic [31:0] hit_count_q;
  logic [31:0] miss_count_q;
  logic [31:0] stall_cycle_count_q;
  /* verilator lint_on UNUSEDSIGNAL */

  // Address decomposition
  logic [TAG_W-1:0]      req_tag;
  logic [INDEX_W-1:0]    req_index;
  logic [WORD_OFF_W-1:0] req_word;
  logic [31:0]           fill_addr;

  assign req_tag = req_addr[31 : OFFSET_W + REAL_INDEX_W];

  generate
    if (NUM_SETS > 1) begin : gen_idx_multi
      assign req_index = req_addr[OFFSET_W + REAL_INDEX_W - 1 : OFFSET_W];
    end else begin : gen_idx_single
      assign req_index = '0;
    end

    if (WORDS_PER_BLOCK > 1) begin : gen_word_multi
      assign req_word = req_addr[OFFSET_W - 1 : BYTE_OFF_W];
    end else begin : gen_word_single
      assign req_word = '0;
    end

    if (NUM_SETS > 1 && WORDS_PER_BLOCK > 1) begin : gen_fill_both
      assign fill_addr = {miss_tag_q, miss_index_q, fill_word_q, 2'b00};
    end else if (NUM_SETS > 1) begin : gen_fill_idx_only
      assign fill_addr = {miss_tag_q, miss_index_q, 2'b00};
    end else if (WORDS_PER_BLOCK > 1) begin : gen_fill_word_only
      assign fill_addr = {miss_tag_q, fill_word_q, 2'b00};
    end else begin : gen_fill_tag_only
      assign fill_addr = {miss_tag_q, 2'b00};
    end
  endgenerate

  // Hit detection
  logic             hit;
  logic [WAY_W-1:0] hit_way;
  logic [WAY_W-1:0] victim_way;

  always_comb begin
    hit     = 1'b0;
    hit_way = '0;
    for (int w = 0; w < ASSOC; w++) begin
      if (valid_q[req_index][w] && (tag_q[req_index][w] == req_tag)) begin
        hit     = 1'b1;
        hit_way = WAY_W'(w);
      end
    end
  end

  // Victim selection (prefer invalid way, else LRU)
  generate
    if (ASSOC == 2) begin : gen_victim_2way
      always_comb begin
        if (!valid_q[req_index][0]) begin
          victim_way = WAY_W'(0);
        end else if (!valid_q[req_index][1]) begin
          victim_way = WAY_W'(1);
        end else begin
          victim_way = WAY_W'(lru_q[req_index]);
        end
      end
    end else begin : gen_victim_dm
      assign victim_way = '0;
    end
  endgenerate

  // Next-state and output logic
  always_comb begin
    state_d       = state_q;
    resp_rdata    = 32'd0;
    resp_ready    = 1'b0;
    mem_req_valid = 1'b0;
    mem_req_we    = 1'b0;
    mem_req_addr  = 32'd0;
    mem_req_wdata = 32'd0;

    unique case (state_q)
      S_IDLE: begin
        if (req_valid) begin
          if (req_we) begin
            // Write-through, no-write-allocate
            mem_req_valid = 1'b1;
            mem_req_we    = 1'b1;
            mem_req_addr  = req_addr;
            mem_req_wdata = req_wdata;
            resp_ready    = mem_resp_ready;
          end else if (hit) begin
            resp_rdata = data_q[req_index][hit_way][req_word];
            resp_ready = 1'b1;
          end else begin
            resp_ready = 1'b0;
            state_d    = S_FILL;
          end
        end
      end

      S_FILL: begin
        mem_req_valid = 1'b1;
        mem_req_we    = 1'b0;
        mem_req_addr  = fill_addr;
        resp_ready    = 1'b0;
        if (mem_resp_ready && (fill_word_q == LAST_WORD)) begin
          state_d = S_DONE;
        end
      end

      S_DONE: begin
        resp_rdata = data_q[miss_index_q][victim_way_q][miss_word_q];
        resp_ready = 1'b1;
        state_d    = S_IDLE;
      end

      default: begin
        state_d = S_IDLE;
      end
    endcase
  end

  // Sequential state, cache updates, and counters
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state_q             <= S_IDLE;
      miss_tag_q          <= '0;
      miss_index_q        <= '0;
      miss_word_q         <= '0;
      victim_way_q        <= '0;
      fill_word_q         <= '0;
      hit_count_q         <= 32'd0;
      miss_count_q        <= 32'd0;
      stall_cycle_count_q <= 32'd0;
      for (int s = 0; s < NUM_SETS; s++) begin
        lru_q[s] <= 1'b0;
        for (int w = 0; w < ASSOC; w++) begin
          valid_q[s][w] <= 1'b0;
          tag_q[s][w]   <= '0;
        end
      end
    end else begin
      state_q <= state_d;

      if (req_valid && !resp_ready) begin
        stall_cycle_count_q <= stall_cycle_count_q + 32'd1;
      end

      unique case (state_q)
        S_IDLE: begin
          if (req_valid) begin
            if (req_we) begin
              if (mem_resp_ready) begin
                if (hit) begin
                  hit_count_q <= hit_count_q + 32'd1;
                  if (ASSOC == 2) begin
                    lru_q[req_index] <= ~hit_way[0];
                  end
                  // Update matching byte/halfword/word lane (little-endian)
                  unique case (req_size)
                    2'b00: begin // SB
                      unique case (req_addr[1:0])
                        2'b00:   data_q[req_index][hit_way][req_word][7:0]   <= req_wdata[7:0];
                        2'b01:   data_q[req_index][hit_way][req_word][15:8]  <= req_wdata[7:0];
                        2'b10:   data_q[req_index][hit_way][req_word][23:16] <= req_wdata[7:0];
                        default: data_q[req_index][hit_way][req_word][31:24] <= req_wdata[7:0];
                      endcase
                    end
                    2'b01: begin // SH
                      if (req_addr[1])
                        data_q[req_index][hit_way][req_word][31:16] <= req_wdata[15:0];
                      else
                        data_q[req_index][hit_way][req_word][15:0]  <= req_wdata[15:0];
                    end
                    default: begin // SW
                      data_q[req_index][hit_way][req_word] <= req_wdata;
                    end
                  endcase
                end else begin
                  miss_count_q <= miss_count_q + 32'd1;
                end
              end
            end else if (hit) begin
              hit_count_q <= hit_count_q + 32'd1;
              if (ASSOC == 2) begin
                lru_q[req_index] <= ~hit_way[0];
              end
            end else begin
              miss_count_q <= miss_count_q + 32'd1;
              miss_tag_q   <= req_tag;
              miss_index_q <= req_index;
              miss_word_q  <= req_word;
              victim_way_q <= victim_way;
              fill_word_q  <= '0;
            end
          end
        end

        S_FILL: begin
          if (mem_resp_ready) begin
            data_q[miss_index_q][victim_way_q][fill_word_q] <= mem_resp_rdata;
            if (fill_word_q == LAST_WORD) begin
              valid_q[miss_index_q][victim_way_q] <= 1'b1;
              tag_q[miss_index_q][victim_way_q]   <= miss_tag_q;
              fill_word_q                         <= '0;
              if (ASSOC == 2) begin
                lru_q[miss_index_q] <= ~victim_way_q[0];
              end
            end else begin
              fill_word_q <= fill_word_q + WORD_OFF_W'(1);
            end
          end
        end

        S_DONE: begin
          // Data returned combinationally; counters already updated.
        end

        default: ;
      endcase
    end
  end

endmodule : cache
