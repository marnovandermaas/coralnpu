# RvvCore and Zvt Refinement Against the Sail RISC-V Model: Plan

**Status**: Living document
**Version**: 0.1.0
**Date**: 2026-11-25
**Project**: CoralNPU
**Design**: RvvCore, Sail RISC-V model, refinement proof

---

## Goal

Prove that every instruction retired by `RvvCore` ([`design/RvvCore.sv`](../design/RvvCore.sv)), including the Zvt (VME) matrix extension, produces the architectural effects that the Sail RISC-V model gives it from the same architectural pre-state.  The effects compared are:

- vector register file and matrix tile writes;
- `rd` and `frd` writebacks;
- `vl`, `vtype`, `vstart`, and `mtype`;
- `vxsat` and `fflags`;
- traps;
- traffic on the LSU and VME ports.

`RvvCore` holds neither memory nor the scalar and floating-point register files, and it receives instructions already split into `{opcode, bits[24:0]}`.  The property is therefore a per-instruction refinement, in the style of ISA-Formal and riscv-formal, rather than a whole-machine equivalence check.  The scalar core and the LSU are captured as environment assumptions.

Out of scope: timing, performance, and liveness.  A no-deadlock check may be added as a separate track.

## Reference Model and Tools

- **Specification**: [`Sigil-Logic/sail-riscv`](https://github.com/Sigil-Logic/sail-riscv/tree/zvt), branch `zvt`, pinned to one commit (at the time of writing, `9aa9b4c`, 2026-11-20).  The branch is upstream sail-riscv plus Zvt v0.4, modeled from `src/unpriv/zvt.adoc` in `riscv/riscv-isa-manual` at commit `aed99f8`.  Upstream sail-riscv does not include Zvt.
- **Configuration**:

  | Setting | Value |
  |---|---|
  | Base ISA | RV32 |
  | VLEN / ELEN | 128 / 32 |
  | Vector subsets | Zve32x, then Zve32f |
  | Tile edge (TE) | 16 (`te_exp = 4`; see `TILE_EDGE_DIM` in [`design/RvvFrontEnd.sv`](../design/RvvFrontEnd.sv)) |
  | Zvt sub-extensions | Only those the RTL implements |
  | Implementation-defined choices | Set to match the RTL |

- **Toolchain**: the AIVHAI `aivhai-cv` image, recorded by digest (`aivhai-images --digest aivhai-cv`).  It provides Sail 0.20.3, whose SystemVerilog backend (`sail -sv`) is used here, together with sv2v, yosys, SBY, and the bitwuzla, boolector, yices, cvc5, and z3 solvers.
- **Method**:
  1. Generate a SystemVerilog reference module from the Sail `execute` clauses.
  2. Add an observation port to the RTL, compiled only under `` `ifdef FORMAL ``, that reports each retirement and is backed by shadow copies of the architectural state.
  3. Check that the RTL and the reference agree on every retirement, first with bounded model checking and then with k-induction in SBY.
  4. In each phase, show that a deliberately broken design or model makes the check fail, and use cover properties to show that each instruction class actually retires.

## Phases

| # | Phase | Estimate |
|---|---|---|
| 0 | Fix the scope: pin the model, list the implemented instructions, record each implementation-defined choice, and confirm which Zvt specification revision the RTL implements | 1 wk |
| 1 | Toolchain spike: `sail -sv` on `vadd.vv` and on `msettm`, sv2v over the RTL, and a first deliberately broken run | 1–2 wk |
| 2 | Observation port, shadow state, and environment assumptions | 2–3 wk |
| 3 | Frontend: `vset*` and illegal-instruction traps | 1–2 wk |
| Z3 | Zvt configuration (`msett*`, `msetmtype*`) and VME retirement | 2–3 wk |
| 4 | Integer ALU, split by SEW, LMUL, mask, and tail/mask policy | 3–4 wk |
| 5 | Multiply/MAC, divide, reductions, permutations, and mask instructions, each unit proved alone and then substituted | 5–7 wk |
| 6 | Fixed point (`vxrm`, `vxsat`) | 1–2 wk |
| 7 | Vector and tile loads and stores, including fault-only-first | 3–4 wk |
| Z4 | Zvt processing-element array and accumulator: INT8 first, then FP32 and BF16 | 6–8 wk |
| 8 | Floating point (Zve32f) | 4–6 wk |
| 9 | Unbounded closure: strengthen invariants until induction closes, or record the bounded depth | 2–4 wk |

Total effort is roughly 8–11 person-months, with low to medium confidence.  Phases 5, 8, 9, and Z4 dominate the uncertainty.

## Design Decisions

- **Behavior the specification leaves open is checked as a set of allowed results.**  For example, an agnostic element may hold either its old value or all ones, so the check does not fail on legal behavior.  The RTL's current choices are listed in [`../Makefile`](../Makefile) (mask tail policy per instruction class, fault-only-first post-fault behavior).
- **Sail loops that depend on `vl` are unrolled** to the maximum vector length, so that the SystemVerilog backend can translate them.
- **ROB uops are grouped into whole instructions** at the observation port, using a last-uop marker.
- **The Sail model is validated by review and by counterexample triage, not by comparison with MPACT.**  The Zvt specification owner reviews the model against `zvt.adoc@aed99f8`; every proof counterexample is settled against the prose specification as an RTL bug, a model bug, or a specification ambiguity; and the model commit is recorded as an explicit trust assumption.

## Risks

1. **Floating-point code in C.**  Zve32f and the Zvt floating-point matrix multiplies call C SoftFloat and the C RVBNA functions (`riscv_rvbnaDot*` and `riscv_f32AddRoundOdd` in `model/extensions/Zvt/zvt_core.sail`), which the SystemVerilog backend cannot translate.  Rewriting them in pure Sail is the preferred fix.
2. **Solver blow-up** on 128-bit datapaths and on the processing-element array.
3. **Specification-version mismatch** between the RTL, whose comments cite section numbers such as "Zvt §12.1.1.5", and the Sail Zvt model.
4. **A new, lightly reviewed Sail Zvt model.**
5. **RTL churn.**  Each proof campaign is pinned to an RTL commit and re-run in CI.

## Open Questions

1. Which Zvt specification revision does the RTL implement?
2. Who can rewrite the RVBNA functions in pure Sail?

## First Step

Phases 0 and 1, about two weeks, resolve the riskiest unknowns: whether the Sail SystemVerilog backend handles the vector and Zvt clauses, and whether the RTL and the model agree on the Zvt specification revision.

<!--
Local Variables:
auto-fill-mode: nil
End:
-->
