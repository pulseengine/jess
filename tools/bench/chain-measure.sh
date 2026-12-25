#!/usr/bin/env bash
# chain-measure.sh — measure the falcon three-binary chain for the MCU targets.
#
# Runs  falcon.wasm -> meld fuse -> loom optimize -> synth compile  for BOTH
# the F100 (cortex-m3, no FPU) and the M7 (cortex-m7dp) targets, and reports:
#   - wasm + code-section size at each chain stage (loom code-size is the
#     F100 flash/SRAM concern; custom/attestation sections are excluded),
#   - synth's skipped-function count broken down by ROOT CAUSE
#     (#369 float / register-exhaustion / AAPCS stack-arg #503),
#   - whether the M3 and M7dp ELFs are byte-identical (the #369 "no FPU" tell).
#
# This is the standing perf/optimization probe for the release-watch loop and the
# gale 1.7x->0.7 (synth#494) parity track. It does NOT gate; it characterizes.
# Findings: AFD-024 (#369), AFD-030 (synth#503), AFD-031 (loom#239).
#
# Usage:
#   tools/bench/chain-measure.sh <falcon.wasm>
# Tools are resolved (override via env):
#   MELD (../meld/target/release/meld), LOOM (../loom/target/release/loom),
#   SYNTH (../synth/target/release/synth), WASM_TOOLS (wasm-tools on PATH).
set -uo pipefail

SRC="${1:?usage: chain-measure.sh <falcon.wasm>}"
MELD="${MELD:-../meld/target/release/meld}"
LOOM="${LOOM:-../loom/target/release/loom}"
SYNTH="${SYNTH:-../synth/target/release/synth}"
WT="${WASM_TOOLS:-wasm-tools}"
OUT="$(mktemp -d)"

# synth exits non-zero when it skips functions and lists them; that is a result. Without that
# list, or from 100 up (a crash), "none skipped" would only mean that nobody counted.
cannot() { echo "CANNOT MEASURE: $* (files: $OUT)" >&2; exit 2; }
synth_ran() { # <exit code> <stderr file> <output>
  [ "$1" = 0 ] && [ -s "$3" ] && return 0
  [ "$1" -lt 100 ] && grep -qE '[0-9]+ of [0-9]+ functions were skipped' "$2" && return 0
  tail -3 "$2" >&2; cannot "synth failed, exit $1, no skip list"
}

codesize() { "$WT" objdump "$1" 2>/dev/null | awk -F'|' '/^  code /{gsub(/[^0-9]/,"",$3); print $3}'; }

echo "## falcon three-binary chain — MCU measurement"
echo "input: $SRC ($(wc -c <"$SRC") bytes)"
echo "tools: meld=$("$MELD" --version 2>/dev/null | head -1 | tr -d '\n'); loom=$("$LOOM" --version 2>&1 | head -1 | tr -d '\n'); synth=$("$SYNTH" --version 2>/dev/null)"
echo

# stage 1+2: meld fuse (--reproducible = byte-stable output, meld#325), loom optimize
"$MELD" fuse "$SRC" -o "$OUT/fused.wasm" --reproducible >/dev/null 2>&1 \
  || "$MELD" fuse "$SRC" -o "$OUT/fused.wasm" >/dev/null 2>&1 \
  || cannot "meld failed"  # second try: meld < v0.38 lacks the flag
"$LOOM" optimize "$OUT/fused.wasm" -o "$OUT/loom.wasm" >/dev/null 2>&1 || cannot "loom failed"

echo "### chain sizes (code section, bytes)"
printf "  %-28s %s\n" "meld-fused"           "$(codesize "$OUT/fused.wasm")"
printf "  %-28s %s\n" "loom-optimized"       "$(codesize "$OUT/loom.wasm")"
echo

# stage 3: synth compile for both MCU targets (bash 3.2: no assoc arrays)
for tgt in cortex-m3 cortex-m7dp; do
  "$SYNTH" compile "$OUT/loom.wasm" -t "$tgt" --cortex-m -o "$OUT/$tgt.elf" >/dev/null 2>"$OUT/$tgt.err"
  synth_ran $? "$OUT/$tgt.err" "$OUT/$tgt.elf"
  echo "### synth -t $tgt"
  skip=$(grep -oE '[0-9]+ of [0-9]+ functions were skipped' "$OUT/$tgt.err" | tail -1)
  echo "  skipped: ${skip:-none}"
  echo "  by root cause:"
  f369=$(grep -c '#369' "$OUT/$tgt.err")
  freg=$(grep -cE 'register exhaustion|spill-slot|callee-saved|i64 register pair' "$OUT/$tgt.err")
  faap=$(grep -cE 'AAPCS stack-argument path|only i32 params' "$OUT/$tgt.err")
  printf "    %-22s %s\n" "#369 float"            "$f369"
  printf "    %-22s %s\n" "register-exhaustion"   "$freg"
  printf "    %-22s %s (synth#503)\n" "AAPCS stack-arg"      "$faap"
  command -v arm-none-eabi-size >/dev/null 2>&1 && arm-none-eabi-size "$OUT/$tgt.elf" 2>/dev/null | sed 's/^/  /'
  echo
done

# stage 3b: the TRUE on-target inventory — falcon's DD-018 path is --relocatable
# (native-pointer-abi + TCB-link), NOT the self-contained --cortex-m above. Since
# synth v0.40.0 the self-contained path correctly DECLINES call_indirect (#275 ->
# --relocatable), so --cortex-m over-reports ~20 dispatch path-artifacts; the
# --relocatable count is falcon's real skip inventory (dispatch lowers here).
"$SYNTH" compile "$OUT/loom.wasm" -t cortex-m7dp --relocatable --native-pointer-abi \
    --shadow-stack-size 4096 -o "$OUT/reloc.o" >/dev/null 2>"$OUT/reloc.err"
synth_ran $? "$OUT/reloc.err" "$OUT/reloc.o"
echo "### synth -t cortex-m7dp --relocatable (DD-018 on-target path — the REAL inventory)"
rskip=$(grep -oE '[0-9]+ of [0-9]+ functions were skipped' "$OUT/reloc.err" | tail -1)
echo "  skipped: ${rskip:-none}"
printf "    %-24s %s\n" "call_indirect dispatch" "$(grep -c 'call_indirect' "$OUT/reloc.err")  (0 = dispatch complete on --relocatable)"
printf "    %-24s %s\n" "f32 (GI-FPU #719)"      "$(grep -cE 'F32Store|F32Abs|F32Copysign|mixed f32|f32 in a function|f32 local' "$OUT/reloc.err")"
printf "    %-24s %s\n" "f64 (GI-FPU phase 2)"   "$(grep -cE 'F64Promote|F64Const|F64Load' "$OUT/reloc.err")"
printf "    %-24s %s\n" "regalloc tail"          "$(grep -cE '#518|#503|register exhaustion|spill-slot' "$OUT/reloc.err")"
echo

# the #369 "FPU never used" tell: M3 == M7dp byte-for-byte
if [ -f "$OUT/cortex-m3.elf" ] && [ -f "$OUT/cortex-m7dp.elf" ]; then
  if cmp -s "$OUT/cortex-m3.elf" "$OUT/cortex-m7dp.elf"; then
    echo "NOTE: cortex-m3 and cortex-m7dp ELFs are BYTE-IDENTICAL — -t profile is"
    echo "      cosmetic for codegen (no soft-float path on M3, no hard-float on M7); see #369."
  else
    echo "NOTE: cortex-m3 and cortex-m7dp ELFs DIFFER — target-aware codegen is live."
  fi
fi
rm -rf "$OUT"
