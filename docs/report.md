# RV32I Pipelined Processor — Final Project Report

---

## Cover Page

* **Course:** [EECG341] Advanced Processor Architecture (Cairo University — Faculty of Engineering - EECE Department)
* **Project:** 5-Stage Pipelined RV32I Processor 
* **Group Name:** Group 12
* **Demo Video Link:** `[Insert Google Drive / Unlisted YouTube Link — Ensure View Access Is Enabled]`

### Group Members & Contributions

| # | Full Name | Student ID | Primary Contribution(s) |
| :---: | :--- | :--- | :--- |
| 1 | Hazem Adel Kazem Ali              | 91240253 | Phase 0; Phase 1: pipeline hazards, forwarding and load-use stalling |
| 2 | Mohamed Ahmed Mohamed Ali         | 91240633 | Phase 2 — Exceptions & handler redirect (core_top.sv, id_stage.sv, ex_stage.sv, rv32i_pkg.sv); 5 directed exception test programs; Waveform analysis; Report Sections 2.1, 2.2, 2.3 |
| 3 | Mohamed Raafat Mohamed Elbasiouny | 91240657 | Phase 2: branches and pipeline flush; Phase 3: cache |
| 4 | Mohamed Diaa Eldin Fathy Elhosary | 91240665 | Phase 2: branch prediction (BHT + BTB) and CPI testing |
| 5 | Hesham Abdelrahman Mahmoud        | 91240841 | Phase 3: TLB and page table walk |
| 6 | Youssef Talaat Farouk Ahmed       | 91240881 | Phase 0 test program; directed Phase 1 hazard tests; bonus assertions and coverage; MRET support in asm.py and golden_model.py; final regression and packaging (with AI assistance) |

---

## 0. Phase 0: Baseline Hazard-Free Datapath Verification

### 0.1 Test Program Design (`tb/programs/phase0_basic.s`)
The program uses `addi`, `lui`, `add`, `sub`, `xor`, `sw`, `lw` and `ebreak`. Producers and consumers are separated by `nop`s, so no forwarding or load-use stall is needed. It has no branches and causes no exceptions.

### 0.2 Verification Results & Waveforms
`make test PROGRAM=tb/programs/phase0_basic.s` passed on both the unmodified starter RTL and the final RTL (8 retirements, matching `golden_model.py`, EBREAK after 26 cycles).

![Phase 0 pipeline](screenshots/ss_phase0.png)

*`addi x1, x0, 5` moving through IF, ID, EX, MEM and WB.*

### 0.3 Explicit AI Usage (Phase 0)
* **Tool(s) Used:** Claude
* **Prompts / Questions Asked:** How to finish the missing Phase 0 test and run it.
* **AI Output Summary:** Claude wrote the hazard-free test program.
* **Verification & Corrections:** Ran it in Verilator and compared the retirement trace with `golden_model.py` (PASS).

#### Additional use: Phase 0 and Phase 1 demo
* **Tool(s) Used:** Gemini
* **Prompts / Questions Asked:** Commands to test against the golden model, GTKWave signal selection, and screen recording setup.
* **AI Output Summary:** Verification guidance (e.g. `make test`, comparing `golden_log.txt` with `retire_log.txt`), organizing the pipeline signals, and demo preparation.
* **Verification & Corrections:** AI was used as a supporting guide only. No core RTL design or implementation logic was generated with AI for this part.

---

## 1. Phase 1: Pipeline Hazards, Forwarding & Load-Use Stalling

### 1.1 Design Summary
`rtl/hazard_unit.sv` selects each EX operand separately. EX/MEM forwarding (`01`) has priority over MEM/WB forwarding (`10`), otherwise the register value is used (`00`). A destination of `x0` is never forwarded. When the instruction in EX is a load whose `rd` matches a source of the instruction in ID, `stall_if`, `stall_id` and `bubble_ex` are asserted for one cycle.

### 1.2 Verification Testbenches & Test Cases
| Test File (`.s`) | Target Hazard / Scenario | Expected Result | Status |
| :--- | :--- | :--- | :---: |
| `tb/programs/sample_hazards.s` | Baseline RAW + load-use | Matches `golden_model.py` | PASS |
| `tb/programs/haz_exmem.s` | EX/MEM to EX forwarding | Matches `golden_model.py` | PASS |
| `tb/programs/haz_memwb.s` | MEM/WB to EX forwarding | Matches `golden_model.py` | PASS |
| `tb/programs/haz_priority.s` | EX/MEM has priority over MEM/WB | Matches `golden_model.py` | PASS |
| `tb/programs/haz_x0.s` | x0 is never forwarded | Matches `golden_model.py` | PASS |
| `tb/programs/haz_loaduse.s` | 1-cycle load-use stall | Matches `golden_model.py` | PASS |

![Load-use stall and forwarding](screenshots/ss_loaduse.png)

### 1.3 Explicit AI Usage (Phase 1)
#### RTL, verification and demo
* **Tool(s) Used:** Gemini
* **Prompts / Questions Asked:** Test commands, waveform signal selection and demo preparation.
* **AI Output Summary:** Supporting guidance only.
* **Verification & Corrections:** No core RTL design or implementation logic was generated with AI.

#### Additional directed tests
* **Tool(s) Used:** Claude
* **Prompts / Questions Asked:** Which Phase 1 tests are missing.
* **AI Output Summary:** Claude wrote the five `haz_*.s` tests.
* **Verification & Corrections:** All five passed against `golden_model.py`.

---

## 2. Phase 2: Exceptions & Branch Prediction

### 2.1 Design Summary
#### Exceptions

All RV32I synchronous exceptions are detected, prioritized, flushed, and redirected with precise pipeline semantics, so that the architectural state after a trap reflects exactly the instructions older than the faulting one.

##### Detection

Detection is stage-specific:

| Exception | `mcause` | Stage | Detection Logic |
| :--- | :---: | :---: | :--- |
| Illegal instruction | 2 | ID | `id_stage.sv` sets `ctrl.illegal=1` in the decode `default` branch and for invalid `funct3`/`funct7` combinations |
| Misaligned load | 4 | EX | `ex_stage.sv` computes `mem_misaligned` from `alu_result` (effective address); cause selected by `idex_ctrl_q.mem_write == 0` |
| Misaligned store | 6 | EX | Same as above; cause selected by `idex_ctrl_q.mem_write == 1` |
| ECALL (M-mode) | 11 | ID | `id_stage.sv` decodes `0x00000073` as `ctrl.is_ecall=1` |
| Load page fault | 13 | MEM | `mem_stage.page_fault` (Phase 3); cause selected by `exmem_ctrl_q.mem_write == 0` |
| Store page fault | 15 | MEM | `mem_stage.page_fault` (Phase 3); cause selected by `exmem_ctrl_q.mem_write == 1` |

The per-stage exception flags are derived in `core_top.sv`:

```systemverilog
exc_id  = ifid_valid_q && (id_ctrl.is_ecall || id_ctrl.illegal);
exc_ex  = idex_valid_q && ex_mem_misaligned;
exc_mem = mem_page_fault;
```

Alignment rules used for `mem_misaligned`: byte accesses are always aligned, halfword accesses require `addr[0]==0`, and word accesses require `addr[1:0]==00`.

##### Priority (oldest instruction wins)

When multiple sources fire in the same cycle, the priority is:

1. `exc_mem`: page fault in MEM
2. `exc_ex`: misaligned load/store in EX
3. `mispredict_ex`: mispredicted branch/jump in EX (suppresses a younger `exc_id`, so the branch redirect takes effect without CSR side effects)
4. `exc_id`: ECALL or illegal instruction in ID
5. `mret_valid`: MRET in ID, gated by `!exc_mem && !exc_ex && !mispredict_ex && !exc_id`

This is implemented as a priority-encoded `always_comb` block in `core_top.sv` that produces three signals consumed by the flush / redirect / CSR logic:

| Signal | Meaning |
| :--- | :--- |
| `exc_eff` | 1 if any exception wins |
| `exc_eff_pc` | PC of the faulting instruction: `exmem_pc4_q-4` (MEM), `idex_pc_q` (EX), `ifid_pc_q` (ID) |
| `exc_eff_cause` | The `mcause` value |

##### Flush Rules

`pc_redirect = exc_mem || exc_ex || mispredict_ex || exc_id || mret_valid`

| Pipeline Register | Flushed When | Reason |
| :--- | :--- | :--- |
| IF/ID, ID/EX | Every `pc_redirect` | Squashes all younger instructions: their `valid` bits drop to 0, so they cannot write the register file, memory, or CSRs |
| EX/MEM | `exc_ex \|\| exc_mem` only | The faulting instruction must not advance into MEM/WB. A taken branch does **not** flush EX/MEM because its own `PC+4` writeback into `rd` must still retire (see Section 2.3) |
| MEM/WB | Never flushed by redirect logic | The faulting MEM-stage instruction suppresses itself via `memwb_valid_q <= exmem_valid_q && !mem_page_fault`; older instructions in MEM/WB retire normally on the same edge |

As a result, the faulting instruction is the youngest one that does not commit, and everything older than it does.

##### CSR State

CSR state (`mtvec_q`, `mepc_q`, `mcause_q`) is kept inline in `core_top.sv` rather than in a separate module.

| Register | Reset Value | Update Rule |
| :--- | :---: | :--- |
| `mtvec_q` | `0x4` | Constant in Phase 2 |
| `mepc_q` | `0` | `mepc_q <= exc_eff_pc` when `!mem_stall && exc_eff` |
| `mcause_q` | `0` | `mcause_q <= exc_eff_cause` when `!mem_stall && exc_eff` |

* The `!mem_stall` gate defers the CSR update across cache/TLB stalls. If the pipeline is frozen mid-exception (a Phase 3 cache miss or TLB walk in MEM), `mepc_q` and `mcause_q` hold the correct faulting PC instead of being overwritten by a younger speculative instruction.
* `mtvec_q = 0x4` because every Phase 2 test program places `j main` at PC=0 and the exception handler at PC=0x4 (the second instruction word, immediately after the jump).

##### PC Redirect

The redirect target is selected by the same priority encoder:

```systemverilog
pc_redirect_target = exc_mem       ? mtvec_q
                   : exc_ex        ? mtvec_q
                   : mispredict_ex ? actual_next_pc_ex
                   : exc_id        ? mtvec_q
                   :                 mepc_q;   // MRET
```

On the cycle `pc_redirect` is asserted, `if_stage.pc_q` loads `pc_redirect_target`, overriding any `stall_if` or `mem_stall` per the priority in `if_stage.sv`. The next fetch is therefore the exception handler entry at `0x4`. `mepc_q` holds the faulting PC so that a future MRET would return to the exact instruction that trapped. MRET is exercised by `tb/programs/mret_test.s`.

##### Verification Summary

Five directed `.s` programs were written; all PASS against `sw/golden_model.py`, and all retire logs match `golden_log.txt` exactly. Detailed per-test results are in the table in Section 2.2, and the waveforms (`dump.vcd`, screenshots in `docs/screenshots/`) confirm the signal assertions.

#### Branches
`id_stage.sv` decodes opcode `1100011` (funct3 `010` and `011` are illegal). `ex_stage.sv` compares the forwarded operands for BEQ, BNE, BLT, BGE, BLTU and BGEU. A mispredicted branch flushes IF/ID and ID/EX and redirects the PC.

#### Branch Predictor

`rtl/branch_predictor.sv` provides 2-bit saturating-counter prediction with a BTB (64 entries by default, `BP_ENTRIES`). The fetch PC is looked up in IF. EX updates the predictor, and on a wrong direction or target it flushes IF/ID and ID/EX and redirects to the correct next PC.

The BHT and BTB are indexed by `PC[7:2]`. Each BTB entry holds a valid bit, a 24-bit tag and a 32-bit target, so different PCs cannot alias to the same target. Counters reset to weakly not-taken (`01`). A branch is predicted taken only on a BTB tag hit with the counter MSB set. The BTB is written only for taken branches and jumps. `BP_EN=0` gives the static not-taken baseline.

---

### 2.2 Verification Testbenches, Test Cases & CPI Comparison

| Test File (`.s`) | Target Scenario (Branch / Exception / Shadow) | Expected Behavior | Status (PASS/FAIL) |
| :--- | :--- | :--- | :---: |
| `tb/programs/ecall_test.s` | ECALL → mtvec=0x4 redirect (mcause=11) | 3 retirements (x1=5, x2=7, x3=12); trap; handler halts | PASS |
| `tb/programs/illegal_test.s` | Illegal instruction `0xFFFFFFFF` (mcause=2) | 1 retirement (x1=3); trap; handler halts | PASS |
| `tb/programs/misaligned_load_test.s` | `lw` at 0x1001 — word misalign in EX (mcause=4) | 2 retirements (x1=0x1000, x1=0x1001); trap; handler halts | PASS |
| `tb/programs/misaligned_store_test.s` | `sw` at 0x1002 — word misalign in EX (mcause=6) | 3 retirements (x1=0x1000, x1=0x1002, x2=0x2a); trap; handler halts | PASS |
| `tb/programs/exception_in_shadow_test.s` | ECALL in the shadow of a taken BEQ | 2 retirements (x1=5, x2=9); ECALL flushed, NO wrong-path retirement, NO trap | PASS |
| `tb/programs/sample_branch.s` | Loop branch (`BNE`) | `mem[4] == 15` | PASS |
| `tb/programs/branch_basic.s` | All six branch types and flush | Matches `golden_model.py` | PASS |
| `tb/programs/mret_test.s` | ECALL, handler, MRET return | Matches `golden_model.py` | PASS |

**Waveform verification (screenshots in `docs/screenshots/`):**

![ECALL trap](screenshots/ss_ecall.png)

*Figure 2.1: ECALL trap cycle — `exc_id=1`, `exc_eff=1`, `pc_redirect=1`, `if_pc←0x4`, `mepc_q←0x14`, `mcause_q←11`. IF/ID and ID/EX valid bits drop to 0 one cycle later.*

![Misaligned store trap](screenshots/ss_misaligned_store.png)

*Figure 2.2: Misaligned store trap cycle — `exc_ex=1`, `exc_eff=1`, `mepc_q←0x14`, `mcause_q←6`. EX/MEM flushed so the faulting `sw` does not advance to MEM/WB.*

![Shadow ECALL suppressed](screenshots/ss_shadow.png)

*Figure 2.3: Exception-in-branch-shadow — `jump_taken_ex=1` and `exc_id=1` fire in the same cycle; `exc_eff=0` (branch wins); `mepc_q`/`mcause_q` stay at 0 (no CSR pollution).*

![Illegal instruction trap](screenshots/ss_illegal.png)

*Figure 2.4: Illegal instruction trap cycle — `exc_id=1` (`.word 0xFFFFFFFF` decoded in ID), `exc_eff=1`, `pc_redirect=1`, `mepc_q←0x0C`, `mcause_q←2`. IF/ID and ID/EX are flushed; PC redirects to `mtvec=0x4`.*

![Misaligned load trap](screenshots/ss_misaligned_load.png)

*Figure 2.5: Misaligned load trap cycle — `exc_ex=1` (`lw` at 0x1001 computed in EX), `exc_eff=1`, `pc_redirect=1`, `mepc_q←0x10`, `mcause_q←4`. EX/MEM is flushed so the faulting `lw` does not advance to MEM/WB; PC redirects to `mtvec=0x4`.*

**Static (Always Not-Taken) vs. Dynamic (2-Bit Predictor) Comparison** (`tb/tb_bp_bench.sv`):

| Workload | Predictor | Cycles | Retired | CPI | Misprediction (branches + jumps) |
| :--- | :--- | :---: | :---: | :---: | :---: |
| WKLD 0 | Static | 106 | 65 | 1.631 | 95.0% |
| WKLD 0 | Dynamic | 72 | 65 | 1.108 | 10.0% |
| WKLD 1 | Static | 638 | 381 | 1.675 | 75.6% |
| WKLD 1 | Dynamic | 536 | 381 | 1.407 | 45.2% |
| WKLD 2 | Static | 181 | 84 | 2.155 | 97.9% |
| WKLD 2 | Dynamic | 95 | 84 | 1.131 | 8.3% |

Dynamic prediction reduced CPI by 32.1% (WKLD 0), 16.0% (WKLD 1) and 47.5% (WKLD 2). WKLD 1 benefits least because its conditional-branch misprediction rate stays at 55.1%.

---

### 2.3 Explicit AI Usage (Phase 2)

#### Tool(s) Used

DeepSeek — conversational sessions for Phase 2 exception design, RTL generation, test-program design, and waveform-level debugging.

#### Prompts / Questions Asked

1. Explain the RV32I Phase 2 exception requirements (ECALL, illegal instruction, misaligned load/store) and identify which files in this codebase need changes: `core_top.sv`, `id_stage.sv`, `ex_stage.sv`, `rv32i_pkg.sv`.
2. What is the minimum pipeline flush needed to preserve precise exception semantics when the exception is detected in ID vs. EX vs. MEM? Which pipeline registers must be cleared, and which must be preserved?
3. How should exception priority be ordered when multiple sources fire in the same cycle (ECALL in ID, misaligned load in EX, taken branch in EX, page fault in MEM)? Give the exact `always_comb` structure for `exc_eff` and `pc_redirect_target`.
4. Corner case: an ECALL in ID while a taken branch is in EX — which wins, and how do I verify in simulation that the ECALL is flushed without writing `mcause`/`mepc`? (exception-in-branch-shadow scenario)
5. Implement CSR storage (`mtvec`, `mepc`, `mcause`) inline inside `core_top.sv` — do not create a separate module — and gate updates during memory stalls. Show how MRET (`0x30200073`) should redirect without overriding older events.
6. Since `golden_model.py` does not implement MRET or CSR read instructions, what exception test programs will pass the golden-trace diff and still verify precise exceptions?

#### AI Output Summary

* **Priority ordering:** `exc_mem > exc_ex > jump_taken_ex > exc_id`, with `mret_valid` gated by `!exc_mem && !exc_ex && !jump_taken_ex && !exc_id`.
* **Flush strategy:** `pc_redirect` flushes IF/ID and ID/EX; `exc_ex || exc_mem` additionally flush EX/MEM; MEM/WB suppresses only the faulting instruction via `!mem_page_fault`; older instructions retire normally.
* **CSR registers:** inline `mtvec_q`, `mepc_q`, `mcause_q` inside `core_top.sv`, updated on `!mem_stall && exc_eff`. `mtvec_q` initialised to `0x4` so the handler sits immediately after the mandatory `j main` at PC=0.
* **Cause codes:** illegal=2, misaligned load=4, misaligned store=6, ECALL from M-mode=11, load page fault=13, store page fault=15.
* **MRET:** added `is_mret` to `ctrl_t`, decoded `0x30200073` in `id_stage.sv`, and gated `mret_valid` so older exceptions/branches win.
* **Test strategy:** terminate the exception handler with `ebreak` (clean halt in `golden_model.py`) because `golden_model.py` does not implement MRET.
* **Test programs produced:** `ecall_test.s`, `illegal_test.s`, `misaligned_load_test.s`, `misaligned_store_test.s`, `exception_in_shadow_test.s`.

#### Verification & Corrections

##### Corrections to AI proposals

| AI Proposal | Problem | Final Decision |
| :--- | :--- | :--- |
| Flush EX/MEM on every `pc_redirect`, including `jump_taken_ex` | A taken JAL/JALR must complete its own `PC+4` writeback into `rd` | Flush EX/MEM only on `exc_ex \|\| exc_mem` |
| `mtvec = 0x100` | The exception handler must fit immediately after `j main` at PC=0 | `mtvec = 0x4` |
| Separate `rtl/csr.sv` module | Violates the Phase 2 file-scope restriction (`id_stage.sv`, `ex_stage.sv`, `core_top.sv`, `branch_predictor.sv`, `rv32i_pkg.sv`) | CSRs kept inline in `core_top.sv` |
| Suppress MEM/WB on any `mem_page_fault` | Would suppress older valid instructions as well | `memwb_valid_q <= exmem_valid_q && !mem_page_fault` so only the faulting instruction is suppressed |
| `mepc = pc+4` | MRET would skip the faulting instruction, breaking precise semantics | `mepc` = faulting PC (`exmem_pc4_q-4` for MEM, `idex_pc_q` for EX, `ifid_pc_q` for ID) |

##### AI-proposed scenarios that were reachable

| Scenario | How Verified |
| :--- | :--- |
| **Exception in branch shadow** (ECALL in ID + taken BEQ in EX) | `exception_in_shadow_test.s`. Waveform shows `jump_taken_ex=1`, `exc_id=1`, `exc_eff=0`, and `mepc_q`/`mcause_q` stay at 0. Retire log matches `golden_log.txt` exactly (2 retirements: x1=5, x2=9; no trap) |
| **ECALL / illegal in ID** | `ecall_test.s` (`mepc_q=0x14`, `mcause_q=11`) and `illegal_test.s` (`mepc_q=0xc`, `mcause_q=2`); golden diff exact for both |
| **Misaligned load/store in EX** | `misaligned_load_test.s` (`mcause_q=4`) and `misaligned_store_test.s` (`mcause_q=6`); golden diff exact |
| **Exception deferred by `mem_stall`** | Reachable structurally: the CSR update is gated by `!mem_stall`. Verified by inspecting the `core_top.sv` `always_ff` block and confirming `mepc_q`/`mcause_q` hold their values during cache-miss stall cycles in the default Phase 3 run. Not exercised by a directed Phase 2 test because `VM_EN=0` in the default testbench |
| **Older exception in MEM suppressing a younger `exc_id` in ID** | Reachable in principle (requires `VM_EN=1`). The priority logic (`exc_mem > exc_id`) was verified structurally; not directed-tested in Phase 2 because it needs a page-fault test with VM enabled |

##### AI-proposed scenarios that were rejected or not reachable

| Scenario | Reason |
| :--- | :--- |
| Flushing EX/MEM on `jump_taken_ex` | Rejected: discards the branch's own writeback (JAL/JALR) |
| `mepc = pc+4` | Rejected: violates precise exception semantics |
| Separate `rtl/csr.sv` module | Rejected: violates the Phase 2 file-scope restriction |

##### Later updates (final integration)

* MRET support was added to `sw/asm.py` and `sw/golden_model.py` with Claude's help; `mret_test.s` passes (5 retirements).
* The branch predictor and `phase0_basic.s` are now complete. The earlier notes that MRET could not be tested no longer apply.

#### Phase 2: Branches and Flush (AI use)
* **Tool(s) Used:** Gemini
* **Prompts / Questions Asked:** How to reuse the jump flush path for B-type branches; drafting a directed branch/flush test; reading `dump.vcd` signals in GTKWave.
* **AI Output Summary:** Starter snippets for the `7'b1100011` decode case in `rtl/id_stage.sv`, the branch comparator in `rtl/ex_stage.sv`, and `tb/programs/branch_basic.s`.
* **Verification & Corrections:** Reviewed `git diff` manually, fixed paste/formatting issues at the end of `branch_basic.s`, confirmed tests pass against `golden_model.py`, and inspected the 2-cycle flush (`ifid_valid_q` / `idex_valid_q`) in GTKWave before merging PR #2.

---

## 3. Phase 3: Memory Hierarchy (Caches & TLB)

### 3.1 Design Summary
* **Cache (`rtl/cache.sv`):** 16 sets, 16-byte blocks (256 bytes), direct-mapped by default, with an optional 2-way mode using 1-bit LRU. Write-through, no-write-allocate. A read miss goes through IDLE, FILL (4 words) and DONE states; `tb_cache` measured 5 stall cycles per read miss.
* **TLB (`rtl/tlb.sv`):** 8 entries, fully associative, 4 KB pages, true-LRU replacement. A hardware single-level page table walker reads the PTE at `pt_base + (VPN << 2)`; the PTE holds PPN[31:12], W, R and V. An invalid entry or missing permission raises a page fault. `vm_en=0` passes addresses through unchanged.
* **Scope:** the cache and TLB are on the data path only; instruction fetch reads `imem` directly.

### 3.2 Verification Testbenches, Test Cases & Hit-Rate Measurements
| Testbench | Access Pattern | Cache Hit Rate | TLB Hit Rate | CPI |
| :--- | :--- | :---: | :---: | :---: |
| `tb_cache.sv`, direct-mapped | Directed + 500 random accesses | 20.9% (108/517) | - | - |
| `tb_cache.sv`, 2-way | Directed + 500 random accesses | 46.6% (241/517) | - | - |
| `tb_tlb.sv` | Directed hit, miss, fault, LRU | - | 23.5% (4/17) | - |
| `tb_vm.sv` | End-to-end with VM enabled | - | 83.33% (15/18) | 2.447 |

**Direct-mapped (16 sets) vs. 2-way (8 sets), same 256-byte capacity** (`tb_phase3_bench.sv`):

| Workload | Cache | Cycles | CPI | Cache Hit Rate | Cache Stalls | TLB Hit Rate |
| :--- | :--- | :---: | :---: | :---: | :---: | :---: |
| 0: high locality | DM | 337 | 1.567 | 96.9% | 15 | 97.9% |
| 0: high locality | 2-way | 337 | 1.567 | 96.9% | 15 | 97.9% |
| 1: conflict | DM | 303 | 2.971 | 0.0% | 160 | 96.9% |
| 1: conflict | 2-way | 153 | 1.500 | 93.8% | 10 | 96.9% |
| 2: TLB thrash | DM | 186 | 2.696 | 50.0% | 50 | 0.0% |
| 2: TLB thrash | 2-way | 186 | 2.696 | 50.0% | 50 | 0.0% |

In workload 1, two addresses map to the same direct-mapped set and keep evicting each other. Two ways hold both, cutting CPI by 49.5%. Workload 2 cycles through 10 pages with an 8-entry LRU TLB, so every lookup misses; cache associativity does not change this.

**Page-fault cases** (`tb_phase3_vm_fault.sv`), all PASS:

| Case | Scenario | mcause |
| :---: | :--- | :---: |
| 0 | Load from an invalid page | 13 |
| 1 | Store to a read-only page (TLB miss) | 15 |
| 2 | Store to an invalid page | 15 |
| 3 | Store to a read-only page (TLB hit) | 15 |

![Cache miss, refill and hit](screenshots/ss_cache.png)

![TLB miss and hit](screenshots/ss_tlb.png)

### 3.3 Explicit AI Usage (Phase 3)
#### Data cache
* **Tool(s) Used:** Gemini
* **Prompts / Questions Asked:** Reviewing cache logic and tests; fixing subword loads.
* **AI Output Summary:** Helped review the cache module and testbench and fix subword load handling in `mem_stage.sv`.
* **Verification & Corrections:** Tested in Verilator: `tb_cache` and `tb_vm` passed, and `tb_core` passed 8 of 9 at that stage. All tests pass in the final regression.

#### Concepts, simulation and results (Phases 2 and 3)
* **Tool(s) Used:** Gemini
* **Prompts / Questions Asked:** Explaining JAL/JALR, BHT/BTB, PIPT, PTW/PTE, `mcause`/`mepc` and deadlock-free page-fault handling; Verilator commands for WSL; meaning of testbench cases, workloads and metrics.
* **AI Output Summary:** Simplified explanations, commands to compile and run the testbenches, and interpretation of CPI, stalls, hit/miss rates and speedup.

---

## 4. Bonus: Assertions & Functional Coverage

### 4.1 Pipeline Invariants & Assertions
| Assertion | Invariant |
| :--- | :--- |
| `a_no_double_retire` | No retirement in the cycle after a memory stall |
| `a_fwd_valid` | No forwarding from invalid or squashed slots |
| `a_no_x0_fwd` | `x0` is never forwarded |
| `a_one_bubble` | A load-use bubble lasts one cycle |
| `a_trap_redirect` | A trap reaches the handler by the next cycle |

No assertion failed in the simulations that include `core_top`.

### 4.2 Functional Coverage Results
17/17 cover points hit (`bash scripts/run_coverage.sh`; counts in `coverage_summary.txt`). They cover forwarding paths, load-use stall, branch outcomes and prediction, exception causes, MRET, memory stalls and TLB hits and misses.

### 4.3 Explicit AI Usage (Bonus)
* **Tool(s) Used:** Claude
* **Prompts / Questions Asked:** How to do the bonus; how to support `mret`.
* **AI Output Summary:** Claude wrote the assertions, cover points, coverage scripts and MRET support.
* **Verification & Corrections:** All tests were re-run in Verilator. The first run saved no coverage file, so a `final` block was added. The merged annotate report showed false zeros, so counts are summed by `scripts/sum_coverage.py`.

#### Report preparation
Claude helped run the final regression and benchmarks and drafted parts of this report from the source code and simulation results.
