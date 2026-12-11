#!/bin/sh
set -u
with-device --require-claim stm32vldiscovery la-rp2040 || exit 2
P=/dev/serial/by-id/usb-Raspberry_Pi_Pico_E665D0C59B2C152B-if00
f() { python3 pico_cap.py $P 100000 20000 $1 2>&1 | grep -vE "^'[AD]"; }
echo "== A: tripped as found"; sh m1_posctl.sh read | grep 'c34\|034\|434\|834'; f capA.bin
echo "== B: CCR1 = 312/625/1250/1875 of 2500"; sh m1_posctl.sh ctl 312 625 1250 1875 | grep 'c34\|034\|434\|834'; f capB.bin
echo "== C: after reset run"; sh m1_posctl.sh reset | grep 'c34\|034\|434\|834'; f capC.bin
