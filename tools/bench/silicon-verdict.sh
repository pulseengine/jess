# Source this. Judges text a board script has already read; it calls no tool and touches no board.

# flash_verified <exit code of the flashing tool> <its output>: 0 only if it says this image was verified
# on the chip. The text decides: the last command given to that tool is a shutdown, which has its own exit code.
flash_verified() {
  grep -qiE 'verified [0-9]+ bytes' <<<"$2" && return 0
  echo "CANNOT CHECK: no 'verified N bytes' after flashing (exit $1), so the chip may still hold an older image" >&2
  return 2
}

# words_verdict <words read> <words expected>: prints the verdict; 0 equal, 1 different, 2 nothing was read.
words_verdict() {
  if [ -z "$1" ]; then echo "*** NO READING ***"; return 2; fi
  if [ "$1" = "$2" ]; then echo "BYTE-EXACT OK"; else echo "*** MISMATCH ***"; return 1; fi
}
