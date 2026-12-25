#!/usr/bin/env bash
# "A check that compared nothing must not report passed", for the local tools: planted cases with fake tools.
# No network, build, emulator or board; nothing from hardware/silicon is run. Usage: test-empty-checks-local.sh [repo root to test]
set -uo pipefail
R="$(cd "${1:-$(dirname "$0")/../..}" && pwd -P)"; T="$(mktemp -d "${TMPDIR:-/tmp}/empty-checks-local.XXXXXX")"; n=0; bad=0
# want <name> <refused|passes> <words that must be printed> <command...>
want() { local name="$1" w="$2" words="$3" rc got; shift 3
  "$@" >"$T/out" 2>&1; rc=$?; n=$((n+1)); got=passes; [ "$rc" = 0 ] || got=refused
  if [ "$got" = "$w" ] && grep -qF -- "$words" "$T/out"; then echo "ok    $name ($got)"
  else bad=$((bad+1)); echo "WRONG $name: $got, exit $rc, expected $w with '$words'; last line: $(tail -1 "$T/out" | cut -c1-150)"; fi; }
mkdir -p "$T/bin" "$T/tmp" "$T/repo"; C="$T/repo"; REAL_MKTEMP="$(command -v mktemp)"; export T REAL_MKTEMP
fake() { cat >"$T/bin/$1"; chmod +x "$T/bin/$1"; }
# Scripts that write next to themselves are run from a copy in $C.
copy() { local f; for f in "$@"; do mkdir -p "$C/$(dirname "$f")"; cp "$R/$f" "$C/$f"; done; }

# --- fake tools. FAIL=<pattern>: the call that matches it crashes and writes nothing.
fake mktemp <<'F'
#!/usr/bin/env bash
exec "$REAL_MKTEMP" -d "$T/tmp/x.XXXXXX"
F
fake meld <<'F'
#!/usr/bin/env bash
me="${0##*/}"; case "$*" in *--version*) echo "$me 9"; exit;; esac
if [ -n "${FAIL:-}" ]; then case "$me $*" in *$FAIL*) echo "thread panicked" >&2; exit 101;; esac; fi
case "$me $*" in
  "wasm-tools print "*) echo '(component (@custom "linking" ""))';;
  "wasm-tools component wit "*) cat "$3"; exit;;
esac
while [ $# -gt 0 ]; do [ "$1" = -o ] && echo made >"$2"; shift; done
[ -z "${SKIPS:-}" ] || [ "$me" != synth ] || { echo "3 of 21 functions were skipped" >&2; exit 1; }
F
for t in loom synth wasm-tools wac cargo cc ld; do cp "$T/bin/meld" "$T/bin/$t"; done
fake arm-none-eabi-nm <<'F'
#!/usr/bin/env bash
[ -z "${NM_DEAD:-}" ] && [ -s "${!#}" ] || exit 1
for s in rate mixer attitude position ekf; do echo "00000000 T pulseengine:falcon-cascade/$s@0.7.0#x"; done
F
fake wasmtime <<'F'
#!/usr/bin/env bash
case "$*" in
  *run-stabilization*) echo 0.0234;; *run-position-hold*) echo 0.1317;; *gust_mix*) echo 1500;;
  *"run-loop(1,"*) echo $((43974 * 65536 + 1));; *full_tick.wasm*) echo $((8 + 1024));; *full_const.wasm*) echo 0;;
  *"run()"*) echo $((63 + 5 * 256 + 4194304));;
  *remix.wasm*) [ -z "${REMIX_DEAD:-}" ] || exit 1; echo 12345;;
  *pt.wasm*) shift 4; a=("$@"); echo "${a[${a[4]}]}";;
esac
F
fake file <<'F'
#!/usr/bin/env bash
echo "$1: ELF 32-bit LSB, ARM"
F
fake sleep </dev/null
fake objdump <<'F'
#!/usr/bin/env bash
[ -z "${OD_DEAD:-}" ] || exit 1
printf '   0:\t2800\tcmp\tr0, #0\n   2:\td0fd\tbeq.n\t0 <f>\n'
F
# Answers what the .resc file asks: words from memory, the paint, the counters.
fake renode <<'F'
#!/usr/bin/env bash
f="$(printf '%s' "$*" | sed -n 's/.*include @\([^ ]*\).*/\1/p' | head -1)"
awk -v tx="${TX:-0x3F800000}" -v dead="${PROBES_DEAD:-}" '
  /^echo/ { gsub(/"/, "", $2); print $2 }
  /^sysbus ReadDoubleWord/ { if (dead) next
    v = "0xDEADBEEF"; a = $3
    if (a == "0x20011114") v = "0x1E55D09E"; if (a == "0x20011004") v = tx; if (a == "0x20011008") v = "0x3EF1EC81"
    if (a == "0x2001100C") v = "0xBE168816"; if (a == "0x20011010") v = "0x3F000000"; print v }
  /^sysbus ReadBytes/ { s = "["; for (i = 0; i < $4 / 4; i++) s = s "0xEF, 0xBE, 0xAD, 0xDE, "; print s "]" }
  /^cpu ExecutedInstructions/ { print "0x0000000000034000" }
  /^cpu PC/ { print "0x16c" }' "$f"
F
fake qemu <<'F'
#!/usr/bin/env bash
case "$*" in *"-machine help"*) echo "mps2-an500  ARM MPS2"; exit;; esac
cat >/dev/null
for ((i = 0; i < 31; i++)); do w=00000010; [ $i = 30 ] && w=1e55e4f0; printf '200114%02x: 0x%s\n' $((i * 4)) $w; done
F
export PATH="$T/bin:$PATH"
mkdir -p "$C/tools/deps"; printf '#!/bin/sh\nexit 0\n' >"$C/tools/deps/check.sh"; chmod +x "$C/tools/deps/check.sh"
for f in a gale rate mixer attitude position iekf; do echo x >"$T/$f.wasm"; done

# --- 17: five stages through every memory strategy; an old addr.o is there
copy tools/fusion-matrix/run.sh
matrix() { env FAIL="$1" OUT="$T/fusion" MELD="$T/bin/meld" LOOM="$T/bin/loom" SYNTH="$T/bin/synth" RATE="$T/rate.wasm" MIXER="$T/mixer.wasm" \
  ATT="$T/attitude.wasm" POS="$T/position.wasm" IEKF="$T/iekf.wasm" bash "$C/tools/fusion-matrix/run.sh"; }
want "17 fusion matrix, good tools" passes "PASS" matrix ""
want "17 fusion matrix, meld refuses, old output" refused "did not produce an image" matrix "meld fuse"
matrix "" >/dev/null 2>&1
want "17 fusion matrix, synth fails, old output" refused "got 0" matrix "synth compile"

# --- 18: composed images; a good run comes first, so old outputs are there
copy tools/flight-loop/run.sh tools/flight-loop/loop1.wac tools/flight-loop/loop2.wac tools/timer-probe/run.sh tools/timer-probe/probe.wac tools/timer-probe/hal.wac
mkdir -p "$C"/app/{flight-loop,gust-hal-tick,gust-hal-stub,timer-probe}; rel=target/wasm32-unknown-unknown/release
mkdir -p "$C/app/gust-hal-tick/$rel"; echo x >"$C/app/gust-hal-tick/$rel/jess_gust_hal_tick.wasm"
loop() { env FAIL="$2" OUT="$T/$1" NANO="$T/gale.wasm" RATE="$T/rate.wasm" MIXER="$T/mixer.wasm" bash "$C/tools/$1/run.sh"; }
want "18 flight loop, good tools" passes "PASS" loop flight-loop ""
want "18 flight loop, component new fails" refused "FAIL: component new" loop flight-loop "component new"
want "18 flight loop, first wac fails" refused "FAIL: compose" loop flight-loop loop1.wac
want "18 timer probe, good tools" passes "PASS" loop timer-probe ""
want "18 timer probe, component new fails" refused "FAIL: component new" loop timer-probe "component new"
want "18 timer probe, first wac fails" refused "FAIL: compose" loop timer-probe probe.wac

# --- 19: the re-mix that must diverge never ran
gust() { env REMIX_DEAD="$1" bash "$R/tools/gust/passthrough-oracle.sh"; }
want "19 pass-through, re-mix ran" passes "184/184" gust ""
want "19 pass-through, re-mix never ran" refused "CANNOT RUN" gust 1

# --- 20: consumable
printf '\0asm\015\0\001\0 __heap_base' >"$T/comp.wasm"
consumable() { env FAIL="$1" bash "$R/tools/publish-gate/check-consumable.sh" ${2:+"$2"}; }
want "20 consumable, good file" passes "CONSUMABLE" consumable "" "$T/comp.wasm"
want "20 consumable, no file given" refused "CANNOT CHECK" consumable ""
want "20 consumable, print fails" refused "CANNOT CHECK" consumable "wasm-tools print" "$T/comp.wasm"

# --- 21, 22: interface files of several components
printf 'package a:b@1.0.0 {\n  interface types {\n    record r {\n      x: f32,\n    }\n  }\n}\n' >"$T/w1"; echo 'package other:x@1.0.0 {' >"$T/w2"
merge() { python3 "$R/tools/wit/merge_component_wit.py" --package a:b@1.0.0 --out "$T/merged.wit" "$@"; }
want "21 merge, both carry it" passes "merged 2 component(s)" merge "$T/w1" "$T/w1"
want "21 merge, none carries it" refused "CANNOT MERGE" merge "$T/w2" "$T/w2"
python3 - "$R/tools/wit/merge_component_wit.py" "$T/merge-broken.py" <<'P'
import sys
a, hit, b = open(sys.argv[1], encoding="utf-8").read().rpartition("if norm(prev) != norm(body):")
assert hit
open(sys.argv[2], "w", encoding="utf-8").write(a + "if False:" + b)
P
want "22 merge, self-test" passes "PASS" python3 "$R/tools/wit/merge_component_wit.py" --self-test
want "22 merge, self-test with the real put broken" refused "FAILED" python3 "$T/merge-broken.py" --self-test

# --- 23: "both sides" with one side given (the wasmtime package is a stand-in that returns zeros)
mkdir -p "$T/py"; cat >"$T/py/wasmtime.py" <<'P'
class Store: engine = None
class Module: from_file = staticmethod(lambda engine, path: None)
class Mem: read = staticmethod(lambda store, a, b: bytes(b - a))
class Exports(dict): _extern_map = {"x:y/ekf@0.10.0#estimate": 0}
class Instance:
    def __init__(self, *a): pass
    def exports(self, store): return Exports({"memory": Mem, "x:y/ekf@0.10.0#estimate": lambda store, *imu: 0})
P
grav() { env PYTHONPATH="$T/py" python3 "$R/tools/cascade-differential/gravity-residual.py" --ticks 2 --arm-words "00000000 00000000" "$@"; }
want "23 gravity, both sides" passes "Both sides cancel" grav --module x
want "23 gravity, one side" refused "CANNOT DETERMINE" grav

# --- 24: the second emulator, and a capture that isn't there
echo x >"$T/ekf.elf"; { for ((i = 0; i < 30; i++)); do echo 00000010; done; echo 1e55e4f0; } >"$T/words"
emu() { env QEMU="$T/bin/qemu" E="$T/ekf.elf" SETTLE=0 RENODE_WORDS="$1" bash "$R/hardware/qemu/run-ekf-qemu.sh"; }
want "24 two emulators, capture given" passes "did NOT compare with wasmtime" emu "$T/words"
want "24 two emulators, wrong file name" refused "CANNOT COMPARE" emu "$T/wrods"

# --- 25: a memory trace without loads
trace() { { echo "0 00000240 20011400 4 W 0"; echo "1 1000 2000a000 4 W aaa"; echo "2 00000240 20011400 4 W 0"; echo "3 1000 2000a000 4 W bbb"
  [ -z "$1" ] || echo "4 2000 2000a000 4 R bbb"; echo "5 3000 20011478 4 W 1e55e4f0"; echo "# trailer seen=6"; } >"$T/trace"
  python3 "$R/hardware/qemu/memtrace/analyse.py" "$T/trace" --ticks 2 --marker-pc 00000240; }
want "25 trace, with a load" passes "NONE FOUND" trace 1
want "25 trace, no load" refused "CANNOT DETERMINE" trace ""

# --- 26: attitude from a capture that has none
python3 - "$T/hb" "$R/tools/bench" <<'P'
import sys; sys.path.insert(0, sys.argv[2]); sys.dont_write_bytecode = True
import mav_bench as mb
p = bytes([0, 0, 0, 0, 2, 12, 0x1D, 4, 3]); h = bytes([9, 0, 0, 0, 1, 1, 0, 0, 0]); c = mb._crc16_x25(h + p + bytes([50]))
open(sys.argv[1], "wb").write((b"\xfd" + h + p + bytes([c & 255, c >> 8])) * 3 + bytes(32))
P
want "26 attitude, real sample" passes "roll=" python3 "$R/tools/bench/mav_bench.py" attitude "$R/repro/pixhawk-bench/mavlink-sample.bin"
want "26 attitude, heartbeats only" refused "no CRC-valid ATTITUDE" python3 "$R/tools/bench/mav_bench.py" attitude "$T/hb"

# --- 28, 29: stack measurements in the emulator
copy hardware/renode/cascade-invoke/measure-stack.sh hardware/renode/cascade-invoke/highwater.resc
copy hardware/renode/stack-highwater/run-oracle.sh hardware/renode/stack-highwater/probe-regions.resc
mkdir -p "$C/.scratch/invoke" "$C/hardware/renode/cascade-m7"; touch "$C/.scratch/invoke/invoke.elf" "$C/hardware/renode/cascade-m7/falcon-cascade-m7.elf"
stack() { env RENODE="$T/bin/renode" TX="$1" bash "$C/hardware/renode/cascade-invoke/measure-stack.sh"; }
want "28 stack use, right torque" passes "ZERO words touched" stack 0x3F800000
want "28 stack use, wrong torque" refused "torque is not the reference" stack 0x3F000000
regions() { env RENODE="$T/bin/renode" PROBES_DEAD="$1" bash "$C/hardware/renode/stack-highwater/run-oracle.sh"; }
want "29 stack regions, probes read" passes "NEITHER region" regions ""
want "29 stack regions, no probe value" refused "CANNOT CHECK" regions 1

# --- 30: three cores, one of them never read (the judging part only; the rest needs the network)
{ echo 'M7="$1"; HB=0x000A2C29; MU_RR=0x0000BEEF'; sed -n '/^ok=1$/,$p' "$R/hardware/renode/vehicle/run-vehicle-multinode.sh"; } >"$T/cores.sh"
want "30 three cores, says the F100 was not read" passes "its output was not read" bash "$T/cores.sh" "JESS-RT1176 boot OK"
want "30 three cores, no M7 banner" refused "M7 banner missing" bash "$T/cores.sh" ""

# --- 31: undefined symbols, counted by a tool that fails
copy hardware/renode/tcb-link/build.sh; touch "$C/hardware/renode/tcb-link/"{seam.wat,tcb.S,link.ld}
link() { env NM_DEAD="$1" SYNTH="$T/bin/synth" CC="$T/bin/cc" LD="$T/bin/ld" NM="$T/bin/arm-none-eabi-nm" WASM_TOOLS="$T/bin/wasm-tools" bash "$C/hardware/renode/tcb-link/build.sh"; }
want "31 link, good tools" passes "LINK OK" link ""
want "31 link, nm fails" refused "CANNOT CHECK" link 1

# --- 32: the vehicle simulation says what it tested
want "32 vehicle, says no handoff was tested" passes "No fault, takeover or handoff was tested" env FALCON="$T/a.wasm" GUST="$T/gale.wasm" bash "$R/sim/vehicle-wasmtime.sh"

# --- 33, 34: only the two judging functions; the board scripts that call them are never run here
judge() { . "$R/tools/bench/silicon-verdict.sh" && "$@" && echo "judged good"; }
want "33 flash, verified" passes "judged good" judge flash_verified 0 "verified 1234 bytes in 0.1s"
want "33 flash, failed" refused "CANNOT CHECK" judge flash_verified 1 "Error: init mode failed (unable to connect to the target)"
want "34 row, equal" passes "BYTE-EXACT OK" judge words_verdict "3f266666 00000000" "3f266666 00000000"
want "34 row, different" refused "MISMATCH" judge words_verdict "deadbeef deadbeef" "3f266666 00000000"
want "34 row, nothing read" refused "NO READING" judge words_verdict "" "3f266666 00000000"

# --- 41: "none skipped" from a compiler that crashed
measure() { env FAIL="$2" SKIPS="$3" OD_DEAD="${4:-}" MELD="$T/bin/meld" LOOM="$T/bin/loom" SYNTH="$T/bin/synth" WASM_TOOLS="$T/bin/wasm-tools" \
  OBJDUMP="$T/bin/objdump" bash "$R/tools/bench/$1" "$T/a.wasm"; }
for s in chain-measure.sh falcon-reloc-spike.sh; do
  want "41 $s, good tools" passes "none" measure $s "" ""
  want "41 $s, synth skips some and exits 1" passes "3 of 21" measure $s "" 1
  want "41 $s, synth crashes" refused "CANNOT MEASURE" measure $s "synth compile" ""
done
want "41 falcon-reloc-spike.sh, no disassembly" refused "CANNOT MEASURE" measure falcon-reloc-spike.sh "" "" 1

echo "$((n-bad)) of $n cases as expected"; [ "$n" -ge 47 ] && [ "$bad" = 0 ]
