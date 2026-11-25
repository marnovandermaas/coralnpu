#!/usr/bin/env bash
# Generate SystemVerilog from the pinned Sail model, restricted to the vector
# and Zvt modules.  Runs inside the aivhai-cv image; see
# ../sail_equivalence_plan.md (phase 1).
# Usage: gen_sail_sv.sh <toplevel> <outdir> [extra sail args...]
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
formal="$(dirname "$here")"
top="$1"
out="$2"
shift 2
export PATH=/opt/aivhai/opam/sail-riscv/bin:$PATH
mkdir -p "$out"
cd "$formal/build/sail-riscv/model"
# Sail processes the scattered-definition `end`s twice when given two project
# files, so the rvv_formal module is appended to a copy of the model's own.
cat riscv.sail_project "$here/rvv_formal.sail_project" > rvv_formal_combined.sail_project
sail --strict-var --strict-bitvector --strict-exponentials \
  --config "$formal/config/coralnpu_rv32_v128_e32.json" \
  rvv_formal_combined.sail_project rvv_formal \
  -O --Oconstant-fold \
  --sv --sv-output-dir "$out" -o rvv_exec_one \
  --sv-toplevel "$top" --sv-inregs --sv-outregs --sv-comb \
  --sv-no-strings "$@"
