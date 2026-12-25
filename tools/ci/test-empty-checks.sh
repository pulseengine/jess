#!/usr/bin/env bash
# "A check that compared nothing must not report passed": one planted case per check, with fake tools.
# No network, build, emulator or board. Usage: test-empty-checks.sh [repo root to test]
set -uo pipefail
R="$(cd "${1:-$(dirname "$0")/../..}" && pwd -P)"; T="$(mktemp -d "${TMPDIR:-/tmp}/empty-checks.XXXXXX")"; n=0; bad=0
# want <name> <refused|passes> <words that must be printed> <command...>
want() { local name="$1" w="$2" words="$3" rc got; shift 3
  "$@" >"$T/out" 2>&1; rc=$?; n=$((n+1)); got=passes; [ "$rc" = 0 ] || got=refused
  if [ "$got" = "$w" ] && grep -qF -- "$words" "$T/out"; then echo "ok    $name ($got)"
  else bad=$((bad+1)); echo "WRONG $name: $got, exit $rc, expected $w with '$words'; last line: $(tail -1 "$T/out" | cut -c1-150)"; fi; }
fake() { cat >"$T/$1"; chmod +x "$T/$1"; }

# --- two fusions compared: a meld that writes nothing, one whose control fails, a good one
echo x >"$T/in.wasm"
fake meld-ok <<'F'
#!/usr/bin/env bash
case "$*" in *--help*) echo --reproducible; exit;; *--version*) echo meld 9; exit;; esac
o=; r=; while [ $# -gt 0 ]; do case "$1" in -o) o="$2"; shift;; --reproducible) r=1;; esac; shift; done
if [ -n "$r" ]; then echo same >"$o"; else echo "$o" >"$o"; fi
F
fake meld-empty <<'F'
#!/usr/bin/env bash
case "$*" in *--help*) echo --reproducible;; *--version*) echo meld 9;; esac
F
sed 's/^o=;/case "$*" in *def2*) exit 1;; esac; o=;/' "$T/meld-ok" | fake meld-nocontrol
repro() { MELD="$T/$1" bash "$R/tools/repro/fuse-repro-oracle.sh" "$T/in.wasm"; }
want "fusion, good tool" passes "REPRO OK" repro meld-ok
want "fusion, tool writes nothing" refused "no output" repro meld-empty
want "fusion, the control fails" refused "no negative control" repro meld-nocontrol

# --- the chain in the emulator: the control image that never ran reads as zeros
mkdir -p "$T/s/invoke"; touch "$T/s/invoke/"{invoke,nc1,nc2}.elf
fake renode <<'F'
#!/usr/bin/env bash
f="$(printf '%s' "$*" | sed -n 's/.*include @\([^ ]*\).*/\1/p' | head -1)"
z() { local i; for ((i=0;i<$1;i++)); do echo 0x00000000; done; }
echo B
if grep -q nc1.elf "$f" && [ -n "${NC1_DEAD:-}" ]; then z 13
else ty=0x3EF1EC81; grep -q nc1.elf "$f" && ty=0x3F214856; grep -q nc2.elf "$f" && ty=0x3F000001
  printf '%s\n' 0x00000010 0x3F800000 $ty 0xBE168816 0x3F000000 0x00000010 0x00000000 0x00000000 0x3EB2AF18 0x3F800000 0x1E55D09E 0x1E55E7C0 0x00000000; fi
echo E
F
chain() { SCRATCH="$T/s" RENODE="$T/renode" NC1_DEAD="$1" bash "$R/hardware/renode/cascade-invoke/run-oracle.sh"; }
want "chain, control image ran" passes "PASS" chain ""
want "chain, control image never ran" refused "NC1 did not reach its end" chain 1

# --- status words of findings
mkdir -p "$T/art"
status() { printf 'a:\n  triage-status: open\n%b' "$1" >"$T/art/f.yaml"; ARTIFACTS="$T/art" bash "$R/tools/rivet/triage-gate.sh"; }
want "status, good" passes "all 2" status '  triage-status: "open"\n'
want "status, two words" refused "OUT-OF-VOCABULARY" status '  triage-status: totally wrong\n'
want "status, empty" refused "OUT-OF-VOCABULARY" status '  triage-status:\n'
want "status, in braces" refused "OUT-OF-VOCABULARY" status 'b: {triage-status: wrong}\n'

# --- data segments
data() { python3 - "$R" "$1" <<'P'
import sys; sys.path.insert(0, sys.argv[1] + "/tools/embedder-init")
import extract_init as e
print("segments", len(e.parse_data("x", '  (data (;0;) (i32.const 8) "ab")\n' + sys.argv[2])))
P
}
want "data, all readable" passes "segments 2" data '  (data $x (;1;) (i32.const 16) "c")
'
want "data, computed offset" refused "1 of 2" data '  (data (;1;) (offset global.get 0 i32.const 4 i32.add) "c")
'
want "data, passive" refused "1 of 2" data '  (data (;1;) "c")
'

# --- the analysis looked at no function (its judging part only; the analyser needs a build)
judge() { { echo 'set -euo pipefail; fail() { echo "GATE FAIL: $*"; exit 1; }; note() { echo "$*"; }; VERDICT="$1"'
  sed -n '/^jqget()/,$p' "$R/tools/scry-gate/run.sh"; } >"$T/judge.sh"; printf '{\n  "functions": %s,\n  "call_edges_unsound_fallback": 0,\n  "diag_unsound_fallback": 0\n}\n' "$1" >"$T/v.json"; bash "$T/judge.sh" "$T/v.json"; }
want "analysis, 175 functions" passes "GATE PASS" judge 175
want "analysis, no function" refused "0 functions" judge 0

# --- the F100's memory, without a disassembler
if command -v arm-none-eabi-readelf >/dev/null && command -v arm-none-eabi-objdump >/dev/null; then
  mkdir -p "$T/bin"; ln -s "$(command -v arm-none-eabi-readelf)" "$T/bin/"; E="$R/hardware/renode/gust-m3/passthrough_mem.elf"
  no_od() { ( objdump() { :; }; PATH="$T/bin:$T/tools"; export PATH; "$BASH" "$R/hardware/renode/gust-m3/check-fits-real-f100.sh" "$E" ) ; }
  mkdir -p "$T/tools"; for c in dirname awk sed grep head cut od tr cat sort python3 xxd; do p="$(command -v $c)" && ln -s "$p" "$T/tools/$c"; done
  want "F100 memory, with disassembler" passes "Result: PASS" bash "$R/hardware/renode/gust-m3/check-fits-real-f100.sh" "$E"
  want "F100 memory, without" refused "CANNOT CHECK" no_od
else echo "SKIP: F100 memory, 2 cases (no arm-none-eabi tools)"; fi

# --- the layout check's own control must call the real reader
mkdir -p "$T/abi"; sed 's/^\( *\)sys.exit(f"CANNOT RUN: field.*/\1continue; (""/' "$R/tools/abi/check-observer-layout.py" >"$T/abi/broken.py"
want "layout, self-test" passes "PASS" python3 "$R/tools/abi/check-observer-layout.py" --self-test
want "layout, self-test with the refusal removed" refused "BAD NC3" python3 "$T/abi/broken.py" --self-test

# --- who may say "disarmed"
want "disarmed, 13 captures" passes "13 of 13" bash "$R/tools/bench/test-preflight-disarmed.sh"

echo "$((n-bad)) of $n cases as expected"; [ "$n" -ge 17 ] && [ "$bad" = 0 ]
