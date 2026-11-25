// Sail-to-SystemVerilog feasibility check (phase 1 of
// ../sail_equivalence_plan.md): a toplevel that decodes and executes one
// 32-bit instruction against the register state passed in by --sv-inregs and
// returned by --sv-outregs.

val rvv_exec_one : bits(32) -> bool
function rvv_exec_one(insn) = {
  match execute(encdec(insn)) {
    Retire_Success() => true,
    _ => false,
  }
}
