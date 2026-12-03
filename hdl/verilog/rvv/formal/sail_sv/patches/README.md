# Sail-to-SystemVerilog Patches

**Status**: Living document
**Version**: 0.1.0
**Date**: 2026-12-03
**Project**: CoralNPU
**Design**: RvvCore, Sail RISC-V model, refinement proof

---

These patches make the phase 1 Sail-to-SystemVerilog step of [`../../sail_equivalence_plan.md`](../../sail_equivalence_plan.md) fast enough, and correct enough, to use.  They are experiment snapshots: the scripts do not apply them yet, and the working copies they come from live in the gitignored `build/exp/` directory.

## Files

| Patch | Applies to | Contents |
|---|---|---|
| `sail_sv_backend.patch` | Sail 0.20.3 `sail_sv_backend` (`src/sail_sv_backend/`) | The SystemVerilog backend plugin fixes and additions listed below |
| `sail_smt_backend.patch` | Sail 0.20.3 `sail_smt_backend` (`src/sail_smt_backend/`) | The same SSA and slice fixes for the SMT backend, used by the equivalence proof of the rewritten helpers |
| `sail-riscv-model.patch` | sail-riscv at `9aa9b4c` (`model/`) | Model changes: fixed-length element vectors, constant loop bounds, fixed-width Zvt helpers, the SEW dispatch pilot for `VMVSX` |

The two plugin patches are diffs against the opam sources in the `aivhai-cv` image (`/opt/aivhai/opam/sail-riscv/.opam-switch/sources/`).  Two of the patched files are new rather than modified:

- `jib_ssa_fix.ml` is a modified copy of libsail's `src/lib/jib_ssa.ml`, diffed against that file.
- `sv_dce.ml` is entirely new.

Libsail itself is not modified; each plugin carries its own copies.

## Changes

Each change is marked in the code by the upper-case tag shown here.

- **Speed.**
  - `linear_topsort` replaces a quadratic topological sort.
  - SHARED-PATHCONDS names each path condition instead of copying its formula.
  - DF-DOMINATE fixes an argument-order bug in libsail's `dominance_frontiers`, which produced phis and path conditions at every join.
  - PHI-ARGS makes phi renaming linear.
  - `--sv-dce` (`sv_dce.ml`) is a linear dead-code and copy-propagation pass, replacing the stock optimizer, which ran out of memory.
  - `Globals.prepend` returns early, and the output is written one definition at a time.
- **Correctness.**
  - SUBRANGE-LENGTH: libsail gives a runtime-width slice the source width as its length.  The bug is in both backends.
  - `uniquify_labels`: unrolled loops reused labels.
- **Missing cases.**
  - `signed` and `sign_extend` between runtime and fixed widths.
  - Element-wise conversion between fixed vectors (`smt_conversion_fv`).
  - FOOTPRINT-PASSTHROUGH: a register in a function's footprint that its body no longer writes.
- **Checks.**  WIDE-TO-LBITS reports any value wider than `--sv-bits-size` that would be silently truncated to a runtime-width bitvector.
- **Options.**
  - `--sv-skip f` drops f, and errors if anything still calls it.
  - DROP-MEASURES and SPECIALIZED-WIRES make `--sv-specialize` work with the rest of the flow.
  - `--sv-report-sizes`, `SV_PROFILE` and `SV_DUMP_JIB` are diagnostics.

## Building

In the `aivhai-cv` image, copy the stock plugin source tree, apply the patch in its backend directory, and build with `dune build -p sail_sv_backend` (or `sail_smt_backend`).  Do not run `opam env` first.  Load the result with `SAIL_NO_PLUGINS=1 sail --plugin <path>/sail_plugin_sv.cmxs`, together with the other stock plugins.

## Verification Status

Each fix was checked with yosys (miter and SAT, with `-enable_undef -set-def-inputs`) or z3 on small Sail examples, each with a mutated negative control.  An earlier version of those checks omitted `-enable_undef` and was unsound.  All checks have been rerun under the sound version except the dominance-frontier ones, which are still running.  The SMT proof results of the rewritten helpers are being regenerated, because they were produced with the slice-length bug.

<!--
Local Variables:
auto-fill-mode: nil
End:
-->
