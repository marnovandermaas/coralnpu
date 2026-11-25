#!/usr/bin/env bash
# Copyright 2026 lowRISC contributors.
# SPDX-License-Identifier: Apache-2.0
#
# Print the file list (sv2v/Verilator syntax) for RvvCore as the VmeCoreMini
# configuration builds it: VLEN=128, Zve32f, Zvfbfwma and Zvt with BF16
# matrix multiply.  The defines mirror VME_CORE_MINI_AXI_VOPTS in
# hdl/chisel/src/coralnpu/flags.bzl and the header GenerateBackendConfig
# writes in hdl/chisel/src/coralnpu/rvv/RvvCore.scala.
#
# Usage: rtl_filelist.sh <depsdir>   (depsdir as made by fetch_rtl_deps.sh)
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
rvv="$(cd "$here/../.." && pwd)"
deps="$(cd "$1" && pwd)"

defines=(
  VLEN_128 ZVE32F_ON ZVT_ON ZVTBF16FMM_ON ZVFBFWMA_ON USE_GENERIC TB_SUPPORT
  # Contents of the generated rvv_config.svh.
  RVV_CONFIG_SVH DISPATCH3 UNMK_USCS_LOAD_NOHANDSHAKE ARBITER_ON
)
for d in "${defines[@]}"; do
  echo "+define+$d"
done
echo "+incdir+$rvv/inc"
echo "+incdir+$deps/common_cells/include"

# cvfpu patch 0002 removes its `include lines, so the common_cells macro
# headers are listed ahead of every source that uses them.
echo "$deps/common_cells/include/common_cells/registers.svh"
echo "$deps/common_cells/include/common_cells/assertions.svh"

# Packages first.
echo "$deps/cvfpu/src/fpnew_pkg.sv"
echo "$deps/common_cells/src/cf_math_pkg.sv"
echo "$deps/fpu_div_sqrt_mvp/hdl/defs_div_sqrt_mvp.sv"

echo "$deps/common_cells/src/lzc.sv"
find "$deps/cvfpu/src" -name '*.sv' ! -name fpnew_pkg.sv | sort
find "$deps/cvfpu/vendor/openc910/C910_RTL_FACTORY/gen_rtl" -name '*.v' | sort
find "$deps/fpu_div_sqrt_mvp/hdl" -name '*.sv' ! -name defs_div_sqrt_mvp.sv | sort

# The RVV sources that RvvCore actually instantiates.  Dead modules are left
# out because some no longer parse or elaborate (zvt_acc.sv uses an undefined
# NUM_ACC; fifo_flopped.sv connects a nonexistent edff port).
ls "$rvv"/design/*.sv "$rvv"/design/Zvt/*.sv "$rvv"/common/*.sv |
  grep -v '_tb\.sv$' |
  python3 -I "$here/reachable_files.py" RvvCore
