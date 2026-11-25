#!/usr/bin/env python3
# Copyright 2026 lowRISC contributors.
# SPDX-License-Identifier: Apache-2.0
"""Filter SystemVerilog files to those defining modules reachable from a top.

Reads candidate file paths on stdin and prints, in input order, the files
that define a module reachable from TOP through instantiations.  sv2v parses
every file it is given, so leaving out dead modules (some of which have stale
port names) keeps the RvvCore conversion to the design that is actually
elaborated.  Instantiations are found syntactically: a known module name at
the start of a statement, followed by a parameter list or an instance name.

Usage: reachable_files.py TOP < files
"""

import re
import sys

MODULE_RE = re.compile(r'^\s*module\s+(\w+)', re.M)


def strip_comments(text):
    text = re.sub(r'/\*.*?\*/', '', text, flags=re.S)
    return re.sub(r'//[^\n]*', '', text)


def main(top):
    files = [line.strip() for line in sys.stdin if line.strip()]
    defined = {}
    body = {}
    for path in files:
        text = strip_comments(open(path, errors='replace').read())
        body[path] = text
        for name in MODULE_RE.findall(text):
            defined[name] = path
    if top not in defined:
        sys.exit(f'top module {top} not defined in the given files')
    inst_re = re.compile(r'(?:^|[;\s])(' + '|'.join(map(re.escape, defined)) +
                         r')\s*(?:#|\w+\s*\()')
    keep = set()
    work = [defined[top]]
    while work:
        path = work.pop()
        if path in keep:
            continue
        keep.add(path)
        for name in inst_re.findall(body[path]):
            work.append(defined[name])
    for path in files:
        if path in keep:
            print(path)


if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    main(sys.argv[1])
