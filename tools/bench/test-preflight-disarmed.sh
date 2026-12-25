#!/usr/bin/env bash
# preflight-disarmed.py on made-up captures: who may say "disarmed". No board needed.
set -uo pipefail
D="$(cd "$(dirname "$0")" && pwd)"; T="$(mktemp -d "${TMPDIR:-/tmp}/preflight.XXXXXX")"
python3 - "$T" "$D" <<'PY'
import sys
out, lib = sys.argv[1:]
sys.path.insert(0, lib)
import mav_bench as mb
def hb(sysid, compid, typ, autopilot, base, seq, bad=False):
    p = bytes([0, 0, 0, 0, typ, autopilot, base, 4, 3])
    h = bytes([len(p), 0, 0, seq, sysid, compid, 0, 0, 0])
    c = mb._crc16_x25(h + p + bytes([50])) ^ (1 if bad else 0)
    return b"\xfd" + h + p + bytes([c & 255, c >> 8])
FC, GCS, CAM = (1, 1, 2, 12), (255, 190, 6, 8), (1, 100, 30, 8)
def cap(name, *who):
    # a few bytes of silence after the last frame, as on the wire
    open(f"{out}/{name}", "wb").write(b"".join(hb(*w[0], w[1], i, *w[2:]) for i, w in enumerate(who)) + bytes(32))
cap("fc", *[(FC, 0x1D)] * 5)
cap("fc-and-station", *[(FC, 0x1D), (GCS, 0)] * 3)
cap("fc-armed-once", *[(FC, 0x1D)] * 3, (FC, 0x9D), (FC, 0x1D))
cap("station-only", *[(GCS, 0)] * 5)
cap("station-as-component-1", *[((255, 1, 6, 8), 0)] * 5)
cap("station-claims-px4", *[((255, 1, 6, 12), 0)] * 5)
cap("no-autopilot-as-component-1", *[((1, 1, 2, 8), 0)] * 5)
cap("camera-only", *[(CAM, 0)] * 5)
cap("station-and-armed-fc", *[(GCS, 0)] * 4, (FC, 0x9D))
cap("other-part-says-armed", *[(FC, 0x1D)] * 3, (CAM, 0x80))
cap("two-vehicles", (FC, 0x1D), ((2, 1, 2, 12), 0x1D))
cap("fc-damaged", *[(FC, 0x1D, True)] * 5)
cap("empty")
PY
[ $? = 0 ] || { echo "CANNOT RUN: the captures weren't made"; exit 2; }
n=0 bad=0
while read -r name want; do
  python3 "$D/preflight-disarmed.py" "$T/$name" --lib "$D" >"$T/$name.out" 2>&1; got=$?
  n=$((n+1)); [ "$got" = "$want" ] || { bad=$((bad+1)); echo "WRONG: $name: exit $got, expected $want"; tail -1 "$T/$name.out"; }
done <<'L'
fc 0
fc-and-station 0
fc-armed-once 2
station-only 1
station-as-component-1 1
station-claims-px4 1
no-autopilot-as-component-1 1
camera-only 1
station-and-armed-fc 2
other-part-says-armed 2
two-vehicles 1
fc-damaged 1
empty 1
L
echo "$((n-bad)) of $n captures as expected"
[ "$n" = 13 ] && [ "$bad" = 0 ]
