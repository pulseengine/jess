# Source this, then call  f100_flash <image> [address] . It is the ONLY place that writes STM32F100 flash: guard and
# write command are one function, so a script that loses the guard has no write command left. OOCD is the openocd command.
#
# It writes only under a with-device claim on stlink-v1 (no lock tool: refused), only with F100_FLASH_GO set to the
# sha256 of this image (the owner's yes is for one image), and only if f100_flash_ok passes. That passes only if the image is listed in f100-images.tsv for the stm32vldiscovery AND the chip on the probe is that
# board's: DEV_ID 0x420 with 128 KB of flash. The Pixhawk's F100 has the same DEV_ID but 64 KB (PX4 io-v2, script.ld).
# No image for the Pixhawk's F100 is accepted at all: our F100 images use the bench board's pins and clock.
# LIMIT: it tells the two chip sizes apart, not two boards with the same chip.
. "$(dirname "${BASH_SOURCE[0]}")/../../tools/bench/silicon-verdict.sh" || return 2

f100_claimed() { # before the first contact with the probe
  "${WITH_DEVICE:-with-device}" --require-claim stlink-v1 >/dev/null 2>&1 && return 0
  echo "REFUSED: no with-device claim on stlink-v1, or no with-device" >&2; return 2
}
f100_sum() { local s; if command -v sha256sum >/dev/null; then s="$(sha256sum <"$1")"; else s="$(shasum -a 256 <"$1")"; fi; echo "${s%% *}"; }

f100_flash() {
  local out rc sum
  f100_claimed || return 2
  [ -f "$1" ] && sum="$(f100_sum "$1")" && [ "${#sum}" -eq 64 ] || { echo "REFUSED: no image, or no hash of it" >&2; return 2; }
  [ "${F100_FLASH_GO:-}" = "$sum" ] || { echo "REFUSED: no go-ahead for this image. F100_FLASH_GO must be $sum, and only the owner's yes for it sets that" >&2; return 2; }
  f100_flash_ok "$1" || return 2
  # shellcheck disable=SC2086
  out="$($OOCD -c "init; halt" -c "flash write_image erase $1 ${2:-}" -c "verify_image $1 ${2:-}" -c "shutdown" 2>&1)"; rc=$?
  grep -iE "wrote|verified|error|failed" <<<"$out" | head -5
  flash_verified "$rc" "$out"
}

f100_flash_ok() {
  local list="${F100_IMAGES:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/f100-images.tsv}" sum board out id size
  [ -f "$1" ] && [ -f "$list" ] || { echo "REFUSED: no image or no f100-images.tsv" >&2; return 2; }
  sum="$(f100_sum "$1")"
  board="$(awk -F'\t' -v s="$sum" '$1==s{print $2}' "$list")"
  [ "$board" = stm32vldiscovery ] || { echo "REFUSED: image $sum is for '${board:-unknown}', not listed for stm32vldiscovery" >&2; return 2; }
  # shellcheck disable=SC2086  # OOCD is a command with its arguments
  out="$(${OOCD:?} -c init -c halt -c "mdw 0xE0042000" -c "mdh 0x1FFFF7E0" -c shutdown 2>&1)"
  id="$(awk 'tolower($1)=="0xe0042000:"{print tolower($2)}' <<<"$out")"; size="$(awk 'tolower($1)=="0x1ffff7e0:"{print $2}' <<<"$out")"
  [[ "$id" =~ ^[0-9a-f]{5}420$ ]] && [ "$size" = 0080 ] || { echo "REFUSED: chip id '${id:-none}', flash size '${size:-none}' KB (hex); the bench board has x420 and 0080" >&2; return 2; }
  echo "target check: image listed for stm32vldiscovery, chip id $id, 128 KB"
}
