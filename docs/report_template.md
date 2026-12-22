# RV32I Pipelined Processor — Final Project Report

---

## Cover Page

* **Course:** [EECG341] Advanced Processor Architecture (Cairo University — Faculty of Engineering - EECE Department)
* **Project:** 5-Stage Pipelined RV32I Processor 
* **Group Name:** `[Insert Group Name]`
* **Demo Video Link:** `[Insert Google Drive / Unlisted YouTube Link — Ensure View Access Is Enabled]`

### Group Members & Contributions

| # | Full Name | Student ID | Primary Contribution(s) |
| :---: | :--- | :--- | :--- |
| 1 | Hazem Adel Kazem Ali              | 91240253 | |
| 2 | Mohamed Ahmed Mohamed Ali         | 91240633 | Phase 2 — Exceptions & handler redirect (core_top.sv, id_stage.sv, ex_stage.sv, rv32i_pkg.sv); 5 directed exception test programs; Waveform analysis; Report Sections 2.1, 2.2, 2.3 |
| 3 | Mohamed Raafat Mohamed Elbasiouny | 91240657 | |
| 4 | Mohamed Diaa Eldin Fathy Elhosary | 91240665 | |
| 5 | Hesham Abdelrahman Mahmoud        | 91240841 | |
| 6 | Youssef Talaat Farouk Ahmed       | 91240881 | |

---

## 0. Phase 0: Baseline Hazard-Free Datapath Verification

### 0.1 Test Program Design (`tb/programs/phase0_basic.s`)
* Explain the instructions included in your Phase 0 program (ALU ops, `lui`, `sw`, `lw`, `ebreak`) and how you ensured there were no data hazards, control hazards, or exceptions.

### 0.2 Verification Results & Waveforms
* Confirm that `make test PROGRAM=tb/programs/phase0_basic.s` passed on the unmodified starter RTL, and include a waveform screenshot (`dump.vcd`) tracing one instruction moving cleanly through `IF → ID → EX → MEM → WB`.

### 0.3 Explicit AI Usage (Phase 0)
* **Tool(s) Used:** (e.g., Claude, Gemini, ChatGPT)
* **Prompts / Questions Asked:**
* **AI Output Summary:**
* **Verification & Corrections:** Explain what you checked against Verilator waveforms or `sw/golden_model.py`, and anything you adjusted or corrected.

---

## 1. Phase 1: Pipeline Hazards, Forwarding & Load-Use Stalling

### 1.1 Design Summary
* Briefly describe your `rtl/hazard_unit.sv` forwarding priority (`EX/MEM` vs. `MEM/WB`), `x0` handling, and load-use stall/bubble insertion.

### 1.2 Verification Testbenches & Test Cases
| Test File (`.s`) | Target Hazard / Scenario | Expected Result | Status (PASS/FAIL) |
| :--- | :--- | :--- | :---: |
| `tb/programs/sample_hazards.s` | Baseline RAW + load-use | Matches `golden_model.py` | |
| `tb/programs/...` | | | |

* Include key waveform screenshots (`dump.vcd`) demonstrating forwarding muxes (`fwd_a_sel`, `fwd_b_sel`) and load-use stalling (`stall_if`, `stall_id`, `bubble_ex`).

### 1.3 Explicit AI Usage (Phase 1)
* **Tool(s) Used:**
* **Prompts / Questions Asked:**
* **AI Output Summary:**
* **Verification & Corrections:** Explain what you checked against Verilator waveforms or the RV32I spec, and any bugs/inaccuracies you corrected or rejected.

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
3. `jump_taken_ex`: taken branch in EX (suppresses a younger `exc_id`, so the branch redirect takes effect without CSR side effects)
4. `exc_id`: ECALL or illegal instruction in ID
5. `mret_valid`: MRET in ID, gated by `!exc_mem && !exc_ex && !jump_taken_ex && !exc_id`

This is implemented as a priority-encoded `always_comb` block in `core_top.sv` that produces three signals consumed by the flush / redirect / CSR logic:

| Signal | Meaning |
| :--- | :--- |
| `exc_eff` | 1 if any exception wins |
| `exc_eff_pc` | PC of the faulting instruction: `exmem_pc4_q-4` (MEM), `idex_pc_q` (EX), `ifid_pc_q` (ID) |
| `exc_eff_cause` | The `mcause` value |

##### Flush Rules

`pc_redirect = exc_mem || exc_ex || jump_taken_ex || exc_id || mret_valid`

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
                   : jump_taken_ex ? jump_target_ex
                   : exc_id        ? mtvec_q
                   :                 mepc_q;   // MRET
```

On the cycle `pc_redirect` is asserted, `if_stage.pc_q` loads `pc_redirect_target`, overriding any `stall_if` or `mem_stall` per the priority in `if_stage.sv`. The next fetch is therefore the exception handler entry at `0x4`. `mepc_q` holds the faulting PC so that a future MRET would return to the exact instruction that trapped. MRET is not exercised end-to-end because `golden_model.py` does not implement it (see Section 2.3).

##### Verification Summary

Five directed `.s` programs were written; all PASS against `sw/golden_model.py`, and all retire logs match `golden_log.txt` exactly. Detailed per-test results are in the table in Section 2.2, and the waveforms (`dump.vcd`, screenshots in `docs/screenshots/`) confirm the signal assertions.

#### Branch Predictor

* Describe your `rtl/branch_predictor.sv` architecture (BHT size, 2-bit saturating counter FSM, BTB structure, and misprediction recovery).

---

### 2.2 Verification Testbenches, Test Cases & CPI Comparison

| Test File (`.s`) | Target Scenario (Branch / Exception / Shadow) | Expected Behavior | Status (PASS/FAIL) |
| :--- | :--- | :--- | :---: |
| `tb/programs/ecall_test.s` | ECALL → mtvec=0x4 redirect (mcause=11) | 3 retirements (x1=5, x2=7, x3=12); trap; handler halts | PASS |
| `tb/programs/illegal_test.s` | Illegal instruction `0xFFFFFFFF` (mcause=2) | 1 retirement (x1=3); trap; handler halts | PASS |
| `tb/programs/misaligned_load_test.s` | `lw` at 0x1001 — word misalign in EX (mcause=4) | 2 retirements (x1=0x1000, x1=0x1001); trap; handler halts | PASS |
| `tb/programs/misaligned_store_test.s` | `sw` at 0x1002 — word misalign in EX (mcause=6) | 3 retirements (x1=0x1000, x1=0x1002, x2=0x2a); trap; handler halts | PASS |
| `tb/programs/exception_in_shadow_test.s` | ECALL in the shadow of a taken BEQ | 2 retirements (x1=5, x2=9); ECALL flushed, NO wrong-path retirement, NO trap | PASS |
| `tb/programs/sample_branch.s` | Loop branch (`BNE`) | `mem[4] == 15` | *(teammate — branch predictor)* |

**Waveform verification (screenshots in `docs/screenshots/`):**

![ECALL trap](screenshots/ss_ecall.png)

*Figure 2.1: ECALL trap cycle — `exc_id=1`, `exc_eff=1`, `pc_redirect=1`, `if_pc←0x4`, `mepc_q←0x14`, `mcause_q←11`. IF/ID and ID/EX valid bits drop to 0 one cycle later.*

![Illegal instruction trap](screenshots/ss_illegal.png)

*Figure 2.4: Illegal instruction trap cycle — `exc_id=1` (`.word 0xFFFFFFFF` decoded in ID), `exc_eff=1`, `pc_redirect=1`, `mepc_q←0x0C`, `mcause_q←2`. IF/ID and ID/EX are flushed; PC redirects to `mtvec=0x4`.*

![Misaligned load trap](screenshots/ss_misaligned_load.png)

*Figure 2.5: Misaligned load trap cycle — `exc_ex=1` (`lw` at 0x1001 computed in EX), `exc_eff=1`, `pc_redirect=1`, `mepc_q←0x10`, `mcause_q←4`. EX/MEM is flushed so the faulting `lw` does not advance to MEM/WB; PC redirects to `mtvec=0x4`.*

![Misaligned store trap](screenshots/ss_misaligned_store.png)

*Figure 2.2: Misaligned store trap cycle — `exc_ex=1`, `exc_eff=1`, `mepc_q←0x14`, `mcause_q←6`. EX/MEM flushed so the faulting `sw` does not advance to MEM/WB.*

![Shadow ECALL suppressed](screenshots/ss_shadow.png)

*Figure 2.3: Exception-in-branch-shadow — `jump_taken_ex=1` and `exc_id=1` fire in the same cycle; `exc_eff=0` (branch wins); `mepc_q`/`mcause_q` stay at 0 (no CSR pollution).*

**Static (Always Not-Taken) vs. Dynamic (2-Bit Predictor) Comparison:**

*(Completed by the team member responsible for `rtl/branch_predictor.sv`.)*

| Benchmark | Predictor Type | Total Cycles | Retired Instrs | CPI | Misprediction Rate (%) |
| :--- | :--- | :---: | :---: | :---: | :---: |
| `sample_branch.s` | Static Not-Taken | | | | |
| `sample_branch.s` | Dynamic 2-Bit + BTB | | | | |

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
| MRET after ECALL completing end-to-end | Not reachable with the current ISA subset: no CSR write instruction (`csrrw`/`csrrs`) is implemented, so the exception handler cannot advance `mepc` past the faulting ECALL, and an MRET would re-enter the same ECALL in a loop. `golden_model.py` also lacks MRET support. Documented as a known limitation |

##### Known limitations

* `golden_model.py` treats `0x30200073` (MRET) as an illegal SYSTEM instruction; all five tests avoid MRET by using `ebreak` as the exception handler terminator.
* `branch_predictor.sv` remained a static not-taken stub during this work (out of our scope).
* `phase0_basic.s` is still a stub; the Phase 0 owner must complete it.

---

## 3. Phase 3: Memory Hierarchy (Caches & TLB)

### 3.1 Design Summary
* **Cache (`rtl/cache.sv`):** Organization (direct-mapped vs. 2-way, block size, number of sets, replacement/write policy, backing memory latency).
* **TLB (`rtl/tlb.sv`):** Number of entries, page size, replacement policy, and page-table walk mechanism (hardware walker vs. software-managed).

### 3.2 Verification Testbenches, Test Cases & Hit-Rate Measurements
| Test File / Trace | Access Pattern (Spatial / Temporal / Conflict) | Cache Hit Rate (%) | TLB Hit Rate (%) | CPI Impact |
| :--- | :--- | :---: | :---: | :---: |
| | | | | |

* Include waveform screenshots showing a cache miss stall (`resp_ready == 0`) followed by line fill and hit, and a TLB hit vs. miss.

### 3.3 Explicit AI Usage (Phase 3)
* **Tool(s) Used:**
* **Prompts / Questions Asked:** (e.g., generating memory-access stimulus/traces or debugging cache FSMs)
* **AI Output Summary:**
* **Verification & Corrections:** How you verified the stimulus locality distribution and cache/TLB correctness.

---

## 4. Bonus: Assertions & Functional Coverage (Optional)

*(Complete this section if your group attempted the Bonus track.)*

### 4.1 Pipeline Invariants & Assertions
List the Verilator-compatible assertions (`assert(...)` / clocked checks) added (e.g., no instruction retires twice, no forwarding from squashed instructions, PC redirect within $N$ cycles on exception).

### 4.2 Functional Coverage Results
Report the coverage points exercised (hazard types, exception causes, branch outcomes, cache/TLB hits and misses) using Verilator `--coverage` or custom cover counters.

### 4.3 Explicit AI Usage (Bonus)
* **Tool(s) Used / Prompts / Verification & Corrections:**
