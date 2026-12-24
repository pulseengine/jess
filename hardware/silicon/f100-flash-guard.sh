# Source this, then call  f100_flash_ok <image>  before any write to an STM32F100. OOCD is the openocd command.
#
# It passes only if the image is listed in f100-images.tsv for the stm32vldiscovery AND the chip on the probe is that
# board's: DEV_ID 0x420 with 128 KB of flash. The Pixhawk's F100 has the same DEV_ID but 64 KB (PX4 io-v2, script.ld).
# No image for the Pixhawk's F100 is accepted at all: our F100 images use the bench board's pins and clock.
# LIMIT: it tells the two chip sizes apart, not two boards with the same chip.
f100_flash_ok() {
  local list="${F100_IMAGES:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/f100-images.tsv}" sum board out id size
  [ -f "$1" ] && [ -f "$list" ] || { echo "REFUSED: no image or no f100-images.tsv" >&2; return 2; }
  if command -v sha256sum >/dev/null; then sum="$(sha256sum <"$1")"; else sum="$(shasum -a 256 <"$1")"; fi
  sum="${sum%% *}"
  board="$(awk -F'\t' -v s="$sum" '$1==s{print $2}' "$list")"
  [ "$board" = stm32vldiscovery ] || { echo "REFUSED: image $sum is for '${board:-unknown}', not listed for stm32vldiscovery" >&2; return 2; }
  # shellcheck disable=SC2086  # OOCD is a command with its arguments
  out="$(${OOCD:?} -c init -c halt -c "mdw 0xE0042000" -c "mdh 0x1FFFF7E0" -c shutdown 2>&1)"
  id="$(awk 'tolower($1)=="0xe0042000:"{print tolower($2)}' <<<"$out")"; size="$(awk 'tolower($1)=="0x1ffff7e0:"{print $2}' <<<"$out")"
  [[ "$id" =~ ^[0-9a-f]{5}420$ ]] && [ "$size" = 0080 ] || { echo "REFUSED: chip id '${id:-none}', flash size '${size:-none}' KB (hex); the bench board has x420 and 0080" >&2; return 2; }
  echo "target check: image listed for stm32vldiscovery, chip id $id, 128 KB"
}
