#!/bin/bash
cd "$(dirname "$0")/.."
rm -rf cov cov_report; mkdir cov
V="verilator --coverage-user +define+VM_COV -CFLAGS '-include verilated_cov.h'"
F='PASS|FAIL|Assert|%Error'
save(){ [ -f coverage.dat ] && mv coverage.dat cov/$1.dat; }
make clean >/dev/null
for f in tb/programs/*.s; do
  n=$(basename $f .s); [ $n = vm_test ] && continue
  echo "== $n"; make test PROGRAM=$f VERILATOR="$V" 2>&1 | grep -E "$F"; save $n
done
for t in tb_vm tb_bp_bench tb_cache tb_tlb tb_phase3_bench tb_phase3_vm_fault; do
  echo "== $t"; make clean >/dev/null
  if make build TB_SRCS=tb/$t.sv TOP_MODULE=$t VERILATOR="$V" >/tmp/b.log 2>&1; then
    ./obj_dir/V$t | grep -E "$F"; save $t
  else tail -15 /tmp/b.log; fi
done
make clean >/dev/null
ls cov
verilator_coverage --annotate cov_report --annotate-min 1 cov/*.dat
python3 scripts/sum_coverage.py | tee coverage_summary.txt
