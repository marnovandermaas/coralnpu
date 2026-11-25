#!/usr/bin/env python3
# Copyright 2026 lowRISC contributors.
# SPDX-License-Identifier: Apache-2.0
"""Rewrite sv2v output constructs that the yosys Verilog frontend rejects.

sv2v sometimes inlines the value of a packed localparam and then indexes the
literal, e.g. `320'h8000...07[i +: 32]`.  yosys cannot parse a part-select
of a literal.  Where the module declares `localparam [W-1:0] NAME = <lit>;`,
each `<lit>[` in that module is replaced by `NAME[`, which denotes the same
value.  The rewrite is only applied inside the declaring module, and the
script fails if any indexed literal is left anywhere.

yosys also rejects an attribute instance in front of a continuous assignment,
such as the DSP-mapping hint `(* use_dsp = "yes" *) assign ...`.  Such
attributes are synthesis hints with no effect on behavior, so they are
dropped.

Finally, sv2v lowers `$fatal` in a function to `$display` plus `$finish`,
which yosys rejects outside an initial block.  These are simulation-only
diagnostics (in fpnew_pkg, for invalid format arguments), so statements that
consist only of a `$display` or `$finish` call are dropped.

Usage: fixup_sv2v.py < in.v > out.v
"""

import re
import sys

LOCALPARAM_RE = re.compile(
    r"^\s*localparam\s+\[\d+:0\]\s+(\w+)\s*=\s*(\d+'h[0-9a-fA-F]+)\s*;")
INDEXED_LIT_RE = re.compile(r"\d+'[hHbBdD][0-9a-fA-F_]+\[")
ASSIGN_ATTR_RE = re.compile(r'\(\*[^*]*\*\)\s*(?=assign\b)')
SIM_TASK_RE = re.compile(r'^\s*\$(display|finish)\b.*;\s*$')


def main():
    out = []
    module = []
    for line in sys.stdin:
        if SIM_TASK_RE.match(line):
            continue
        module.append(ASSIGN_ATTR_RE.sub('', line))
        if line.startswith('endmodule'):
            out.extend(fix_module(module))
            module = []
    out.extend(module)
    text = ''.join(out)
    left = INDEXED_LIT_RE.findall(text)
    if left:
        sys.exit(f'fixup_sv2v: {len(left)} indexed literals remain, '
                 f'e.g. {left[0]}')
    sys.stdout.write(text)


def fix_module(lines):
    params = {}
    for line in lines:
        m = LOCALPARAM_RE.match(line)
        if m:
            params[m.group(2)] = m.group(1)
    if not params:
        return lines
    fixed = []
    for line in lines:
        if not LOCALPARAM_RE.match(line):
            for lit, name in params.items():
                line = line.replace(lit + '[', name + '[')
        fixed.append(line)
    return fixed


if __name__ == '__main__':
    main()
