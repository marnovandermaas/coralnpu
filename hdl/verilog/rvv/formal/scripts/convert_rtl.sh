#!/usr/bin/env bash
# Copyright 2026 lowRISC contributors.
# SPDX-License-Identifier: Apache-2.0
#
# Convert RvvCore and everything it instantiates to plain Verilog for yosys.
# Runs inside the aivhai-cv image (sv2v, python3).
#
# Usage: convert_rtl.sh <filelist> <output.v>   (filelist from rtl_filelist.sh)
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
flist="$1"
out="$2"

args=()
srcs=()
while read -r line; do
  case "$line" in
    +define+*) args+=("-D${line#+define+}") ;;
    +incdir+*) args+=("-I${line#+incdir+}") ;;
    '') ;;
    *) srcs+=("$line") ;;
  esac
done < "$flist"

sv2v "${args[@]}" --top=RvvCore "${srcs[@]}" > "$out.sv2v"
python3 -I "$here/fixup_sv2v.py" < "$out.sv2v" > "$out"
rm "$out.sv2v"
