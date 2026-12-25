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
# The only file that may hold a write command is the guard itself. So a script whose guard lines are gone can't write.
writes() { grep -vE '^[[:space:]]*#' "$1" | grep -qE "$W"; }
printf 'openocd -c "flash write_image erase x"\n' >"$T/plain.sh"; printf '# flash erase\nf100_flash "x" || exit 2\n' >"$T/ok.sh"
writes "$T/plain.sh" && ! writes "$T/ok.sh" || { echo "FAIL: the scan misses a planted write"; bad=1; }
s=0; w=0; u=0
while IFS= read -r f; do case "$f" in hardware/silicon/test-f100-flash-guard.sh|hardware/silicon/f100-flash-guard.sh) continue;; esac; s=$((s+1))
  writes "$R/$f" && { echo "FAIL: $f holds a flash command of its own"; bad=1; w=$((w+1)); }
  if grep -qE '^f100_flash "' "$R/$f"; then u=$((u+1)); grep -vE 'f100_flash|f100-flash-guard' "$R/$f" >"$T/cut.sh"; writes "$T/cut.sh" && { echo "FAIL: $f without its guard lines still writes"; bad=1; }; fi
done < <(git -C "$R" ls-files '*.sh' '*.py' | grep -v '/evidence/')
[ "$u" -ge 5 ] || { echo "FAIL: found only $u scripts that call f100_flash, want at least 5"; bad=1; }
# f100_flash itself, with stand-ins only: the path holds nothing but what is linked here, so no real openocd or sudo is found.
P="$T/path"; mkdir "$P"; for c in awk grep head shasum sha256sum dirname cat; do p="$(command -v $c)" && ln -s "$p" "$P/$c"; done
printf '#!/bin/sh\n[ -n "$CLAIM" ]\n' >"$P/with-device"
cat >"$P/openocd" <<'O'
#!/bin/sh
case "$*" in *write_image*) echo WRITE >>"$LOG"; echo "$SAYS";; *) echo "0xe0042000: 10016420"; echo "0x1ffff7e0: 0080";; esac
O
chmod +x "$P/with-device" "$P/openocd"; GO="$(h "$T/bench.bin")"
f() { # name, want rc, want writes, claim, go-ahead, image, what openocd says, path
  : >"$T/log"; env -i PATH="$8" LOG="$T/log" CLAIM="$4" F100_FLASH_GO="$5" SAYS="$7" F100_IMAGES="$T/list" OOCD=openocd "$BASH" -c '. "$1"; f100_flash "$2" 0x08000000' x "$D/f100-flash-guard.sh" "$6" >"$T/said" 2>&1
  local rc=$? c; c="$(grep -c WRITE "$T/log")"; n=$((n+1)); [ "$rc" = "$2" ] && [ "$c" = "$3" ] || { echo "FAIL: $1 gave $rc with $c writes, want $2 with $3: $(tail -1 "$T/said")"; bad=1; }; }
OK="verified 5 bytes in 0.1s"; mkdir "$T/nolock"; for c in "$P"/*; do [ "${c##*/}" = with-device ] || ln -s "$c" "$T/nolock/"; done
f "claim, go-ahead, right image" 0 1 1 "$GO" "$T/bench.bin" "$OK" "$P"
f "no claim" 2 0 "" "$GO" "$T/bench.bin" "$OK" "$P"
f "no lock tool" 2 0 1 "$GO" "$T/bench.bin" "$OK" "$T/nolock"
f "no go-ahead" 2 0 1 "" "$T/bench.bin" "$OK" "$P"
f "go-ahead for another image" 2 0 1 "$(h "$T/px.bin")" "$T/bench.bin" "$OK" "$P"
f "go-ahead for an unlisted image" 2 0 1 "$(h "$T/other.bin")" "$T/other.bin" "$OK" "$P"
f "write not verified" 2 1 1 "$GO" "$T/bench.bin" "Error: flash failed" "$P"
echo "$n guard cases; $s scripts scanned, $u call the guarded flash, $w write by themselves"; [ $bad -eq 0 ] && echo "Result: PASS" || { echo "Result: FAIL"; exit 1; }
