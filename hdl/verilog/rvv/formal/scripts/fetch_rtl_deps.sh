#!/usr/bin/env bash
# Copyright 2026 lowRISC contributors.
# SPDX-License-Identifier: Apache-2.0
#
# Fetch the external RTL the RVV backend depends on (cvfpu, common_cells,
# fpu_div_sqrt_mvp) at the commits, SHA-256 sums and patches pinned in
# rules/repos.bzl, so that the formal flow can run outside Bazel.
#
# Usage: fetch_rtl_deps.sh <destdir>
# Run it inside the aivhai-cv image, which provides curl, unzip and patch.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../../../../.." && pwd)"
dest="$1"
mkdir -p "$dest"

# fetch <name> <url> <sha256> <strip_prefix> [patch...]
fetch() {
  local name="$1" url="$2" sha="$3" prefix="$4"
  shift 4
  if [[ -d "$dest/$name" ]]; then
    return
  fi
  local zip="$dest/$name.zip"
  curl -sSfL -o "$zip" "$url"
  echo "$sha  $zip" | sha256sum -c --quiet
  unzip -q -d "$dest" "$zip"
  mv "$dest/$prefix" "$dest/$name"
  rm "$zip"
  # patch(1), like Bazel's http_archive, tolerates context offsets that
  # git apply rejects (0008 needs that).
  local p
  for p in "$@"; do
    patch -s -p1 -d "$dest/$name" < "$repo/$p"
  done
}

cvfpu_commit=bb65bdedd07711dfd41c621382f940a5cbb93046
fetch cvfpu \
  "https://github.com/openhwgroup/cvfpu/archive/$cvfpu_commit.zip" \
  0723e6a6feb8e033679d2f9145f99ee4fb26c80e67b3662a8eec9b61bd30f6cc \
  "cvfpu-$cvfpu_commit" \
  third_party/cvfpu/0001-Fix-max_num_lanes-issue-in-DC.patch \
  third_party/cvfpu/0002-Remove-SVH-includes.patch \
  third_party/cvfpu/0003-Fill-in-unreachable-state-in-fpnew_divsqrt_th_32-fsm.patch \
  third_party/cvfpu/0004-Remove-ternary-operator-from-pkg-causing-dc-crash.patch \
  third_party/cvfpu/0005-Fix-fsm-complete.patch \
  third_party/cvfpu/0006-Fix-syn-tool-compatibility-issues.patch \
  third_party/cvfpu/0007-Fix-nan-boxing-divsqrt.patch \
  third_party/cvfpu/0008-Fix-num-lanes-multifmt-slice.patch \
  third_party/cvfpu/0009-Rebalance-fpnew-fma-pipeline-stages.patch \
  third_party/cvfpu/0010-Move-LZA-leading-zero-counter-to-norm-stage.patch

cc_commit=6aeee85d0a34fedc06c14f04fd6363c9f7b4eeea
fetch common_cells \
  "https://github.com/pulp-platform/common_cells/archive/$cc_commit.zip" \
  4d27dfb483e856556812bac7760308ea1b576adc4bd172d08f7421cea488e5ab \
  "common_cells-$cc_commit"

mvp_commit=86e1f558b3c95e91577c41b2fc452c86b04e85ac
fetch fpu_div_sqrt_mvp \
  "https://github.com/pulp-platform/fpu_div_sqrt_mvp/archive/$mvp_commit.zip" \
  27bd475637d51215416acf6fdb78e613569f8de0b90040ccc0e3e4679572d8c4 \
  "fpu_div_sqrt_mvp-$mvp_commit"
