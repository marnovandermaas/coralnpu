# RvvCore RTL Instruction Inventory (VLEN=128, ZVE32F_ON, ZVT_ON)

**Status**: Static artifact
**Version**: 0.1.0
**Date**: 2026-11-25
**Project**: CoralNPU

---

Scope: `hdl/verilog/rvv` at branch `hoarde_sail_proof` (HEAD `b18dd257`), read-only.  Line numbers are `file:line` relative to `hdl/verilog/rvv/` unless prefixed `chisel/` (= `hdl/chisel/src/coralnpu/`).  Where the scalar-side Chisel front end decides legality it is cited, because the RVV RTL itself does not trap on most illegal encodings (see section 1).

Encoding convention used by the RTL: the 25-bit `bits` field is `inst[31:7]`, so `bits[24:19]`=funct6, `bits[18]`=vm, `bits[17:13]`=vs2/rs2/umop, `bits[12:8]`=vs1/rs1/imm5, `bits[7:5]`=funct3 (width for loads/stores), `bits[4:0]`=vd/rd.  `opcode` is compressed to `LOAD`/`STORE`/`RVV` (inc/rvv_backend.svh:106-121).  Note that the scalar converter maps both OP-V (`1010111`) and OP-VE (`1110111`) to the same `RVV` opcode (chisel/rvv/RvvDecode.scala:393-400), so the RVV RTL cannot distinguish them.

## 0. Build configuration that matters

| Define | Effect | Default when ZVT_ON build is produced |
|---|---|---|
| `VLEN_128` | VLEN=128, VLENB=16 (inc/rvv_backend_define.svh:5-15) | yes |
| `ZVE32F_ON` | OPFVV/OPFVF decode, frm in config state | yes (flags.bzl:47) |
| `ZVT_ON` | Zvt/VME: mset*, tile ld/st, vtmv, vtzero, matmul | yes (flags.bzl:65) |
| `ZVTBF16FMM_ON` | BF16 matmul (SEW16, mtwiden=2, altfmt=1) | yes; always paired with ZVT_ON (flags.bzl:66, chisel/rvv/RvvCore.scala:694-695, fpga/BUILD, tests/*/BUILD) |
| `ZVTI16I32MM_ON` | INT16 matmul (SEW16, mtwiden=2) | **not defined anywhere in build files** -> INT16 matmul rejected |
| `ZVFBFWMA_ON` | `vfwmaccbf16`, `vfncvtbf16.f.f.w`, `vfwcvtbf16.f.f.v` (i.e. both Zvfbfwma and Zvfbfmin are behind this one define) | emitted into generated `rvv_backend_config.svh` when `--enableVectorBf16=True` (chisel/rvv/RvvCore.scala:688-691; flags.bzl:23 sets it True) — **not** passed as a `-D` in flags.bzl VOPTS, so a bare `-DZVE32F_ON -DZVT_ON` build without the generated config has no BF16 vector ops |
| `RVVCHECK_VSTART_VL` | if defined, vl==0 or vstart>=vl makes every arith/LSU instruction "illegal" | not defined anywhere |
| `AGNOSTIC_ONE` | would make agnostic elements read back as all-ones in bypass | not defined (and references `vector_csr.vtype.vta`, which no longer exists) |
| `REDUCE_LMUL` (param) | FrontEnd shrinks internal `lmul` to fit vl; legality uses `lmul_orig` | 1 (design/RvvFrontEnd.sv:27) |

If the RTL is built literally with only `VLEN_128 ZVE32F_ON ZVT_ON` (no generated config), then: no Zvfbfmin/Zvfbfwma, no BF16 matmul, no INT16 matmul; Zvt = INT8 matmul + FP32 matmul only.

## 1. How legal/illegal is signalled (three layers)

1. **Scalar decode (Chisel)** — `RvvCompressedInstruction.from_uncompressed` (chisel/rvv/RvvDecode.scala:351-411) marks an instruction invalid (scalar illegal-instruction trap) if:
   - LOAD/STORE-FP major opcode with `mew=0` and width not in {000,101,110} (EEW 64 and others rejected), or `mew=1` and not a well-formed VME tile ld/st (width=111, rd=0, vm=1, mop=00, inst[31:29] in {000,001,010}) (RvvDecode.scala:355-382);
   - OP-V float instruction in the `isIllegalFloat` list: all FP widening ops (`funct6[5:3]==110`, `111000`, `111100..111111`) and BF16 ops when `enableVectorBf16=false` (RvvDecode.scala:83-120);
   - OP-VE (`1110111`) other than funct6=111100, vm=1, funct3 in {000, 001(if enableFloat)} (RvvDecode.scala:413-426).
   Dispatch-time faults (`io.rvvFault`, chisel/scalar/Decode.scala:1036-1075): vstart!=0 for the `requireZeroVstart` set (RvvDecode.scala:124-166); vill=1 for non-whole-register vector loads/stores; `mstatus.MS==Off` for tile ops/vtdiscard; vill=1 for vtdiscard; VME tile ld/st with mtwiden==0.
2. **RvvFrontEnd** — `trap_valid_o`/`trap_data_o` (design/RvvFrontEnd.sv:83-84, 749-769), first trapping slot wins, computed at RvvFrontEnd.sv:660-671:
   - any `opcode==RVV` instruction that is not a vset*/mset* (`!vconfig_change`) and not `vmv<nr>r.v`, when the post-instruction vtype has `vill=1`;
   - `msettm`/`msettk` when `mtwiden==0` (`mset_illegal_trap`, RvvFrontEnd.sv:393-411);
   - `vtmv.v.t`, `vtmv.t.v`, `vtzero`, and **any** funct6=111100 RVV-opcode instruction when `mtwiden==0` (RvvFrontEnd.sv:664-669).
   Trapped instructions are not enqueued (`unaligned_cmd_valid`, RvvFrontEnd.sv:673-678) and do not write rd (RvvFrontEnd.sv:705-711).
3. **Backend decode** (`rvv_backend_decode_unit{,_ari,_lsu}.sv`) — `lcmd_valid = check_special & check_common & inst_valid` (design/rvv_backend_decode_unit_ari.sv:3082, 4162; design/rvv_backend_decode_unit_lsu.sv:3225, 3574).  **An instruction that fails backend decode is not trapped.**  It is retired directly as a no-op with `w_valid=0`, `trap_flag=0` (design/rvv_backend_decode.sv:59-86; wired unconditionally to `rd_valid_rob2rt_o` at design/rvv_backend.sv:1409-1410).  Only under `ASSERT_ON` is an `$info`/`$error` emitted (design/rvv_backend_decode_unit.sv:96-111).  The comment at rvv_backend_decode.sv:62-63 ("un-decoded instructions trap directly in the scalar core") is only true for the subset filtered by layer 1.

Consequence: misaligned register groups, forbidden overlaps, unsupported SEW/LMUL for a given op, reserved funct6/vs1 sub-opcodes in OP-V, reserved `frm`, matmul with vstart!=0 or bad tm/tn/tk, and unknown funct3=111 encodings are **silently NOP-retired**, not trapped.

## 2. Configuration instructions (RvvFrontEnd.sv)

All have opcode RVV, funct3=111 (`bits[7:5]==3'b111`, RvvFrontEnd.sv:211-213).

| Mnemonic | Decode condition | Line | Behaviour |
|---|---|---|---|
| `vsetvli rd, rs1, vtypei` | `bits[24]==0` | 214-236 | AVL per RVV §6.2 (rs1=x0,rd=x0 -> keep vl; rs1=x0,rd!=x0 -> ~0).  `vtype` from `bits[23:13]`; reserved = `bits[23:22]`; `bits[21]` -> `altfmt` (ZVT_ON).  mtype cleared (tk=tm=mtwiden=0). |
| `vsetivli rd, uimm, vtypei` | `bits[24:23]==11` | 237-252 | AVL = uimm5; reserved = `bits[22]`; `bits[21]` -> altfmt; mtype cleared. |
| `vsetvl rd, rs1, rs2` | `bits[24:18]==1000000` (tightened, comment 254-256) | 253-280 | vtype from rs2[7:0]; reserved = rs2[31:9]; rs2[8] -> altfmt; mtype cleared.  Other funct7 with `bits[24:23]==10` are not vsetvl. |
| `msetmtype rs1, rs2` (Zvt) | `bits[24:18]==1000010 && rd==0` | 284-342 | mtype<-rs1 (`mtwiden=rs1[1:0]`, `tk=rs1[7:5]`, `tm=rs1[23:10]`), vtype<-rs2 (SEW rs2[5:3], altfmt rs2[8]), vl<-0.  If mtwiden!=0: rs1 reserved bits [31:24],[9:8],[4:2] -> vill; ta=ma=1; LMUL derived (SEW8->m1, SEW16->m2, SEW32->m4, else reserved); tk clamped to KMAX; tm clamped to 16.  If mtwiden==0: tk=tm=0, LMUL/ta/ma from rs2. No rd write. |
| `msetmtypei imm` (Zvt) | `bits[24:22]==100 && bits[20:18]==100 && bits[15:13]==100 && bits[12:10]==000 && rd==0` | 343-371 | `mtwiden=bits[9:8]`, `SEW={0,bits[17:16]}`, `altfmt=bits[21]`, **tk=tm=0**, vl<-0.  mtwiden!=0: ta=ma=1, LMUL derived as above; mtwiden==0: LMUL=m1, ta=ma=0.  No reserved-bit check.  No rd write. |
| `msettn rd, rs1` (Zvt) | `bits[24:18]==1000100 && bits[17:13]==00000` | 374-392 | mtwiden==0: behaves as vsetvl AVL rules (Table 46 x0 cases).  mtwiden!=0: AVL = x[rs1] (x0 -> 0).  vl = min(AVL, VLMAX) (VLMAX=16 for all legal Zvt configs); vtype/vill preserved (470-472); rd <- vl. |
| `msettm rd, rs1` (Zvt) | `... bits[17:13]==00001` | 393-408 | mtwiden==0 -> **trap**.  Else tm <- min(x[rs1], 16); rd <- new tm; vl unchanged. |
| `msettk rd, rs1` (Zvt) | `... bits[17:13]==00010` | 409-431 | mtwiden==0 -> **trap**.  Else tk <- min(x[rs1], KMAX(SEW)); rd <- new tk. |
| `bits[24:18]==1000100, bits[17:13]==00011` and any other unmatched funct3=111 encoding | — | 432 (`default: ;`) | Not a config op, not trapped by FrontEnd (unless vill=1); goes to backend, which has no OPCFG decode -> silent NOP. |

vill computation (RvvFrontEnd.sv:438-490): SEW8 vill for LMUL 1/8 and reserved; SEW16 also 1/4; SEW32 also 1/2; SEW64/reserved SEW always vill; reserved bits -> vill.  ZVT_ON adds: altfmt=1 with SEW>=32 -> vill (474-478); mtwiden!=0 with SEW*TWIDEN>32 (SEW16&mtwiden=3, SEW32&mtwiden>=2) -> vill (479-488).  On vill: vl=0, vtype=0 (SEW8, m1, ta=ma=0), mtype=0, altfmt=0 (504-518).  VL: if AVL>VLMAX then vl=VLMAX (RVV §6.3 option, 519-522).

Packed mtype view: `{8'd0, tm[13:0], 2'd0, tk[2:0], 3'd0, mtwiden[1:0]}` (RvvFrontEnd.sv:722, 731), i.e. tk occupies [7:5] (3 bits; chisel/rvv/RvvCore.scala:663-664 notes the spec says [6:5] — "spec discrepancy").

## 3. Arithmetic instructions (design/rvv_backend_decode_unit_ari.sv)

Section anchors: EMUL/uop count 168-2262 (OPIVV 177, OPIVX 592, OPIVI 770, OPMVV 965, OPMVX 1356, OPFVV 1677, OPFVF 2088); EEW 2265-3076 (OPI 2276, OPM 2509, OPF 2878); `check_special` 3259-3792; `check_common` 3799-3810; alignment 3812-3884; evstart 3895-3952; evl 3955-4043; agnostic 4145-4154.  funct6 constants: inc/rvv_backend_opcode.svh.

Common rules for every arithmetic op (`check_common`, 3799): `!vill` (except `vmv<nr>r.v`), vd/vs2/vs1 aligned to their EMUL (3812-3884; fractional LMUL treated as EMUL1), EEW legal (`eew_max!=EEW_NONE`), EMUL legal (`emul_max!=EMUL_NONE`; LMUL=1/8 never listed), OPF: `frm < 5` (4114).  LMUL rows: SEW-op-SEW groups accept LMUL 1/4,1/2,1,2,4,8 (subject to vill); widening/narrowing accept 1/4..4 (LMUL8 -> EMUL_NONE).

Masking legend: "vm=0/1" = both forms; "vm=0 only" = mask-required; "vm=1 only" = unmasked only.  "v0-ovl" = vd must not be v0 when vm=0 (`check_vd_overlap_v0`).

### 3.1 OPIVV / OPIVX / OPIVI (integer, SEW 8/16/32 unless noted)

| Mnemonic(s) | funct6 | funct3 forms | SEW | Masking / extra checks | Lines (EEW / check_special) |
|---|---|---|---|---|---|
| vadd | 000000 | VV, VX, VI | 8/16/32 | vm=0/1, v0-ovl | 2279 / 3266, 3337, 3400 |
| vsub | 000010 | VV, VX | 8/16/32 | vm=0/1, v0-ovl | 2280 / 3267, 3338 |
| vrsub | 000011 | VX, VI (VV rejected by check_special) | 8/16/32 | v0-ovl | 2281 / 3339, 3401 |
| vminu, vmin, vmaxu, vmax | 000100-000111 | VV, VX | 8/16/32 | v0-ovl | 2294-2297 / 3274-3277, 3343-3346 |
| vand, vor, vxor | 001001-001011 | VV, VX, VI | 8/16/32 | v0-ovl | 2284-2286 / 3268-3270 |
| vrgather | 001100 | VV, VX, VI | 8/16/32 | v0-ovl, vd!=vs2 (and !=vs1 for VV) group overlap | 2302 / 3322-3325, 3391-3394, 3447-3450 |
| vrgatherei16.vv | 001110 (VV) | VV | 8/16/32 (vs1 EEW16) | v0-ovl, no vd/vs overlap | 2432-2456 / 3322 |
| vslideup | 001110 (VX/VI) | VX, VI | 8/16/32 | v0-ovl, no vd/vs2 overlap; evstart=max(vstart,offset) | 2457-2477 / 3391, 3447; 3902-3923 |
| vslidedown | 001111 | VX, VI | 8/16/32 | v0-ovl | 2301 / 3357, 3412.  (`OPIVV` listed in check_special 3285 but has no EMUL entry -> rejected) |
| vadc, vsbc | 010000, 010010 | vadc VV/VX/VI; vsbc VV/VX | 8/16/32 | vm=0 only, vd!=v0 | 2282-2283 / 3289-3291, 3361-3363, 3416 |
| vmadc, vmsbc | 010001, 010011 | vmadc VV/VX/VI; vmsbc VV/VX | 8/16/32, vd EEW1 | vm=0/1, no partial vd/vs overlap | 2328-2361 / 3294-3302 |
| vmerge / vmv.v.* | 010111 | VV, VX, VI | 8/16/32 | vm=0 -> vmerge (vd!=v0); vm=1 -> vmv.v.* (vs2 must be 0) | 2385-2412 / 3312-3314, 3386, 3437 |
| vmseq, vmsne | 011000, 011001 | VV, VX, VI | 8/16/32, vd EEW1 | vm=0/1 | 2330-2331 |
| vmsltu, vmslt | 011010, 011011 | VV, VX | 8/16/32 | vm=0/1 | 2332-2333 |
| vmsleu, vmsle | 011100, 011101 | VV, VX, VI | 8/16/32 | vm=0/1 | 2334-2335 |
| vmsgtu, vmsgt | 011110, 011111 | VX, VI | 8/16/32 | vm=0/1 | 2336-2337 / 3374-3375, 3425-3426 |
| vsaddu, vsadd | 100000, 100001 | VV, VX, VI | 8/16/32 | v0-ovl | 2290-2291 |
| vssubu, vssub | 100010, 100011 | VV, VX | 8/16/32 | v0-ovl | 2298-2299 |
| vsll | 100101 | VV, VX, VI | 8/16/32 | v0-ovl | 2287 |
| vsmul | 100111 | VV, VX | 8/16/32 | v0-ovl | 2300 / 3282, 3354 |
| vmv1r/2r/4r/8r.v | 100111 (VI) | VI | ignores vtype (EEW from SEW) | vm=1 only, imm[4:3]=00, nr in {0,1,3,7}; executes with vill=1 (3794-3799); evl = NR*VLEN/EEW (3955-4019) | 934-960 / 3442-3444 |
| vsrl, vsra | 101000, 101001 | VV, VX, VI | 8/16/32 | v0-ovl | 2288-2289 |
| vssrl, vssra | 101010, 101011 | VV, VX, VI | 8/16/32 | v0-ovl | 2292-2293 |
| vnsrl, vnsra, vnclipu, vnclip | 101100-101111 | VV, VX, VI | SEW 8/16 only (vs2 EEW 2*SEW) | v0-ovl, no partial vd/vs2 overlap | 2363-2383 / 3305-3309 |
| vwredsumu, vwredsum | 110000, 110001 | VV | SEW 8/16 only | vstart must be 0 | 2414-2430 / 3317-3319 |
| (Zvt) vtmmacc-int (VTXMMXTVV) | 111100 | VV | see section 5 | | 2481-2505 / 3328-3331 |

### 3.2 OPMVV / OPMVX (integer, mask, permute)

| Mnemonic(s) | funct6 | Forms | SEW | Masking / checks | Lines |
|---|---|---|---|---|---|
| vredsum/and/or/xor/minu/min/maxu/max | 000000-000111 | VV | 8/16/32 | vstart must be 0 | 2613-2620 / 3513-3523 |
| vaaddu, vaadd, vasubu, vasub | 001000-001011 | VV, VX | 8/16/32 | v0-ovl | 2608-2611 / 3506-3509, 3602-3605 |
| vslide1up, vslide1down | 001110, 001111 | VX | 8/16/32 | 1up: no vd/vs2 overlap; v0-ovl | 2621-2622 / 3606, 3620-3623 |
| vmv.x.s | 010000 vs1=00000 | VV | 8/16/32 | vm=1 only; executes when vl=0 / vstart>=vl | 2684-2706 / 3543-3545 |
| vcpop.m, vfirst.m | 010000 vs1=10000/10001 | VV | any | vm=0/1; vstart must be 0 | 2688-2689 / 3539-3542 |
| vmv.s.x | 010000 vs2=00000 | VX | 8/16/32 | vm=1 only; evstart=0, evl=1 | 2708-2723 / 3612; 3934, 4024 |
| vzext/vsext.vf2 | 010010 vs1=00110/00111 | VV | SEW 16/32 | v0-ovl, partial-overlap rule | 2567-2580 / 3481-3485 |
| vzext/vsext.vf4 | 010010 vs1=00100/00101 | VV | SEW 32 | v0-ovl | 2582-2590 / 3486-3490 |
| vmsbf, vmsif, vmsof | 010100 vs1=00001/00011/00010 | VV | any (EEW1) | vstart=0, v0-ovl, vd!=vs2 | 2773-2784 / 3551-3556 |
| viota.m | 010100 vs1=10000 | VV | 8/16/32 | vstart=0, v0-ovl, vd!=vs2 | 2786-2803 / 3554 |
| vid.v | 010100 vs1=10001 | VV | 8/16/32 | vs2 must be 0, v0-ovl | 2805-2819 / 3557-3559 |
| vcompress.vm | 010111 | VV | 8/16/32 | vm=1 only, vstart=0, no vd/vs overlap | 2826-2848 / 3563-3566 |
| vmandn, vmand, vmor, vmxor, vmorn, vmnand, vmnor, vmxnor | 011000-011111 | VV | any (EEW1) | vm=1 only | 2664-2681 / 3525-3535 |
| vdivu, vdiv, vremu, vrem | 100000-100011 | VV, VX | 8/16/32 | v0-ovl | 2600-2603 |
| vmulhu, vmul, vmulhsu, vmulh | 100100-100111 | VV, VX | 8/16/32 | v0-ovl | 2596-2599 |
| vmadd, vnmsub, vmacc, vnmsac | 101001, 101011, 101101, 101111 | VV, VX | 8/16/32 | v0-ovl | 2604-2607 |
| vwaddu, vwadd, vwsubu, vwsub | 110000-110011 | VV, VX | SEW 8/16 | v0-ovl, widening overlap rule | 2513-2538 / 3457-3468, 3571-3583 |
| vwaddu.w, vwadd.w, vwsubu.w, vwsub.w | 110100-110111 | VV, VX | SEW 8/16 | v0-ovl | 2542-2561 / 3471-3476, 3586-3589 |
| vwmulu, vwmulsu, vwmul | 111000, 111010, 111011 | VV, VX | SEW 8/16 | v0-ovl | 2517-2519 |
| vwmaccu, vwmacc, vwmaccsu | 111100, 111101, 111111 | VV, VX | SEW 8/16 | v0-ovl | 2520-2522 |
| vwmaccus | 111110 | VX only | SEW 8/16 | v0-ovl | 2648-2660 / 3581 |
| (Zvt) vtmv.v.t, vtzero, vtmv.t.v | 010000 vs2=11111/11110; 010111 | VX | see section 5 | | |

### 3.3 OPFVV / OPFVF (Zve32f; SEW=32 unless noted)

| Mnemonic(s) | funct6 | Forms | SEW | Checks | Lines (EEW / check_special) |
|---|---|---|---|---|---|
| vfadd, vfsub | 000000, 000010 | VV, VF | 32 | v0-ovl | 2894-2895 / 3646-3647, 3745-3746 |
| vfrsub | 100111 | VF only | 32 | v0-ovl | 2896 / 3747 |
| vfmin, vfmax | 000100, 000110 | VV, VF | 32 | v0-ovl | 2908-2909 |
| vfsgnj, vfsgnjn, vfsgnjx | 001000-001010 | VV, VF | 32 | v0-ovl | 2910-2912 |
| vfslide1up, vfslide1down | 001110, 001111 | VF only | 32 | 1up: vd!=vs2 | 2917-2918 / 3764, 3785-3787 |
| vfmv.f.s | 010000 vs1=00000 | VV | 32 | vm=1; ignores vl/vstart | 3036-3045 / 3722-3724 |
| vfmv.s.f | 010000 vs2=00000 | VF | 32 | vm=1; evstart=0, evl=1 | 3036-3045 / 3781-3783 |
| vfcvt.xu.f.v, vfcvt.x.f.v, vfcvt.rtz.xu.f.v, vfcvt.rtz.x.f.v, vfcvt.f.xu.v, vfcvt.f.x.v | 010010 vs1=00000,00001,00110,00111,00010,00011 | VV | 32 | v0-ovl | 2997-3009 / 3694-3701 |
| vfwcvt.f.xu.v, vfwcvt.f.x.v | 010010 vs1=01010, 01011 | VV | **SEW16 only** (int16 -> f32) | widening overlap | 3011-3019 / 3702-3705 |
| vfncvt.xu.f.w, vfncvt.x.f.w, vfncvt.rtz.xu.f.w, vfncvt.rtz.x.f.w | 010010 vs1=10000,10001,10110,10111 | VV | **SEW16 only** (f32 -> int16) | narrowing overlap | 3021-3031 / 3706-3711 |
| vfncvtbf16.f.f.w (Zvfbfmin) | 010010 vs1=11101 | VV | SEW16 | `ZVFBFWMA_ON` | 2977-2985 / 3686-3689 |
| vfwcvtbf16.f.f.v (Zvfbfmin) | 010010 vs1=01101 | VV | SEW16 | `ZVFBFWMA_ON` | 2987-2994 / 3690-3692 |
| vfsqrt.v, vfrsqrt7.v, vfrec7.v, vfclass.v | 010011 vs1=00000,00100,00101,10000 | VV | 32 | v0-ovl | 2930-2944 / 3666-3675 |
| vfmerge.vfm / vfmv.v.f | 010111 | VF only | 32 | vm=0 -> vd!=v0; vm=1 -> vs2=0 | 2964-2972 / 3777-3778 |
| vmfeq, vmfle, vmflt, vmfne | 011000, 011001, 011011, 011100 | VV, VF | 32 (vd EEW1) | partial-overlap | 2947-2961 / 3677-3682, 3768-3775 |
| vmfgt, vmfge | 011101, 011111 | VF only | 32 | | 3772-3773 |
| vfdiv | 100000 | VV, VF | 32 | v0-ovl | 2898 |
| vfrdiv | 100001 | VF only | 32 | | 2899 / 3750 |
| vfmul | 100100 | VV, VF | 32 | | 2897 |
| vfmadd, vfnmadd, vfmsub, vfnmsub, vfmacc, vfnmacc, vfmsac, vfnmsac | 101000-101111 | VV, VF | 32 | v0-ovl | 2900-2907 |
| vfredusum, vfredosum, vfredmin, vfredmax | 000001, 000011, 000101, 000111 | VV | 32 | vstart must be 0 | 2913-2916 / 3715-3720 |
| vfwmaccbf16 (Zvfbfwma) | 111011 | VV, VF | SEW16 | `ZVFBFWMA_ON`; widening overlap | 2881-2893 / 3640-3643, 3739-3742 |
| (Zvt) FP matmul (VTXMMXTVV) | 111100 | VV | see section 5 | | 3048-3072 / 3726-3732 |

All OPF ops require `frm < 5` (ari.sv:4114) else silent NOP (frm=DYN(7) is the CSR value here, so it is also rejected).

### 3.4 Standard Zve32x / Zve32f instructions missing or restricted

- **Zve32x integer**: no standard instruction is missing.  All Zve32x OP-V integer/mask/permute encodings listed in RVV 1.0 chapter 11-16 for SEW<=32 are decoded.  vzext/vsext.vf8 absent (needs SEW64, not in Zve32x).
- **Zve32f FP**: no missing single-width FP32 instruction found.  FP widening/narrowing arithmetic (vfwadd/vfwsub/vfwmul/vfwmacc/... , vfwredusum/osum) and vfwcvt.f.f / vfncvt.f.f / vfncvt.rod / vfwcvt.x[u].f / vfncvt.f.x[u] need FP16 or FP64 sources/results and are correctly absent for Zve32f without Zvfh(min).  The scalar decoder explicitly traps the FP widening funct6 group (chisel/rvv/RvvDecode.scala:95-109).
- **Zvfbfmin**: present only via `ZVFBFWMA_ON` (it shares the Zvfbfwma define).
- **altfmt / Zvfbfa**: `altfmt` is not consulted by any standard FP op; SEW16 FP ops (other than the BF16 converts/wmacc) are rejected, so there is no Zvfbfa support.
- Reserved-but-listed paths that are blocked elsewhere: OPIVV vslidedown (check_special 3285 but no EMUL entry), OPIVV vrsub (EEW list 2281 but not in check_special), OPFVV vfrsub/vfrdiv/vfslide1*/vfmerge/vmfgt/vmfge (EEW list but not in OPFVV check_special).

## 4. Loads and stores (design/rvv_backend_decode_unit_lsu.sv)

Width (`funct3`) accepted: `000` (EEW8), `101` (EEW16), `110` (EEW32) (lsu.sv:94-99); EEW64 rejected (also rejected in scalar, RvvDecode.scala:360-366).  `funct6[2:0]` = `{mew, mop}` (lsu.sv:136-186), so mew=1 is only legal as Zvt tile ld/st.

| Class | mop / umop | Forms | EEW / EMUL | Masking / checks | Lines (decode / EMUL / EEW / special) |
|---|---|---|---|---|---|
| Unit-stride vle/vse (incl. segment vlseg/vsseg nf 2-8) | 00 / 00000 | LOAD, STORE | 8/16/32; EMUL=EEW/SEW*LMUL; NF*EMUL<=8; vd+NF*EMUL<=32 | vm=0/1; loads: v0-ovl | 139-145 / 190-1060 / 3100-3116 / 3344-3346 |
| Whole-register vl<nf>re<eew>.v, vs<nf>r.v | 00 / 01000 | LOAD (EEW 8/16/32), STORE (width 000 only) | NF in {1,2,4,8} | vm=1 only; executes with vill=1 (scalar, chisel/scalar/Decode.scala:567-578) | 146-150 / 1063-1090 / 3101 / 3347-3349 |
| Mask vlm.v / vsm.v | 00 / 01011 | LOAD, STORE | EEW1, evl=ceil(vl/8) | vm=1, width=000, nf=0 | 151-155 / 1091-1107 / 3118-3126 / 3350-3352; 3544-3547 |
| Fault-only-first vle<eew>ff (incl. segment) | 00 / 10000 | LOAD only | as unit-stride | vm=0/1, v0-ovl | 156-161 / 190+ / 3102 / 3353-3355 |
| Strided vlse/vsse (incl. segment) | 10 | LOAD, STORE | 8/16/32 | vm=0/1; loads v0-ovl | 170-174 / 1108+ / 3128-3142 / 3359-3361 |
| Indexed unordered/ordered vluxei/vloxei/vsuxei/vsoxei (incl. segment) | 01 / 11 | LOAD, STORE | index EEW 8/16/32 x data SEW 8/16/32 (all 9 combos) | vm=0/1; loads v0-ovl + partial-overlap rules; segment: vd group must not overlap vs2 | 164-178 / 1969-3055 / 3144-3192 / 3363-3395 |
| (Zvt) vtle / vtse | mew=1, mop=00 | LOAD, STORE | see section 5 | | 179-184 / 3058-3080 / 3194-3215 / 3397-3404 |

Unknown umop values (e.g. 01001) fall through `valid_lsu_mop=0` -> silent NOP (scalar does not filter umop).

## 5. Zvt (VME) instructions

Constants (VLEN=128): `TE = VLEN/8 = 16` (inc/rvv_backend_define.svh:206); FrontEnd hard-codes `TILE_EDGE_DIM=16` (RvvFrontEnd.sv:172) independent of VLEN; `NUM_MT = 16` tile registers (define.svh:203); `ZVT_LMUL = 32*TE/VLEN = 4` (define.svh:219); KMAX = 4/2/1 for SEW 8/16/32 (RvvFrontEnd.sv:418-423; backend `check_tk` ari.sv:3249-3256).  VLMAX for every legal Zvt config = 16 (= ETE).

| Op | Encoding as decoded | Requirements in RTL | Status | Lines |
|---|---|---|---|---|
| `msetmtype`, `msetmtypei`, `msettn`, `msettm`, `msettk` | section 2 | | implemented | RvvFrontEnd.sv:282-434 |
| `vtle` (tile load) | LOAD, mew=1, mop=00, width=111, vm=1, rd=0, inst[31:29]=tile EEW {000:8,001:16,010:32}; rs1=base, rs2=TSS stride | mtwiden!=0 (scalar trap + backend), vm=1, evl=min(vl,TE)!=0, vstart<evl; EEW from inst[31:29], independent of SEW; no tile-index alignment check | implemented (zvt_ctrl `isLsu2Vme`) | lsu.sv:179-184, 3058-3080, 3194-3215, 3397-3404, 3550-3553; chisel/rvv/RvvDecode.scala:215-217, 369-377 |
| `vtse` (tile store) | STORE, same fields | same | implemented (`isVme2Lsu`) | same |
| `vtmv.v.t` (tile -> vector) | OPMVX, funct6 010000, vs2=11111, vm=1 | mtwiden!=0 (FrontEnd trap); EEW_mt=EEW_vd=SEW; LMUL must equal the mtwiden-derived LMUL: SEW8 & LMUL<=1, SEW16 & LMUL2, SEW32 & LMUL4; **no tile-index alignment check** | implemented (`isMv2Rvv`) | ari.sv:1570-1600, 2725-2745, 3614; RvvFrontEnd.sv:665 |
| `vtmv.t.v` (vector -> tile) | OPMVX, funct6 010111, vm=1, rd field=0 | mtwiden!=0; 0<vl<=16; vstart<vl; same LMUL/SEW pairing; EEW_mt=SEW | implemented (`isMv2Vme`) | ari.sv:1645-1672, 2850-2870, 3625-3632; RvvFrontEnd.sv:666 |
| `vtzero` | OPMVX, funct6 010000, vs2=11110, vm=1, rs1=0 | mtwiden!=0; vd[0]=0; vd aligned to EEW_mt; 0<tm<=16; 0<tn=vl<=16; EEW_mt = SEW*TWIDEN ({8,1}->8, {8,2},{16,1}->16, {8,3},{16,2},{32,1}->32); evstart forced 0 | implemented (`isZero`, writes body tm x tn only) | ari.sv:1601-1608, 2746-2762, 3615, 3932; zvt_ctrl.sv:445-520 |
| `vtdiscard` | OPMVX, funct6 010000, vs2=11100, vm=1, rs1=0, rd=0 | scalar: trap if vill or MS=Off, waits for ROB/RVV/LSU to drain (chisel/scalar/Decode.scala:597-607) | **not decoded by RVV backend** -> silent NOP retire | chisel/rvv/RvvDecode.scala:305-312; no match in hdl/verilog/rvv |
| INT8 matmul (Zvti8i32mm) | funct6 111100, OPIVV (000), vm=1 (OP-VE or OP-V) | SEW8, mtwiden=3 (TEW32), lmul_orig=m1, 0<tk<=4, 0<tm<=16, 0<tn<=16, vstart=0, vd[2:1]=0 (acc tile = vd[4:1], multiple of 4); vs1/vs2 at EMUL4 with alignment `vs[2:1]==0`; altfmt = signedness of src1 (`opMod`), vd[0] = signed(INTMUL)/unsigned(UINTMUL) | implemented | ari.sv:573-588, 2481-2505, 3328-3331, 3234-3243; Zvt/zvt_pe_array.sv:270-284 |
| INT16 matmul (Zvti16i32mm) | OPIVV, SEW16, mtwiden=2, LMUL2 | only with `ZVTI16I32MM_ON` | **rejected** (define never set) | ari.sv:576-577, 2493-2500 |
| FP32 matmul | funct6 111100, OPFVV (001), vm=1 | SEW32, mtwiden=1, altfmt=0, LMUL4, tk==1, tm/tn/vstart/vd as above, frm<5; vs EEW32 alignment `vs[1:0]==0` | implemented | ari.sv:2069-2084, 3061-3067, 3726-3732 |
| BF16 matmul (Zvtbf16fmm) | OPFVV | SEW16, mtwiden=2, altfmt=1, LMUL2, 0<tk<=2; vs EEW16 alignment `vs[2]==0 && vs[0]==0` | implemented iff `ZVTBF16FMM_ON` (on in all repo builds) | ari.sv:2072-2074, 3053-3060; zvt_pe_array.sv:289-291 |
| FP16 matmul (SEW16, altfmt=0) | OPFVV | no case | **rejected** (silent NOP) | ari.sv:3052-3068 |
| OFP8 matmul (SEW8 float) | OPFVV | no case | **rejected** | same |
| INT4 / others | — | — | not present | — |

Matmul arithmetic: integer accumulate in INT32; FP multiply in FP32/BF16(FP16ALT) with FP32 accumulate, rounding mode from `frm` (design/rvv_backend_dispatch.sv:538).  OP-V funct6=111100 OPIVV (reserved in RVV 1.0) aliases the INT8 matmul because OP-V and OP-VE share the compressed `RVV` opcode; OP-V funct6=111100 OPFVV (vfwmacc) is trapped by the scalar float filter first.

## 6. Implementation-defined choices found

| Topic | Choice | Where |
|---|---|---|
| Tail/mask agnostic, vector registers | Retire writes only `BODY_ACTIVE` bytes (`w_strobe`), so tail and inactive elements are always **undisturbed** regardless of vta/vma (undisturbed is a legal agnostic implementation).  `AGNOSTIC_ONE` (fill-ones) path exists only for bypass and is not enabled. | design/rvv_backend_retire.sv:156; design/rvv_backend_dispatch.sv:280-286 |
| ignore_vma / ignore_vta | vadc/vsbc: ignore vma; mask-producing compares, vmadc/vmsbc, mask-logical, vmsbf/sif/sof, vmf*: ignore vma and vta (write whole mask incl. tail); vmerge (vm=0), vfmerge, vfmv.s.f/vfmv.f.s: ignore vma | design/rvv_backend_decode_unit_ari_de2.sv:934-1030 |
| Forced agnostic | `force_vta_agnostic` when vd EEW=1, or vd overlaps a source with different EEW; `force_vma_agnostic` for the overlap case | ari.sv:4145-4154; lsu.sv:3564-3571 |
| Zvt config | mtwiden!=0 forces vta=vma=1 | RvvFrontEnd.sv:297-305, 355-356 |
| Zvt tile tail | tile writes (tile load, vtmv.t.v, vtzero) gated by `bodyTm`/`bodyTn` = not-prestart & not-tail -> tile tail and prestart **undisturbed**.  Matmul: tail is handled by zero-masking the A/B inputs (`vaMask`/`vbMask`), with `// TODO: tail process.` at the top of the PE array, so tail accumulators are recomputed as acc + 0 (bitwise undisturbed for INT; for FP a -0.0 tail accumulator may become +0.0 — not verified) | Zvt/zvt_ctrl.sv:193-209, 320-377, 460-520; Zvt/zvt_pe_array.sv:5, 81-130 |
| vstart, general | vstart applies only to the first instruction of an issue bundle; every subsequent instruction sees 0; config state vstart reset to 0 after any accepted instruction | RvvFrontEnd.sv:185-197, 634-636, 688 |
| vstart != 0, must-be-zero ops | Scalar traps (illegal) for: vred*, vwredsum[u], vcpop, vfirst, vmsbf/sof/sif, viota, vcompress, vfred* | chisel/rvv/RvvDecode.scala:124-166 |
| vstart != 0, matmul | Backend requires vstart==0 (comment cites Zvt §12.1.1.8 "traps") but the scalar list does not include matmul, so it is a **silent NOP, not a trap** | ari.sv:3330, 3728-3731 |
| vstart for vslideup | effective vstart = max(vstart, OFFSET), saturating | ari.sv:3895-3923 |
| vmv.s.x / vfmv.s.f / vtzero | evstart forced 0; vmv.s.x/vfmv.s.f evl=1 | ari.sv:3927-3949, 4021-4041 |
| vl=0 / vstart>=vl | Not rejected by decode (`RVVCHECK_VSTART_VL` undefined) except: tile ld/st (evl!=0 and vstart<evl) and vtmv.t.v (vstart<vl), which become silent NOPs; scalar LSU also NOPs tile ops when vstart>=vl | ari.sv:3627-3631, 3807-3809; lsu.sv:3397-3404; chisel/scalar/Lsu.scala:2047-2048 |
| Fault-only-first | LSU returns `ff_tail_index`; ROB re-marks bytes past it as TAIL (not written).  vl trimming is done on the scalar side (not in this RTL) | design/rvv_backend_rob.sv:287-325, 365; inc/rvv_backend.svh `TRAP_LSU_FF` |
| Misaligned register group / illegal overlap | Silent NOP retire (no trap) | ari.sv:3799-3884; decode.sv:59-86 |
| Reserved encodings | Silent NOP retire unless filtered by scalar or FrontEnd | section 1 |
| Reserved frm | `frm>=5` -> silent NOP for all OPF incl. FP matmul | ari.sv:4114 |
| vill | Reset: vill=1, vl=0, SEW8/m1 (RVV §3.11).  On illegal vtype: vl=0, vtype=0, mtype=0.  RVV arith traps in FrontEnd; non-whole-reg loads/stores trap in scalar; whole-reg ld/st and vmv<nr>r execute.  Scalar stalls all RVV instructions while vill=1 until the ROB drains | RvvFrontEnd.sv:504-518, 606-630, 648-661; chisel/scalar/Decode.scala:563-627 |
| vsetvli rd=x0,rs1=x0 | Keeps vl, recomputes vl=min(vl, new VLMAX) (no "reserved if VLMAX changes" detection) | RvvFrontEnd.sv:216-221 |
| AVL > VLMAX | vl = VLMAX | RvvFrontEnd.sv:519-522 |
| vtype[8] (altfmt) | Captured; altfmt=1 legal for SEW8/16, vill for SEW>=32.  Only used by Zvt matmul (INT8: src1 signedness; SEW16: selects BF16) | RvvFrontEnd.sv:234, 250, 277, 474-478 |
| SEW*TWIDEN > ELEN | vill | RvvFrontEnd.sv:479-488 |
| msetmtype reserved rs1 bits | [31:24],[9:8],[4:2] -> vill only when mtwiden!=0; msetmtypei has no reserved-bit check | RvvFrontEnd.sv:291-296, 343-371 |
| msetmtypei | resets tk=tm=0 (matmul then NOPs until msettk/msettm) | RvvFrontEnd.sv:349-350 |
| TE / ETE | 16 (FrontEnd constant) / `VLEN/8` in backend — consistent only for VLEN=128 | RvvFrontEnd.sv:172; define.svh:206 |
| KMAX | SEW8:4, SEW16:2, SEW32:1; msettk clamps, tk=0 allowed but matmul then NOPs | RvvFrontEnd.sv:416-430; ari.sv:3249-3256 |
| mtype packing | tk at [7:5] (3 bits) vs spec [6:5] | RvvFrontEnd.sv:722; chisel/rvv/RvvCore.scala:661-664 |
| Zvt misaligned exception kind | No address-misalignment logic for tile ld/st in the RVV RTL (no `misalign` anywhere in hdl/verilog/rvv); any such fault would come from the scalar LSU (chisel/scalar/Lsu.scala), not examined | — |
| Zvt operand register alignment | matmul vs1/vs2: EEW8 `vs[2:1]==0`, EEW16 `vs[2]==0&&vs[0]==0`, EEW32 `vs[1:0]==0`; acc tile `vd[1]==0` (EEW16) / `vd[2:1]==0` (EEW32); vtzero additionally `vd[0]==0` | ari.sv:3220-3244, 3615 |
| REDUCE_LMUL | Internal LMUL shrunk to fit vl (disabled when mtwiden!=0); legality uses original LMUL | RvvFrontEnd.sv:528-601 |

## 7. Spec-citing comments (verbatim)

| file:line | Text |
|---|---|
| design/RvvFrontEnd.sv:215 | `// Set AVL based on encoding (see Section 6.2 of RVV spec)` |
| design/RvvFrontEnd.sv:230 | `// Zvt §12.1.1.4: vset[i]vl[i] instructions write zero to mtype CSR` |
| design/RvvFrontEnd.sv:246 | `// Zvt §12.1.1.4: vset[i]vl[i] instructions write zero to mtype CSR` |
| design/RvvFrontEnd.sv:257 | `// Set AVL based on encoding (see Section 6.2 of RVV spec)` |
| design/RvvFrontEnd.sv:273 | `// Zvt §12.1.1.4: vset[i]vl[i] instructions write zero to mtype CSR` |
| design/RvvFrontEnd.sv:282 | `// VME (Zvt §12.1.1.4) mset* family.` |
| design/RvvFrontEnd.sv:292-293 | `// Zvt §12.1.1.4: When mtwiden != 0, setting any reserved bit of rs1` / `// ([31:24], [9:8], [4:2]) is an unsupported configuration (vill = 1).` |
| design/RvvFrontEnd.sv:297-299 | `// Zvt §12.1.1.4: When mtwiden != 0, vma and vta are set to 1,` / `// and vlmul is derived:` / `// LMUL = min(8/KMAX, 8/TWIDEN, ceil(ETE/EVE)).` |
| design/RvvFrontEnd.sv:376-377 | `// Zvt §12.1.1.5: When mtwiden == 0, msettn sets vl and writes rd` / `// as if by vsetvli/vsetvl (including rs1 == x0 Table 46 semantics).` |
| design/RvvFrontEnd.sv:386-387 | `// Zvt §12.1.1.5: When mtwiden != 0, vl <- min(rs1, LMUL*EVE, ETE)` / `// using x[rs1] directly (x[x0] == 0).` |
| design/RvvFrontEnd.sv:471 | `// Zvt §12.1.1.4: msettn only updates vl; it preserves the existing vtype (including vill).` |
| design/RvvFrontEnd.sv:474-475 | `// Zvt §12.1.1.8: altfmt=1 is supported for SEW8 (Zvti8i32mm) and SEW16` / `// (Zvtbf16fmm), and is illegal for SEW >= SEW32.` |
| design/RvvFrontEnd.sv:479 | `// Zvt §12.1.1.4: vill \|= (SEW * TWIDEN > ELEN). With ELEN=32:` |
| design/RvvFrontEnd.sv:505 | `// If illegal, set to 0. See end of section 6.1 of RVV spec.` |
| design/RvvFrontEnd.sv:513 | `// Zvt §12.1.1.4: if vtype.vill \|\| mtype.mtwiden == 0: mtype = 0` |
| design/RvvFrontEnd.sv:520 | `// One possible valid impl according to 6.3 of RVV spec.` |
| design/RvvFrontEnd.sv:608-609 | `// Per Section 3.11 of RVV spec, the recommended state on reset is` / `// vill is set, with the remain vtype bits and vl being set to 0.` |
| design/RvvFrontEnd.sv:624-625 | `// VME (Zvt) §12.1.1.2 says mtype is implicitly zero when mtwiden==0` / `// ("matrix unit is not configured"). Reset to that state.` |
| design/RvvFrontEnd.sv:649 | `// ignore vtype and execute even when vill is set (RVV 1.0 §16.6).` |
| design/rvv_backend_decode_unit_ari.sv:3728-3730 | `// Per Zvt §12.1.1.8 matrix arith traps on non-zero vstart.` / `// Mirrors the OPIVV arm at line 3147-3151 which already gates on` / `// (csr_vstart=='b0).` (stale line reference; actual OPIVV arm is 3328-3331) |
| design/rvv_backend_decode_unit_ari.sv:3797 | `// Whole-register moves (vmv<nr>r.v) do not read vtype and do not check for vill (RVV 1.0 §16.6).` |
| inc/rvv_backend.svh:18-19 | `// Enum type for SEW. See Table 2 in:` / `https://github.com/riscv/riscv-v-spec/blob/master/v-spec.adoc#341-vector-selected-element-width-vsew20` |
| inc/rvv_backend.svh:28 | `https://github.com/riscv/riscv-v-spec/blob/master/v-spec.adoc#vector-instruction-formats` |
| inc/rvv_backend.svh:76-79 | `altfmt, mtwiden, tm, tk: VME (Zvt) non-tile state. Packed mtype view assembled from {tm, tk, mtwiden} per ?5.1.1.2; widths follow the literal spec bit allocation (tk in [7:5] = 3 bits, mtwiden in [1:0] = 2 bits, tm in [23:10] = 14 bits).` (the `?` is a mangled `§`; note **§5.1.1.2** vs **§12.1.1.2** elsewhere) |
| inc/rvv_backend.svh:104-105 | `// Enum to encode the major opcode of the instruction. See "Section 5. Vector` / `// Instruction Formats" of the RVV 1.0 spec.` |
| chisel/rvv/RvvDecode.scala:168 | `// "Addressing Mode" for loads/store (see Section 7.2 of RVV Spec)` |
| chisel/rvv/RvvDecode.scala:186, 189, 196 | `// v0.4: msetmtype funct7=1000010 (inst[27:25]=010), rd=00000`; `// v0.4: msettn/m/k funct7=1000100 (inst[27:25]=100)`; `// v0.4: msetmtypei has bits[24:22]=100, bits[20:18]=100, bits[15:13]=100, bits[12:10]=000, rd=00000` |
| chisel/rvv/RvvCore.scala:661-664 | `// VME (Zvt) packed mtype CSR view assembled from {tm, tk, mtwiden} per` / `// spec §12.1.1.2. ...` / `// Note: We use 2'd0 spacer before tk (instead of 3'd0) because tk is 3 bits` / `// (occupying 7:5 instead of spec's 6:5) to resolve spec discrepancy.` |
| chisel/rvv/RvvInterface.scala:41 | `// mtwiden} per §12.1.1.2.` |
| chisel/scalar/Decode.scala:567 | `// Whole-register loads/stores (vl<nf>r.v / vs<nf>r.v) ignore vtype and vill (RVV 1.0 §7.2).` |
| chisel/scalar/Lsu.scala:309 | `// Section 7.9 of RVV Spec: "The nf field encodes how many vector ...` |

Spec-revision clues: RVV citations match RVV 1.0 numbering (§3.11 reset, §6.1-6.3 vset, §7.2/§7.9 loads, §16.6 whole-register move).  Zvt citations use a **§12.1.1.x** numbering (12.1.1.2 mtype, 12.1.1.4 mset/vill, 12.1.1.5 msettn, 12.1.1.8 altfmt / vstart traps) plus "Table 46"; the encoding comments say **"v0.4"** (msetmtype funct7=1000010, msettn/m/k funct7=1000100, msetmtypei layout).  One older comment uses **§5.1.1.2** for mtype, suggesting an earlier standalone-document numbering.  The RTL also notes a disagreement with the spec on tk width ([7:5] vs [6:5]).

## 8. Uncertainties

- Whether `rvv_backend_config.svh` (which defines `ZVFBFWMA_ON`, `DISPATCH3`, etc.) is included for a given build target was not traced; Zvfbfmin/Zvfbfwma presence depends on it.
- Instruction semantics (e.g. vtmv.v.t tail handling into vregs, matmul FP tail sign-of-zero, Zvt misaligned-address faults, FF vl update) were not traced into datapaths or the scalar LSU.
- EEW/EMUL tables were read section-by-section; a few deep branches (indexed segment EMUL, lsu.sv 1969-3055) were sampled, not exhaustively verified per NF/EEW/LMUL combination.

<!--
Local Variables:
auto-fill-mode: nil
End:
-->
