#!/usr/bin/env bash
# The guard accepts one case and refuses the others, and no tracked script writes F100 flash without it.
set -uo pipefail
D="$(cd "$(dirname "$0")" && pwd)"; R="$(git -C "$D" rev-parse --show-toplevel)"; T="$(mktemp -d)"; n=0; bad=0
. "$D/f100-flash-guard.sh"
printf 'bench' >"$T/bench.bin"; printf 'px' >"$T/px.bin"; printf 'other' >"$T/other.bin"
h() { if command -v sha256sum >/dev/null; then sha256sum <"$1"; else shasum -a 256 <"$1"; fi | cut -d' ' -f1; }
printf '%s\tstm32vldiscovery\tx\n%s\tpixhawk-6xrt\tx\n' "$(h "$T/bench.bin")" "$(h "$T/px.bin")" >"$T/list"; F100_IMAGES="$T/list"
t() { # name, want rc, image, id, size
  printf '#!/bin/sh\n[ -n "%s" ] || exit 1\necho "0xe0042000: %s"\necho "0x1ffff7e0: %s"\n' "$4" "$4" "$5" >"$T/oocd"; chmod +x "$T/oocd"
  OOCD="$T/oocd" f100_flash_ok "$3" >/dev/null 2>&1; local rc=$?; n=$((n+1)); [ $rc -eq "$2" ] || { echo "FAIL: $1 gave $rc, want $2"; bad=1; }; }
t "bench image on the bench chip" 0 "$T/bench.bin" 10016420 0080
t "bench image on a 64 KB F100" 2 "$T/bench.bin" 10016420 0040
t "image built for the Pixhawk" 2 "$T/px.bin" 10016420 0080
t "unknown image" 2 "$T/other.bin" 10016420 0080
t "another chip" 2 "$T/bench.bin" 1001e459 0080
t "no answer from the probe" 2 "$T/bench.bin" "" ""
t "no image" 2 "$T/none.bin" 10016420 0080
W='flash write_image|[" ]program [$"/]|flash erase|mass_erase'
unguarded() { # prints a file whose first flash write has no guard call before it
  awk -v w="$W" '/^[[:space:]]*#/{next} /f100_flash_ok "/{g=1} $0~w && !g {print FILENAME; exit}' "$1"; }
printf 'openocd -c "flash write_image erase x"\n' >"$T/plain.sh"; printf 'f100_flash_ok "x" || exit 2\nopenocd -c "flash write_image erase x"\n' >"$T/ok.sh"
[ -n "$(unguarded "$T/plain.sh")" ] && [ -z "$(unguarded "$T/ok.sh")" ] || { echo "FAIL: the scan misses a planted write"; bad=1; }
s=0; w=0
while IFS= read -r f; do [ "$f" = hardware/silicon/test-f100-flash-guard.sh ] && continue; s=$((s+1)); grep -qE "$W" "$R/$f" && w=$((w+1)); u="$(unguarded "$R/$f")"; [ -z "$u" ] || { echo "FAIL: $f writes flash without the guard"; bad=1; }
done < <(git -C "$R" ls-files '*.sh' '*.py' | grep -v '/evidence/')
[ "$w" -ge 5 ] || { echo "FAIL: found only $w scripts that write flash, want at least 5"; bad=1; }
echo "$n guard cases; $s scripts scanned, $w write flash"; [ $bad -eq 0 ] && echo "Result: PASS" || { echo "Result: FAIL"; exit 1; }
