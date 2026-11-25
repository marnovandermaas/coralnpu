#!/usr/bin/env bash
# Copyright 2026 lowRISC contributors.
# SPDX-License-Identifier: Apache-2.0
#
# Run every phase 1 step of ../sail_equivalence_plan.md from a clean checkout:
# fetch the pinned Sail model and external RTL, generate SystemVerilog from
# the Sail vector and Zvt modules, convert the RvvCore RTL with sv2v, and
# elaborate it in yosys.  Each step runs in the pinned aivhai-cv image and
# reports its exit status, wall time and peak memory to build/phase1/.
#
# Usage (on the host, from anywhere): phase1_run.sh [extra gen_sail_sv args]
#   e.g. phase1_run.sh --sv-disable-optimizations
set -uo pipefail

IMAGE=ghcr.io/sigil-logic/aivhai-cv@sha256:45395252c150a689e8e46fb7269f04a082518fd7322fdf1e50db8266e09ccde7
SAIL_REPO=https://github.com/Sigil-Logic/sail-riscv
SAIL_COMMIT=9aa9b4c21bb8cb4e2ff4e44fe49e73bb2490bec6

formal="$(cd "$(dirname "$0")/.." && pwd)"
repo="$(cd "$formal/../../../.." && pwd)"
build="$formal/build"
logs="$build/phase1"
mkdir -p "$logs"

# step <name> <command...>: run a command in the image, in the repository,
# and record its outcome.
step() {
  local name="$1"
  shift
  echo "== $name"
  podman run --rm --pull=never --userns=keep-id:uid=1000,gid=1000 \
    -v "$repo:$repo" -w "$formal" --entrypoint bash "$IMAGE" -c '
      SECONDS=0
      "$@" > "'"$logs/$name"'.log" 2>&1
      rc=$?
      echo "exit=$rc elapsed=${SECONDS}s peak=$(cat /sys/fs/cgroup/memory.peak 2>/dev/null)"
      exit $rc' _ "$@" | tee "$logs/$name.status"
}

if [[ ! -d "$build/sail-riscv" ]]; then
  git clone -q --filter=blob:none "$SAIL_REPO" "$build/sail-riscv"
fi
git -C "$build/sail-riscv" checkout -q "$SAIL_COMMIT"

step fetch_rtl_deps scripts/fetch_rtl_deps.sh "$build/deps"
step sail_sv sail_sv/gen_sail_sv.sh rvv_exec_one "$build/sail_sv" "$@"
scripts/rtl_filelist.sh "$build/deps" > "$build/rtl.f"
step convert_rtl scripts/convert_rtl.sh "$build/rtl.f" "$build/RvvCore.v"
cat > "$build/yosys_elab.ys" <<'EOF'
read_verilog -sv build/RvvCore.v
hierarchy -check -top RvvCore
proc
flatten
opt_clean
stat
EOF
step yosys_elab yosys -q -l "$logs/yosys_elab.yosys.log" -s "$build/yosys_elab.ys"

echo "== versions"
podman run --rm --pull=never --entrypoint bash "$IMAGE" -lc \
  'export PATH=/opt/aivhai/opam/sail-riscv/bin:$PATH; sail --version; sv2v --version; yosys -V' |
  tee "$logs/versions.txt"
echo "Logs: $logs"
