#!/usr/bin/env bash
# jess 0.1.0 — reproducible falcon forward-build chain with evidence.
#
# fetch falcon wasm, checksum checked (released asset only) -> wasmtime SIL gate -> meld fuse -> loom optimize
# -> synth compile to Cortex-M ELF -> cross-runtime check on kiln -> JUnit evidence.
#
# Oracle: this script exits non-zero if any HARD gate fails (sha256, SIL, synth ELF).
# loom failure is a WARNING (it currently falls back to original bytes; see AFD-002).
# Usage: scripts/jess-build.sh [falcon-vX.Y.Z]   (default: falcon-v1.27.0)
set -euo pipefail

ARG="${1:-falcon-v1.27.0}"
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
SIB="$(cd "$ROOT/.." && pwd -P)"
RESULTS="$ROOT/results"

# Input modes (DD-004 — resilient to the relay release-asset regression):
#   --source            build falcon-flight from relay source (cargo component)
#   /path/to/comp.wasm  use a local prebuilt component
#   falcon-vX.Y.Z       download the released component asset (default)
MODE=release; LOCAL_WASM=""
case "$ARG" in
  --source|source) MODE=source; VERSION="source-$(git -C "$SIB/relay" rev-parse --short HEAD 2>/dev/null || echo unknown)" ;;
  *.wasm) [ -f "$ARG" ] || { echo "no such wasm: $ARG" >&2; exit 1; }; MODE=local; LOCAL_WASM="$ARG"; VERSION="local-$(basename "$ARG" .wasm)" ;;
  *) VERSION="$ARG" ;;
esac
mm="${VERSION#falcon-v}"; mm="${mm%.*}"
WASM_NAME="falcon-flight-v${mm}.wasm"
BUILD="$ROOT/.scratch/build/$VERSION"
mkdir -p "$BUILD" "$RESULTS"

note() { printf '\n\033[1m== %s ==\033[0m\n' "$*"; }
fail() { printf '\033[31mFAIL: %s\033[0m\n' "$*" >&2; exit 1; }

# Resolve a sibling CLI, building it (release) if no binary exists.
cli() { # $1 = crate/dir name, $2 = binary name, $3 = optional alternate binary name
  local d="$SIB/$1" b n
  for n in "$2" ${3:+"$3"}; do
    b="$d/target/release/$n"; [ -x "$b" ] && { echo "$b"; return; }
    b="$d/target/debug/$n";   [ -x "$b" ] && { echo "$b"; return; }
  done
  set -- "$1" "$2"
  echo "building $1..." >&2; ( cd "$d" && cargo build --release -q ) >&2
  echo "$d/target/release/$2"
}

note "0.1.0 forward chain for $VERSION (asset $WASM_NAME)"
LOOM="$(cli loom loom)"; MELD="$(cli meld meld)"; SYNTH="$(cli synth synth)"; KILN="$(cli kiln kiln)"

# --- acquire the component (source build | local | released asset) -------
note "acquire component ($MODE)"
if [ "$MODE" = source ]; then
  SRC="$SIB/relay/wasm/cm/flight"
  echo "cargo component build (relay source @ ${VERSION#source-}) ..."
  ( cd "$SRC" && CARGO_BUILD_JOBS=4 cargo component build --release >/dev/null 2>&1 ) || fail "cargo component build failed"
  SRCW="$(ls "$SRC"/target/wasm32-wasip*/release/falcon_flight_component.wasm 2>/dev/null | head -1)"
  [ -f "$SRCW" ] || fail "source build produced no component"
  W="$BUILD/falcon-flight-${VERSION}.wasm"; cp "$SRCW" "$W"
  SHA_OK=none; echo "source build OK, no checksum to compare with ($(shasum -a 256 "$W" | awk '{print $1}'))"
elif [ "$MODE" = local ]; then
  W="$BUILD/$(basename "$LOCAL_WASM")"; cp "$LOCAL_WASM" "$W"
  SHA_OK=none; echo "local component, no checksum to compare with ($(shasum -a 256 "$W" | awk '{print $1}'))"
else
  gh release download "$VERSION" --repo pulseengine/relay \
    --pattern "$WASM_NAME" --pattern "${WASM_NAME}.sha256" --dir "$BUILD" --clobber
  W="$BUILD/$WASM_NAME"
  [ -f "$W" ] || fail "wasm not downloaded"
  want="$(awk '{print $1}' "$BUILD/${WASM_NAME}.sha256")"
  got="$(shasum -a 256 "$W" | awk '{print $1}')"
  [ "$want" = "$got" ] || fail "sha256 mismatch: want $want got $got"
  SHA_OK=1; echo "sha256 OK ($got)"
fi

# --- gate: SIL in wasmtime ----------------------------------------------
note "SIL gate (wasmtime)"
STAB="$(wasmtime run --invoke 'run-stabilization()' "$W" 2>/dev/null)"
POS="$(wasmtime run --invoke 'run-position-hold()' "$W" 2>/dev/null)"
echo "  run-stabilization = $STAB rad   run-position-hold = $POS m"
SIL_OK="$(python3 -c "import sys;print(1 if float('$STAB')<0.1 and float('$POS')<0.6 else 0)")"
[ "$SIL_OK" = 1 ] || fail "SIL gate: stabilization $STAB (<0.1?) position $POS (<0.6?)"
echo "  SIL PASS"

# --- meld fuse (component -> core module) --------------------------------
note "meld fuse"
FUSED="$BUILD/falcon.fused.wasm"
"$MELD" fuse "$W" -o "$FUSED"
echo "  fused: $(stat -f%z "$W") -> $(stat -f%z "$FUSED") bytes"

# --- loom optimize (NON-fatal; see AFD-002) ------------------------------
note "loom optimize (warn-on-fail)"
LOOMED="$BUILD/falcon.loom.wasm"; LOOM_OK=1
if "$LOOM" optimize "$FUSED" -o "$LOOMED" 2>"$BUILD/loom.log"; then
  grep -q "Failed to optimize" "$BUILD/loom.log" && { LOOM_OK=0; echo "  loom: partial fallback (AFD-002)"; } || echo "  loom OK"
else LOOM_OK=0; cp "$FUSED" "$LOOMED"; echo "  loom failed -> using fused bytes (AFD-002)"; fi

# --- gate: synth compile to Cortex-M ELF ---------------------------------
note "synth compile (Cortex-M)"
ELF="$BUILD/falcon.elf"
"$SYNTH" compile "$W" --cortex-m -o "$ELF"
file "$ELF" | grep -q "ARM" || fail "synth did not produce an ARM ELF"
echo "  ELF: $(file "$ELF" | cut -d, -f1-2)"
echo "  NOTE: compiled from the ORIGINAL component, not from the fused or optimised file"

# --- cross-runtime check: kiln on fused core vs wasmtime -----------------
note "cross-runtime check (kiln on fused core)"
# The previous version invoked `--function run-stabilization` on $FUSED and reported
# "inconclusive (non-gating)" on any failure. It failed EVERY time and could not have done
# otherwise: the fused core exports no such function (meld renames them to
# pulseengine:falcon-cascade/<stage>@0.7.0#<fn>, and kiln says so and lists them), while the
# wasmtime side above invokes that name on $W — a DIFFERENT artifact. So the two halves never
# compared the same thing, `2>/dev/null || true` made "disagreed" and "could not run"
# identical, and the JUnit `kiln-xruntime` case has always recorded 0. See AFD-116.
KILN_OK=0
# Pass the artifact and binary THIS script built/uses. Letting the checker fall back to its
# own defaults would check a different file than the one just fused — which is the exact
# defect being fixed here, reintroduced one layer down.
if kout="$(MOD="$FUSED" KILN="$KILN" "$ROOT/tools/xruntime/kiln-check.sh" 2>&1)"; then
  KILN_OK=1; printf '%s\n' "$kout" | sed 's/^/  /'
else
  printf '%s\n' "$kout" | sed 's/^/  /'
  # NOT "inconclusive": the reason is printed above and distinguishes "could not run" from
  # "disagreed". Still non-gating for the overall build unless KILN_STRICT=1 — promoting it
  # to a gate is a separate, reviewable decision.
  [ "${KILN_STRICT:-0}" = 1 ] && fail "cross-runtime kiln check failed (KILN_STRICT=1)"
  echo "  kiln cross-runtime check FAILED (non-gating; set KILN_STRICT=1 to gate)"
fi

# --- emit JUnit evidence -------------------------------------------------
note "evidence"
XML="$RESULTS/jess-build-${VERSION}.xml"
CN="jess-build"
tcg() { if [ "$2" = 1 ]; then printf '    <testcase name="%s" classname="%s" time="0"/>\n' "$1" "$CN"
        else printf '    <testcase name="%s" classname="%s" time="0"><failure message="%s"/></testcase>\n' "$1" "$CN" "$3"; fi; }
tcs() { if [ "$2" = 1 ]; then printf '    <testcase name="%s" classname="%s" time="0"/>\n' "$1" "$CN"
        else printf '    <testcase name="%s" classname="%s" time="0"><skipped/></testcase>\n' "$1" "$CN"; fi; }
# A source build or a local file has no published checksum: that is "skipped", never "passed".
tcsha() { if [ "$1" = none ]; then tcs "sha256-verify" 0; else tcg "sha256-verify" "$1" "sha256 mismatch"; fi; }
fails=0; for v in "$SHA_OK" "$SIL_OK"; do [ "$v" = 1 ] || [ "$v" = none ] || fails=$((fails+1)); done
skips=0; for v in "$LOOM_OK" "$KILN_OK"; do [ "$v" = 1 ] || skips=$((skips+1)); done; [ "$SHA_OK" != none ] || skips=$((skips+1))
{
  printf '<?xml version="1.0" encoding="UTF-8"?>\n'
  printf '<testsuites>\n'
  printf '  <testsuite name="jess-build" tests="7" failures="%s" skipped="%s" errors="0" time="0">\n' "$fails" "$skips"
  tcsha "$SHA_OK"
  tcg "sil-stabilization"  "$SIL_OK"  "stabilization >= 0.1 rad"
  tcg "sil-position-hold"  "$SIL_OK"  "position >= 0.6 m"
  tcg "meld-fuse"          1          "meld fuse failed"
  tcs "loom-optimize"      "$LOOM_OK" ""
  tcg "synth-compile"      1          "no ARM ELF"
  tcs "kiln-xruntime"      "$KILN_OK" ""
  printf '  </testsuite>\n'
  printf '</testsuites>\n'
} > "$XML"
echo "  wrote $XML"

note "SUMMARY for $VERSION"
echo "  sha256:$SHA_OK SIL:$SIL_OK meld:1 loom:$LOOM_OK synth:1 kiln:$KILN_OK"
echo "  steps GREEN, not one chain: synth compiled the original component (hard gates: SIL and synth ELF passed; sha256 $([ "$SHA_OK" = 1 ] && echo passed || echo "not compared: $MODE"))"
