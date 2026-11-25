#!/usr/bin/env python3
# Copyright 2026 lowRISC contributors.
# SPDX-License-Identifier: Apache-2.0
"""Derive the CoralNPU Sail model configuration from a sail-riscv default.

sail-riscv's CMake configure step writes one default configuration per
(XLEN, VLEN, ELEN) under <build>/config/.  This script takes the RV32,
VLEN=128, ELEN=32 default, disables every extension CoralNPU does not
implement, and applies the implementation-defined choices the RVV/Zvt RTL
makes.  The result is the configuration the refinement proof is checked
against (see ../sail_equivalence_plan.md).

Usage: gen_sail_config.py <rv32d_v128_e32.json> <output.json>
"""

import json
import re
import sys

# Extensions CoralNPU's RvvCoreMini/VmeCoreMini implement (doc/overview.md):
# RV32IMF_Zba_Zbb_Zicsr_Zifencei_Zfbfmin + Zve32x/Zve32f/Zvfbfmin + Zvt.
# M-mode and U-mode are kept so that privilege checks are well defined.
ENABLED = {
    'M',
    'F',
    'B',  # Covers Zba/Zbb/Zbs in the model; Zbs is not used by the RVV proof.
    'Zicsr',
    'Zifencei',
    'Zfbfmin',
    'Zvfbfmin',
    'Zvfbfwma',  # RTL gates Zvfbfmin and Zvfbfwma on one define (ZVFBFWMA_ON).
    'U',
    'Zicntr',
}

# Zvt sub-extensions the RTL implements.  Keep in sync with the instruction
# inventory (rtl_inventory.md).
ZVT_ENABLED = {
    'Zvtbase',
    'Zvt8e',
    'Zvt16e',
    'Zvti8i32mm',
    'Zvtbf16fmm',
    'Zvtfmm',
}

# Implementation-defined Zvt parameters matching the RTL.
ZVT_PARAMS = {
    'te_exp': 4,  # TILE_EDGE_DIM = 16 in RvvFrontEnd.sv.
    'tile_tail': 'ZvtTileTail_Undisturbed',
    'misaligned_exception': 'ZvtMisaligned_AlignmentException',
}


def main(src, dst):
    text = open(src).read()
    cfg = json.loads(re.sub(r'^\s*//.*$', '', text, flags=re.M))
    ext = cfg['extensions']
    for name, val in ext.items():
        if isinstance(val, dict) and 'supported' in val:
            val['supported'] = name in ENABLED or name in ZVT_ENABLED
    assert ext['V']['vlen_exp'] == 7 and ext['V']['elen_exp'] == 5, \
        'expected the VLEN=128, ELEN=32 default configuration'
    ext['Zvt'].update(ZVT_PARAMS)
    with open(dst, 'w') as f:
        json.dump(cfg, f, indent=2, sort_keys=True)
        f.write('\n')


if __name__ == '__main__':
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(sys.argv[1], sys.argv[2])
