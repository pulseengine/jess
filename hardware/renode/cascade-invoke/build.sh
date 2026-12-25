#!/usr/bin/env bash
# Build the TEST-PIX-032 cascade-invocation image.
#
# Links a synth --relocatable falcon cascade object with a harness that keeps the two
# embedder promises (AFD-051) and then actually CALLS rate@0.7.0#tick — the thing
# AFD-056 showed the self-contained image never does.
#
# NOTE flags are written out, not held in a variable: zsh does not word-split an
# unquoted variable, which silently produced `-mcpu=cortex-m7 -mfpu=...` as ONE argument
# and four confusing errors.
set -uo pipefail
D="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(cd "$D/../../.." && pwd)"
# SCRATCH is the tree tools/deps/fetch.sh populates and tools/deps/check.sh verifies.
# Overridable so a CLEAN CHECKOUT can build from freshly fetched, digest-verified inputs
# rather than from whatever happens to be in .scratch (AFD-065).
SCRATCH="${SCRATCH:-$ROOT/.scratch}"
OUT="${OUT:-$SCRATCH/invoke}"; mkdir -p "$OUT"
SYNTH="${SYNTH:-$SCRATCH/synthpin/synth}"
PY="${PY:-python3}"
# RELEASE-WATCH overrides. Empty = use the binaries pinned in artifacts.pins. AFD-066 added this for
# synth only, which meant loom and meld could not be release-watched at all without editing
# this file — measured the hard way while testing loom v1.4.1 (AFD-069), where the test had
# to run from a scratch copy of this script.
case "$(uname -s)/$(uname -m)" in
  Darwin/arm64)  HOST_PLATFORM="aarch64-apple-darwin" ;;
  # Intel macOS is not supported (owner decision 2026-11-20): PulseEngine tools ship no
  # x86_64-apple-darwin asset. Refuse here rather than fail later on a missing download.
  Darwin/x86_64) [ -n "${HOST_PLATFORM_OVERRIDE:-}" ] || { echo "FAIL: Intel macOS (x86_64-apple-darwin) is not supported; PulseEngine tools ship no asset for it. Use an Apple-silicon Mac or Linux." >&2; exit 1; }
                 HOST_PLATFORM="unsupported-x86_64-apple-darwin" ;;
  Linux/aarch64) HOST_PLATFORM="aarch64-unknown-linux-gnu" ;;
  Linux/x86_64)  HOST_PLATFORM="x86_64-unknown-linux-gnu" ;;
  *)             HOST_PLATFORM="unknown" ;;
esac
HOST_PLATFORM="${HOST_PLATFORM_OVERRIDE:-$HOST_PLATFORM}"
# REQUIRE_ON_PIN=1 turns an off-pin toolchain from a PRINTED WARNING into a hard failure.
# CI sets it. Without it the CI step named "pinned toolchain, fetched" asserted something no
# check made true: an off-pin build exits 0, so a fetched binary of the wrong version would
# have passed the gate behind a banner nobody reads — the unearned-green class this campaign
# keeps finding. Local release-watch deliberately leaves it unset, because testing a
# CANDIDATE toolchain is exactly what off-pin mode is for.
REQUIRE_ON_PIN="${REQUIRE_ON_PIN:-0}"
# DEFAULT TO THE PINNED BINARY, exactly as SYNTH does one line above. These used to default to
# EMPTY, which sent run_meld/run_loom to `varve run` — so meld and loom were pinned in
# artifacts.pins, fetched by fetch.sh, digest-verified by check.sh, AND THEN NEVER USED. The
# pin was decorative for two of the three transform tools.
# Measured 2026-10-15 while adopting meld 0.62.0: a build with no overrides announced
#   !! OFF-PIN meld : meld 0.53.0  (.../varve/realms/.../bin/meld)
#   !! OFF-PIN loom : loom 1.4.1
# and then FAILED, because the layer's meld 0.53.0 predates `--emit-manifest`. The failure is
# what made it visible; a build whose flags the older tool happened to accept would have
# silently fused with the wrong meld. AFD-135 added the OFF-PIN announcement that surfaced this;
# it did not change which binary runs. This does.
# No varve fallback: the layer carries an older meld than artifacts.pins. A tree without
# fetched pins stops here; a release-watch run names its candidate with MELD= or LOOM=.
MELD="${MELD:-$SCRATCH/meld/meld}"
LOOM="${LOOM:-$SCRATCH/loom/loom}"
run_meld() { "$MELD" "$@"; }
run_loom() { "$LOOM" "$@"; }
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
command -v arm-none-eabi-gcc >/dev/null || fail "arm-none-eabi-gcc not on PATH"
[ -x "$SYNTH" ] || fail "synth not at $SYNTH"
[ -x "$MELD" ] || fail "meld not at $MELD — run tools/deps/fetch.sh, or set MELD="
[ -x "$LOOM" ] || fail "loom not at $LOOM — run tools/deps/fetch.sh, or set LOOM="
# Pass SCRATCH EXPLICITLY. This previously relied on the child inheriting it from the
# environment, so a caller that set SCRATCH as a shell variable rather than exporting it
# would have had its inputs verified against the DEFAULT tree — the same defect AFD-065
# found in fetch.sh, latent here.
#
# RELEASE-WATCH: when SYNTH is overridden away from the pinned binary (testing a candidate
# release), that one pin is set aside EXPLICITLY and the version actually used is printed.
# The input pins — the falcon stages and gale-nano — are still enforced, because a
# toolchain differential is only meaningful if the inputs are identical.
# Judge synth by DIGEST, not by the path string.
#
# This was `[ "$SYNTH" = "$SCRATCH/synthpin/synth" ]`, an ABSOLUTE-path comparison. So
# invoking the GENUINELY PINNED binary by a RELATIVE path — `SYNTH=.scratch/synthpin/synth`,
# exactly what a local run types — took the off-pin branch: the banner announced a CANDIDATE
# differential for an on-pin build, and `REQUIRE_ON_PIN=1` FAILED on the correct binary.
# The adjacent comment for meld/loom already said to judge by digest "otherwise every CI run
# would announce itself as a candidate differential and the banner would stop meaning
# anything"; the synth branch did not follow it. Found by clean-room verification.
synth_on_pin() {
  local d
  [ -x "$SYNTH" ] || return 1
  if   command -v shasum   >/dev/null 2>&1; then d="$(shasum -a 256 "$SYNTH" 2>/dev/null | cut -d" " -f1)"
  elif command -v sha256sum >/dev/null 2>&1; then d="$(sha256sum  "$SYNTH" 2>/dev/null | cut -d" " -f1)"
  else fail "cannot verify synth against its pin: neither shasum nor sha256sum is available"; fi
  [ "${#d}" -eq 64 ] || return 1
  grep -qE "^synthpin/synth[[:space:]]+$d([[:space:]]|\$)" "$ROOT/tools/deps/artifacts.pins"
}
if synth_on_pin; then
  SCRATCH="$SCRATCH" "$ROOT/tools/deps/check.sh" >/dev/null 2>&1 \
    || fail "external artifacts do not match tools/deps/artifacts.pins"
else
  SCRATCH="$SCRATCH" "$ROOT/tools/deps/check.sh" --exclude synthpin/synth >/dev/null 2>&1 \
    || fail "input artifacts do not match tools/deps/artifacts.pins (synth pin excluded)"
  export DEPS_EXCLUDE="synthpin/synth"   # threaded to the sub-oracles' own preflights
  echo "!! OFF-PIN TOOLCHAIN — release-watch mode"
  echo "!!   synth in use : $("$SYNTH" --version 2>&1 | head -1)  ($SYNTH)"
  echo "!!   pinned synth : $(grep '^synthpin/synth' "$ROOT/tools/deps/artifacts.pins" | awk '{print $3}' | sed 's/.*@//;s/!.*//' | head -1)"
  echo "!!   inputs ARE pin-verified; results from this build are a CANDIDATE differential,"
  echo "!!   not a campaign result, until the pin is updated."
  [ "$REQUIRE_ON_PIN" = "1" ] && fail "REQUIRE_ON_PIN is set and synth is off-pin"
fi
# An override is NOT automatically off-pin. CI must supply meld/loom as fetched binaries
# because varve is not available there, and those binaries are byte-identical to what varve
# dispatches locally (verified, and pinned in artifacts.pins). So judge by DIGEST, not by
# "was an override used" — otherwise every CI run would announce itself as a candidate
# differential and the banner would stop meaning anything.
# Judge an override by DIGEST against the pins file. Three traps, all found by clean-room
# verification and all reachable end-to-end before this rewrite:
#   1. An empty digest (binary missing/unreadable) made the BRE collapse to `^meld/meld * `
#      which MATCHES the real pin line — so a nonexistent binary reported ON-PIN.
#   2. The match ignored `platform=`, so a LINUX digest reported ON-PIN on a Darwin host.
#   3. There was no "neither shasum nor sha256sum" refusal, so on a host with no hasher
#      EVERY binary reported ON-PIN — including /bin/ls.
announce_tool() {   # $1 = tool name, $2 = path (never empty since the varve fallback was removed)
  # THE HOLE THIS CLOSES. The first line used to be `[ -n "$2" ] || return 0`, so when MELD or
  # LOOM was UNSET — the default, and what CI and every plain local build do — this announced
  # NOTHING and checked nothing, while run_meld/run_loom silently dispatched `varve run`.
  #
  # MEASURED 2026-10-02, and the numbers are why this matters:
  #     artifacts.pins   meld v0.58.3   loom v1.4.0
  #     varve layer 2026.09.2            meld 0.53.0    loom 1.4.1
  # Five minor versions of meld, unannounced. That is the mixed-toolchain hazard varve exists
  # to prevent, arriving through jess's own fallback — and the same shape as AFD-045, where a
  # defect report cited meld 0.41.3 while 0.52.0 was current because nothing detected drift.
  #
  # IT WAS MASKED, which is the part worth remembering. The installed varve was 0.29.0 and
  # could not parse the realms file at all, so the fallback FAILED LOUDLY and no build ever
  # took it. Upgrading varve to 0.39.0 fixed that failure and thereby turned a loud stop into
  # a silent substitution. A fix that unmasks a worse defect is still a fix, but only if the
  # defect it unmasks is then closed — which is this.
  local tool="$1" path="$2" d line pinplat
  if [ -z "$path" ]; then
    path="$(varve which "$tool" 2>/dev/null | head -1)"
    if [ -z "$path" ] || [ ! -x "$path" ]; then
      echo "!! OFF-PIN $tool : no \$$(printf '%s' "$tool" | tr '[:lower:]' '[:upper:]') override and \`varve which $tool\` resolves nothing"
      [ "$REQUIRE_ON_PIN" = "1" ] && fail "REQUIRE_ON_PIN is set and $tool cannot be resolved"
      return 0
    fi
    echo "   $tool comes from the varve layer (no override): $path"
  fi
  set -- "$tool" "$path"
  if [ ! -x "$2" ]; then
    echo "!! OFF-PIN $1 : $2 is not an executable file"
    [ "$REQUIRE_ON_PIN" = "1" ] && fail "REQUIRE_ON_PIN is set and $1 is not executable"
    return 0
  fi
  if command -v shasum >/dev/null 2>&1; then d="$(shasum -a 256 "$2" 2>/dev/null | cut -d" " -f1)"
  elif command -v sha256sum >/dev/null 2>&1; then d="$(sha256sum "$2" 2>/dev/null | cut -d" " -f1)"
  else fail "cannot verify $1 against its pin: neither shasum nor sha256sum is available"; fi
  # A 64-hex digest or nothing. Never let an empty value reach the matcher.
  case "$d" in [0-9a-f][0-9a-f]*) : ;; *) echo "!! OFF-PIN $1 : could not digest $2"; [ "$REQUIRE_ON_PIN" = "1" ] && fail "REQUIRE_ON_PIN is set and $1 could not be digested"; return 0 ;; esac
  [ "${#d}" -eq 64 ] || { echo "!! OFF-PIN $1 : digest of $2 is not sha256"; [ "$REQUIRE_ON_PIN" = "1" ] && fail "REQUIRE_ON_PIN is set and the digest of $1 is not sha256"; return 0; }
  line="$(grep -E "^$1/$1[[:space:]]+$d([[:space:]]|\$)" "$ROOT/tools/deps/artifacts.pins" 2>/dev/null | head -1)"
  if [ -z "$line" ]; then
    echo "!! OFF-PIN $1 : $("$2" --version 2>&1 | head -1)  ($2)"
    echo "!!   digest $d is not a pinned $1 — CANDIDATE differential"
    [ "$REQUIRE_ON_PIN" = "1" ] && fail "REQUIRE_ON_PIN is set and $1 is off-pin"
    return 0
  fi
  # The line matched, but a pin is per-platform: a linux digest is not ON-PIN on Darwin.
  pinplat=""
  case "$line" in *platform=*) pinplat="${line#*platform=}"; pinplat="${pinplat%% *}" ;; esac
  if [ -n "$pinplat" ] && [ "$pinplat" != "$HOST_PLATFORM" ]; then
    echo "!! OFF-PIN $1 : digest matches the $pinplat pin but this host is $HOST_PLATFORM"
    [ "$REQUIRE_ON_PIN" = "1" ] && fail "REQUIRE_ON_PIN is set and $1 matches a foreign-platform pin"
    return 0
  fi
  echo "   $1 matches its pin ($("$2" --version 2>&1 | head -1)) — ON-PIN"
}
announce_tool meld "$MELD"
announce_tool loom "$LOOM"

echo "== 1. fuse + lower (the object and its init tables come from ONE module) =="
# --reproducible (#325) is NOT optional here. Without it meld derives the attestation id
# from a random UUID and the timestamp from the wall clock, so TWO CONSECUTIVE FUSES OF THE
# SAME INPUTS PRODUCE DIFFERENT ARTIFACTS — measured, not assumed: md5 57a7cefe... then
# 8123737100... on identical inputs. Every rebuild produced a new binary, which makes the
# attestation chain this campaign is built on unfalsifiable: you cannot say a shipped image
# came from these inputs if rebuilding never reproduces it.
#
# What it costs: `component-provenance` records `component-N` placeholders instead of the
# input FILENAMES. The input HASHES are preserved, and those are the real identity —
# tools/deps/artifacts.pins already maps 43982be4...=rate, 076b8a81...=mixer, and so on.
# The discarded names were local .scratch paths, not stable identities.
# What it does NOT cost: code and data are byte-identical either way (verified by diffing
# the module with both metadata sections stripped: 7,949 identical lines).
SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-0}" \
run_meld fuse "$SCRATCH"/falcon/{rate,mixer,attitude,position,iekf}.wasm \
    --memory shared --pack-rebase --reproducible --emit-manifest -o "$OUT/c.wasm" >"$OUT/meld.log" 2>&1 || fail "meld"

# THE GATE. Fuse a second time and require byte-equality. A flag that silently stopped
# applying looks exactly like one that works, and this is the only place that would notice.
if [ -z "${SKIP_REPRO_GATE:-}" ]; then
  SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-0}" \
  run_meld fuse "$SCRATCH"/falcon/{rate,mixer,attitude,position,iekf}.wasm \
      --memory shared --pack-rebase --reproducible --emit-manifest -o "$OUT/c.repro.wasm" >>"$OUT/meld.log" 2>&1 \
    || fail "meld (reproducibility second fuse)"
  cmp -s "$OUT/c.wasm" "$OUT/c.repro.wasm" \
    || fail "the fusion is NOT reproducible: two fuses of identical inputs differ"
  rm -f "$OUT/c.repro.wasm"
  echo "   fusion is byte-reproducible (two fuses of identical inputs agree)"
fi

# Cross-check the ABI the harness ASSUMES against the ABI meld says it EMITTED (meld#400).
# harness.c hardcodes ARGV_WORDS[18] for rate#tick and passes mixer#mix four flattened floats;
# the Canonical ABI passes garbage rather than erroring when either is wrong. This reads BOTH
# sides — the manifest and harness.c — so there is no third copy of the numbers to drift.
# It is the gate that turns the falcon 0.7.0 -> 0.10.0 migration (five stage interfaces
# collapsing to one `controller.step` at ~26 flat params) from a silent garbage-pass into red.
# Plain python3, NOT $PY: this check needs no wasmtime module, and binding it to the venv made
# a missing interpreter look like a failed check. The first run of this gate printed "the
# harness's ABI assumptions disagree with meld's signature manifest" when the real cause was
# "No such file or directory" for the interpreter — "could not run" rendered as "answered no",
# the exact confusion varve#130 recorded for exit 127. The two are separated below.
command -v python3 >/dev/null 2>&1 \
  || fail "python3 not on PATH — the ABI cross-check COULD NOT RUN (this is not a check failure)"
abi_rc=0
python3 "$ROOT/tools/abi/check-manifest.py" "$OUT/c.wasm" \
        "$ROOT/hardware/renode/cascade-invoke/harness.c" || abi_rc=$?
case "$abi_rc" in
  0) : ;;
  1) fail "the harness's ABI assumptions DISAGREE with meld's signature manifest (see above)" ;;
  *) fail "the ABI cross-check could not run (exit $abi_rc) — not a verdict about the ABI" ;;
esac
run_loom optimize "$OUT/c.wasm" -o "$OUT/c.loom.wasm" >"$OUT/loom.log" 2>&1 || fail "loom"
"$SYNTH" compile "$OUT/c.loom.wasm" -t cortex-m7dp --cortex-m --relocatable \
    --embedder-data-init --embedder-global-init -o "$OUT/cascade.o" >"$OUT/synth.log" 2>&1 || fail "synth"

echo "== 2. extract the init tables from THAT SAME module =="
MOD="$OUT/c.loom.wasm" PY="$PY" OUT="$OUT/einit" "$ROOT/tools/embedder-init/run.sh" >"$OUT/einit.log" 2>&1 \
  || { tail -3 "$OUT/einit.log" >&2; fail "embedder-init"; }

echo "== 3. rename the export ('@' begins an ARM comment, so an asm label truncates it) =="
# DERIVE the interface version from the object rather than hardcoding it. These lines read
# `@0.7.0` until falcon v1.139 moved the interface to 0.10.0 — the stage signatures and the
# whole ABI were byte-identical, so the ONLY thing that broke was this string, and it broke as
# "objcopy --redefine-sym did not produce jess_rate_tick" three steps from the cause.
IFACE_VER="$(arm-none-eabi-nm "$OUT/cascade.o" \
  | sed -n 's|.*pulseengine:falcon-cascade/rate@\([0-9][0-9.]*\)#tick.*|\1|p' | head -1)"
[ -n "$IFACE_VER" ] || fail "could not find a 'falcon-cascade/rate@<version>#tick' symbol in
   $OUT/cascade.o — refusing to guess the interface version. Symbols present:
$(arm-none-eabi-nm "$OUT/cascade.o" | grep -o 'pulseengine:[^ ]*' | head -5)"
echo "   falcon interface version $IFACE_VER (derived from the lowered object)"
# Persist it. The oracles print the interface version in their evidence lines, and until now
# they printed a HARDCODED "0.7.0" -- which stayed green and stayed wrong right through the
# 0.10.0 migration. A log line that names a version nothing derived is the drifted-mirror
# hazard in miniature: read it from here, or print nothing.
printf '%s\n' "$IFACE_VER" > "$OUT/iface.ver"
arm-none-eabi-objcopy \
  --redefine-sym "pulseengine:falcon-cascade/rate@$IFACE_VER#tick=jess_rate_tick" \
  --redefine-sym "pulseengine:falcon-cascade/mixer@$IFACE_VER#mix=jess_mixer_mix" \
  --redefine-sym "pulseengine:falcon-cascade/ekf@$IFACE_VER#estimate=jess_ekf_estimate" \
  "$OUT/cascade.o" "$OUT/cascade_named.o" || fail "objcopy"
# ASSERT the rename landed — a silent no-op would leave an unresolved reference and the
# only symptom would be a link error three steps later.
for sym in jess_rate_tick jess_mixer_mix jess_ekf_estimate; do
  arm-none-eabi-nm "$OUT/cascade_named.o" | grep -qE " T $sym\$" \
    || fail "objcopy --redefine-sym did not produce $sym"
done

echo "== 4. compile + link =="
# THE FULL VECTOR TABLE (vectors.inc), asserted on each LINKED image rather than trusted from the
# source: 256 words at 0x0, word 0 = _stack_top, word 1 = _reset|1, and all 254 others =
# jess_default_handler|1; plus the exception-log magic at jess_exc_log. Prints its denominator.
check_vectors() {
  local elf="$1" sym st rs dh n bad i w W
  sym="$(arm-none-eabi-nm "$elf")"
  st="$(printf "%s\n" "$sym" | awk "\$3==\"_stack_top\"{print \$1}")"
  rs="$(printf "%s\n" "$sym" | awk "\$3==\"_reset\"{print \$1}")"
  dh="$(printf "%s\n" "$sym" | awk "\$3==\"jess_default_handler\"{print \$1}")"
  [ -n "$st" ] && [ -n "$rs" ] && [ -n "$dh" ] || fail "$(basename "$elf"): _stack_top, _reset or jess_default_handler missing — no full vector table"
  [ "$(printf "%s\n" "$sym" | awk "\$3==\"jess_vectors\"{print \$1}")" = 00000000 ] || fail "$(basename "$elf"): jess_vectors is not at 0x00000000"
  arm-none-eabi-objcopy -O binary -j .vectors "$elf" "$elf.vec" || fail "$(basename "$elf"): cannot extract .vectors"
  W=( $(od -An -v -tx4 "$elf.vec") ); rm -f "$elf.vec"
  n=${#W[@]}
  [ "$n" -eq 256 ] || fail "$(basename "$elf"): vector table has $n words, not 256"
  [ "$((16#${W[0]}))" -eq "$((16#$st))" ] || fail "$(basename "$elf"): word 0 is 0x${W[0]}, not _stack_top 0x$st"
  [ "$((16#${W[1]}))" -eq "$(( 16#$rs | 1 ))" ] || fail "$(basename "$elf"): word 1 is 0x${W[1]}, not _reset|1"
  bad=0; for ((i=2; i<256; i++)); do [ "$((16#${W[i]}))" -eq "$(( 16#$dh | 1 ))" ] || bad=$((bad+1)); done
  [ "$bad" -eq 0 ] || fail "$(basename "$elf"): $bad of 254 handler words do not point at jess_default_handler|1"
  arm-none-eabi-objcopy -O binary -j .exclog "$elf" "$elf.log" || fail "$(basename "$elf"): cannot extract .exclog"
  w="$(od -An -v -tx4 "$elf.log" | awk "{print \$1; exit}")"; rm -f "$elf.log"
  [ "$w" = 1e55e7c0 ] || fail "$(basename "$elf"): exception-log magic is $w, not 1e55e7c0"
  echo "   $(basename "$elf"): vector table 256 of 256 words checked (SP, reset, 254 x default handler), exception log loaded"
}
arm-none-eabi-gcc -c -mcpu=cortex-m7 -mfpu=fpv5-d16 -mfloat-abi=hard "$D/boot.S"    -o "$OUT/boot.o"    || fail "boot.S"
# -ffixed-r9/-r10/-r11: the synth --relocatable ABI (synth#1131, docs/embedder-abi-relocatable-arm.md)
# RESERVES these three for the embedder — R11 linmem base, R10 linmem size, R9 globals base — and
# anything the object calls out to must PRESERVE them. GCC would otherwise be free to allocate R11
# as a frame pointer inside the C shim, which would hand synth's code a frame pointer where it
# expects the linear-memory base.
#
# Today jess_call_rate happens to compile to a bare `b.w` tail-branch, so nothing is clobbered and
# the harness works. That is luck, not conformance: the moment the shim grows a body (a soak loop,
# a log line) the guarantee evaporates silently and the symptom would be a wrong torque, not a
# build error. Reserving the registers makes it structural.
arm-none-eabi-gcc -c -mcpu=cortex-m7 -mfpu=fpv5-d16 -mfloat-abi=hard -ffreestanding -O2 \
    -ffixed-r9 -ffixed-r10 -ffixed-r11 "$D/harness.c" -o "$OUT/harness.o" || fail "harness.c"
arm-none-eabi-gcc -c -mcpu=cortex-m7 -mfpu=fpv5-d16 -mfloat-abi=hard -ffreestanding -O2 \
    -ffixed-r9 -ffixed-r10 -ffixed-r11 "$OUT/einit/jess_wasm_init.c" -o "$OUT/init.o" || fail "init.c"
LG="$(arm-none-eabi-gcc -mcpu=cortex-m7 -mfpu=fpv5-d16 -mfloat-abi=hard -print-libgcc-file-name)"
arm-none-eabi-ld -T "$D/link.ld" "$OUT/boot.o" "$OUT/harness.o" "$OUT/init.o" "$OUT/cascade_named.o" "$LG" \
    -o "$OUT/invoke.elf" || fail "link"
check_vectors "$OUT/invoke.elf"

left="$(arm-none-eabi-nm "$OUT/invoke.elf" | awk '$1=="U"||$2=="U"{print $NF}' | sort -u)"
[ -z "$left" ] || fail "undefined after link: $left"
# An empty ELF also shows no undefined symbols, so count what survived.
n=$(arm-none-eabi-nm "$OUT/invoke.elf" | grep -cE ' T (jess_rate_tick|jess_mixer_mix|_reset|jess_init|jess_call_chain)$')
[ "$n" -ge 5 ] || fail "expected symbols missing from the image ($n/5)"
# ASSERT the reservation held: no harness object may WRITE r9/r10/r11. Checked on the emitted
# code rather than trusting the flag, because a flag that silently stopped applying would look
# exactly like a flag that is working.
# The listing must exist: an objdump that fails lists no forbidden write either. An object without
# instructions passes only if its section table says so (init.o holds the start values, data only).
listing() {
  local n; n="$(basename "$1")"
  arm-none-eabi-objdump -d "$1" > "$1.dis" && arm-none-eabi-objdump -h "$1" > "$1.sections" || fail "no disassembly of $n"
  grep -qE '^ +[0-9a-f]+:' "$1.dis" && return 0
  # "Idx Name Size ..." and, on the next line, the flags: any section with code and a size above 0?
  awk '/^ +[0-9]+ /{seen++; size=$3} /CODE/ && size !~ /^0+$/{code=1} END{exit !(seen && !code)}' "$1.sections" \
    || fail "no disassembly of $n, although it holds code"
  echo "   $n: no code, only data, so nothing in it can write a register"
}
for o in "$OUT/harness.o" "$OUT/init.o"; do
  listing "$o"
  bad="$(cat "$o.dis" \
    | grep -oE '\b(mov|ldr|add|sub|str)[a-z.]*\s+(r9|sl|r10|fp|r11),' | sort -u)"
  [ -z "$bad" ] || fail "$(basename "$o") WRITES an embedder-reserved register: $bad"
done
echo "   embedder registers r9/r10/r11 not written by any harness object"

echo "   linked: $(stat -f%z "$OUT/invoke.elf" 2>/dev/null || stat -c%s "$OUT/invoke.elf") B, 0 undefined, $n/5 key symbols"

echo "== 4b. build the N-TICK SOAK image (TEST-PIX-033) =="
# A SEPARATE image on purpose: the chain image has already advanced the cascade one tick by
# the time it parks its result, so a soak appended to it would be offset by one against the
# wasmtime reference — the same class of error as AFD-060's double rate#tick.
#
# This is also the case the -ffixed-r9/-r10/-r11 reservation above was added FOR. jess_call_soak
# has a real loop body, so GCC now has genuine register pressure where jess_call_rate had none
# and compiled to a bare tail-branch. The emitted-code assertion below is what turns that from
# luck into a checked property.
arm-none-eabi-gcc -c -mcpu=cortex-m7 -mfpu=fpv5-d16 -mfloat-abi=hard "$D/boot-soak.S" -o "$OUT/boot_soak.o" || fail "boot-soak.S"
arm-none-eabi-ld -T "$D/link.ld" "$OUT/boot_soak.o" "$OUT/harness.o" "$OUT/init.o" "$OUT/cascade_named.o" "$LG" \
    -o "$OUT/soak.elf" || fail "soak link"
check_vectors "$OUT/soak.elf"
left="$(arm-none-eabi-nm "$OUT/soak.elf" | awk '$1=="U"||$2=="U"{print $NF}' | sort -u)"
[ -z "$left" ] || fail "undefined after soak link: $left"
ns=$(arm-none-eabi-nm "$OUT/soak.elf" | grep -cE ' T (jess_rate_tick|jess_mixer_mix|_reset|jess_init|jess_call_soak)$')
[ "$ns" -ge 5 ] || fail "soak image missing expected symbols ($ns/5)"
# Re-assert on the SOAK image specifically. harness.o is shared, but the check is cheap and the
# failure it guards (a frame pointer handed to synth where it expects the linmem base) is silent.
listing "$OUT/harness.o"
bad="$(cat "$OUT/harness.o.dis" \
  | grep -oE '\b(mov|ldr|add|sub|str)[a-z.]*\s+(r9|sl|r10|fp|r11),' | sort -u)"
[ -z "$bad" ] || fail "harness.o (with the soak loop) WRITES an embedder-reserved register: $bad"
# The soak loop must actually be a LOOP. -O2 could in principle unroll or, worse, hoist the call
# out if it were wrongly assumed pure; a straight-line body would silently soak once.
arm-none-eabi-objdump -d "$OUT/soak.elf" --disassemble=jess_call_soak > "$OUT/soak.dis" || fail "no disassembly of jess_call_soak"
# NOTE: there is deliberately NO static "does jess_call_soak contain a backward branch"
# assertion here. Two versions were tried and both were vacuous: the obvious grep is
# satisfied by the forward early-exit -O2 emits, and an address-comparing version is
# satisfied by the INNER 4-word fold loop even when the outer soak loop is gone. The
# evidence that N iterations actually ran is DYNAMIC and lives in the oracle: the image
# writes the loop's own trip count to SOAK_BASE, and the fold over N ticks differs from
# the fold over any other count.
echo "   soak image: $(stat -f%z "$OUT/soak.elf" 2>/dev/null || stat -c%s "$OUT/soak.elf") B, 0 undefined, $ns/5 symbols (that it loops is shown by the oracle's trip count, not here)"

# The soak's own negative control: the same 64-tick run with the data-segment and globals
# init short-circuited (nc2.o). It must complete — sentinel and all — yet fold DIFFERENTLY.
# Built here so the oracle cannot silently skip it. Note this image is linked AFTER nc2.o
# exists, so the ordering in step 5 matters; the assert below catches a reorder.

echo "== 5. build the two negative-control images =="
# A negative control differs in EXACTLY ONE variable, and for a sed-built control that is a
# property of the sed — so check it rather than trust it. Found the hard way (AFD-125): the
# unanchored `s/0xBE19999Au,/.../` below matched TWO lines once the estimator rung added an
# IMU vector whose gy is bit-identical to ARGV_WORDS' wy. sed without /g still substitutes
# once PER LINE, so NC1 silently became a two-variable perturbation. It would still have
# "passed" — the torque moves — for two reasons instead of one.
one_line_edit() {   # <original> <edited> <label>
  local n
  n="$(diff "$1" "$2" | grep -c '^<')"
  [ "$n" -eq 1 ] || fail "$3 changed $n line(s), not exactly 1 — a negative control must differ
   in EXACTLY ONE variable. diff:
$(diff "$1" "$2" | sed 's/^/     /')"
}

# NC1 — perturb wy in the argument vector. The torque MUST move; a stage returning a
# constant would match the reference forever. ANCHORED to the wx/wy/wz line so it cannot
# also hit the estimator rung's IMU vector.
sed '/wx wy wz/s/0xBE19999Au,/0xBE4CCCCDu,/' "$D/harness.c" > "$OUT/nc1.c"
cmp -s "$D/harness.c" "$OUT/nc1.c" && fail "NC1 edit changed nothing — the perturbation did not apply"
one_line_edit "$D/harness.c" "$OUT/nc1.c" "NC1"
arm-none-eabi-gcc -c -mcpu=cortex-m7 -mfpu=fpv5-d16 -mfloat-abi=hard -ffreestanding -O2 -ffixed-r9 -ffixed-r10 -ffixed-r11 "$OUT/nc1.c" -o "$OUT/nc1.o" || fail "nc1 compile"
arm-none-eabi-ld -T "$D/link.ld" "$OUT/boot.o" "$OUT/nc1.o" "$OUT/init.o" "$OUT/cascade_named.o" "$LG" -o "$OUT/nc1.elf" || fail "nc1 link"

# NC2 — keep the argument but SKIP the data-segment and globals init. synth emits
# byte-identical code with or without the --embedder-* flags, so this is the only way to
# show the promises are load-bearing rather than ceremonial.
sed 's/^    for (jess_usize s = 0/    return; for (jess_usize s = 0/' "$D/harness.c" > "$OUT/nc2.c"
cmp -s "$D/harness.c" "$OUT/nc2.c" && fail "NC2 edit changed nothing"
one_line_edit "$D/harness.c" "$OUT/nc2.c" "NC2"
arm-none-eabi-gcc -c -mcpu=cortex-m7 -mfpu=fpv5-d16 -mfloat-abi=hard -ffreestanding -O2 -Wno-unreachable-code -ffixed-r9 -ffixed-r10 -ffixed-r11 "$OUT/nc2.c" -o "$OUT/nc2.o" || fail "nc2 compile"
arm-none-eabi-ld -T "$D/link.ld" "$OUT/boot.o" "$OUT/nc2.o" "$OUT/init.o" "$OUT/cascade_named.o" "$LG" -o "$OUT/nc2.elf" || fail "nc2 link"
echo "   nc1.elf (perturbed input) and nc2.elf (no embedder init) built"

echo "== 5c. build the ESTIMATOR image and its controls (TEST-PIX-036) =="
# Its OWN image, for a reason stronger than the soak's: TEST-PIX-032 carries the only FROZEN
# baseline in this suite (EXP/EXPP in run-oracle.sh, from relay's SIL reference under v1.134.1,
# still bit-exact on v1.139 per AFD-122). Adding a call into that image would advance shared
# instance state and move the one number here that is not recomputed from the module under test.
# EKF_N is overridable (EKF_N=1024 build.sh) and the EFFECTIVE value is RECORDED, not left to
# be re-derived by grepping the source. Same reason `iface.ver` is recorded: a consumer that
# greps boot-ekf.S reads 16 whatever was actually built, which would silently compare an
# N-tick run against an M-tick reference. With no override the assembler sees no --defsym and
# the default inside the .ifndef applies, so the default build's bytes are unchanged.
printf '%s\n' "${EKF_N:-16}" > "$OUT/ekf.n"
arm-none-eabi-gcc -c -mcpu=cortex-m7 -mfpu=fpv5-d16 -mfloat-abi=hard \
  ${EKF_N:+-Wa,--defsym,EKF_N=$EKF_N} "$D/boot-ekf.S" -o "$OUT/boot_ekf.o" || fail "boot-ekf.S"
arm-none-eabi-ld -T "$D/link.ld" "$OUT/boot_ekf.o" "$OUT/harness.o" "$OUT/init.o" "$OUT/cascade_named.o" "$LG" \
    -o "$OUT/ekf.elf" || fail "ekf link"
check_vectors "$OUT/ekf.elf"
left="$(arm-none-eabi-nm "$OUT/ekf.elf" | awk '$1=="U"||$2=="U"{print $NF}' | sort -u)"
[ -z "$left" ] || fail "undefined after ekf link: $left"
ne=$(arm-none-eabi-nm "$OUT/ekf.elf" | grep -cE ' T (jess_ekf_estimate|_reset|jess_init|jess_call_ekf)$')
[ "$ne" -ge 4 ] || fail "ekf image missing expected symbols ($ne/4)"
# The estimator's six arguments are passed FLATTENED, so they travel in VFP registers rather
# than through linear memory. Assert the call site actually loads them into VFP: a build that
# passed them on the stack, or passed a pointer, would be a different ABI wearing the same
# signature. s0-s5 / d0-d2 are where the AAPCS hard-float variant puts six f32.
arm-none-eabi-objdump -d "$OUT/ekf.elf" --disassemble=jess_call_ekf > "$OUT/ekf.dis" 2>/dev/null || true
grep -qE '\bv(ldr|mov)[a-z.]*\s+s[0-9]' "$OUT/ekf.dis" \
  || fail "jess_call_ekf does not move anything into a VFP single register — the six flattened
   f32 are not being passed in VFP, so this would not be the ABI the manifest describes.
   Disassembly is at $OUT/ekf.dis"
echo "   ekf image: $(stat -f%z "$OUT/ekf.elf" 2>/dev/null || stat -c%s "$OUT/ekf.elf") B, 0 undefined, $ne/4 symbols, args in VFP"

# CONTROL A (attributive) — perturb ONE imu scalar, gy, keeping the embedder init entirely.
# ANCHORED to the IMU line so it cannot also hit ARGV_WORDS' wy, whose word is bit-identical.
# Attributive here in a way the composed-app oracle's control is not: all SIX imu scalars were
# measured LIVE in wasmtime (each moves 5-8 of the 14 state fields), whereas that oracle's own
# scope line reports only 4 of its 18 inputs move the fold.
sed '/gy -0.15/s/0xBE19999Au,/0xBDCCCCCDu,/' "$D/harness.c" > "$OUT/ekf_nc1.c"
cmp -s "$D/harness.c" "$OUT/ekf_nc1.c" && fail "ekf NC1 edit changed nothing"
one_line_edit "$D/harness.c" "$OUT/ekf_nc1.c" "ekf-NC1"
arm-none-eabi-gcc -c -mcpu=cortex-m7 -mfpu=fpv5-d16 -mfloat-abi=hard -ffreestanding -O2 \
    -ffixed-r9 -ffixed-r10 -ffixed-r11 "$OUT/ekf_nc1.c" -o "$OUT/ekf_nc1.o" || fail "ekf_nc1 compile"
arm-none-eabi-ld -T "$D/link.ld" "$OUT/boot_ekf.o" "$OUT/ekf_nc1.o" "$OUT/init.o" "$OUT/cascade_named.o" "$LG" \
    -o "$OUT/ekf_nc1.elf" || fail "ekf_nc1 link"
cmp -s "$OUT/ekf.elf" "$OUT/ekf_nc1.elf" && fail "ekf_nc1.elf is byte-identical to ekf.elf — the control is inert"

# CONTROL B (attributive, iteration count) — the baseline with ONE tick fewer: boot-ekf.S
# assembled under --defsym EKF_N=N-1, linked from the same objects. It replaced the init-skipped
# image (ekf_nc2), which does not complete on silicon (AFD-153) and attributed nothing even in
# Renode. The oracle judges this image against wasmtime at N-1 in full (trip word, tick-N state,
# fold), so it must complete AND be right, not merely differ. The object is named boot_ekf.o in
# its own directory so the symbol table carries the same file name as the baseline's; at N=16 the
# loaded bytes then differ from ekf.elf in exactly one byte (the `mov.w r0, #EKF_N` immediate).
NB=$(( ${EKF_N:-16} - 1 ))
[ "$NB" -ge 1 ] || fail "control B needs EKF_N >= 2 (EKF_N=${EKF_N:-16})"
mkdir -p "$OUT/nb"
arm-none-eabi-gcc -c -mcpu=cortex-m7 -mfpu=fpv5-d16 -mfloat-abi=hard \
  -Wa,--defsym,EKF_N=$NB "$D/boot-ekf.S" -o "$OUT/nb/boot_ekf.o" || fail "boot-ekf.S at EKF_N=$NB"
arm-none-eabi-ld -T "$D/link.ld" "$OUT/nb/boot_ekf.o" "$OUT/harness.o" "$OUT/init.o" "$OUT/cascade_named.o" "$LG" \
    -o "$OUT/ekf_n$NB.elf" || fail "ekf_n$NB link"
cmp -s "$OUT/ekf.elf" "$OUT/ekf_n$NB.elf" && fail "ekf_n$NB.elf is byte-identical to ekf.elf — the control is inert"
rm -f "$OUT/ekf_nc2.elf"   # a stale init-skipped image must not be mistaken for a control
echo "   ekf_nc1.elf (perturbed gy) and ekf_n$NB.elf (one tick fewer) linked and both differ"

echo "== 5b. the paint band must be ZERO in the module's own data =="
# harness.c paints [0x400,0x2000) with 0xDEADBEEF to measure the linear-memory high-water
# mark. The comment used to claim that band is "above the static data top". IT IS NOT:
# __data_end is 0x45A1 and one data segment spans [0x290,0x22B1), so the paint overwrites
# ~7 KiB of applied segment data. It is harmless ONLY because those bytes are zero and are
# never read — which is a property of TODAY's module, not a guarantee. Clean-room
# verification found this; assert it so a future module with non-zero static data in that
# band fails here loudly instead of diverging from the reference for a non-lowering reason.
"$PY" - "$OUT/c.loom.wasm" <<'EOP' || fail "paint band overlaps NON-ZERO module data"
import sys
from wasmtime import Store, Module, Instance
LO, HI = 0x400, 0x2000
store = Store(); inst = Instance(store, Module.from_file(store.engine, sys.argv[1]), [])
mem = inst.exports(store)["memory"]
b = mem.read(store, LO, HI)
nz = [i for i, v in enumerate(b) if v]
if nz:
    sys.stderr.write(f"{len(nz)} non-zero byte(s) in [0x{LO:X},0x{HI:X}), first at 0x{LO+nz[0]:X}\n")
    sys.exit(1)
print(f"   [0x{LO:X},0x{HI:X}) is all-zero after instantiation — painting it cannot perturb the run")
EOP

echo "== 6. the SOAK negative controls =="
# CONTROL A (attributive) — PERTURB THE INPUT, keep the embedder init entirely. This is the
# soak-level analogue of nc1 and the one that actually attributes a wrong answer to a wrong
# computation: the result must be PLAUSIBLE-but-wrong, not a collapse to zero.
#
# Clean-room verification showed the init-skipped image alone was NOT evidence about the
# embedder promises: it folds to FNV over 256 ZERO words, and an image that keeps the
# promises but drops the argument write folds identically. Three different breakages, one
# indistinguishable fold. That control answers "did anything survive", nothing more.
arm-none-eabi-ld -T "$D/link.ld" "$OUT/boot_soak.o" "$OUT/nc1.o" "$OUT/init.o" "$OUT/cascade_named.o" "$LG" \
    -o "$OUT/soak_nc1.elf" || fail "soak_nc1 link"
cmp -s "$OUT/soak.elf" "$OUT/soak_nc1.elf" && fail "soak_nc1.elf is byte-identical to soak.elf — the control is inert"
echo "   soak_nc1.elf (perturbed input, full init) linked and differs from soak.elf"

# CONTROL B (liveness) — init skipped.
[ -f "$OUT/nc2.o" ] || fail "nc2.o missing — step 5 must run before the soak control is linked"
arm-none-eabi-ld -T "$D/link.ld" "$OUT/boot_soak.o" "$OUT/nc2.o" "$OUT/init.o" "$OUT/cascade_named.o" "$LG" \
    -o "$OUT/soak_nc2.elf" || fail "soak_nc2 link"
cmp -s "$OUT/soak.elf" "$OUT/soak_nc2.elf" && fail "soak_nc2.elf is byte-identical to soak.elf — the control is inert"
echo "   soak_nc2.elf linked and differs from soak.elf"

