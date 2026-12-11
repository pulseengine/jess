#!/bin/sh
# M1 re-capture with sigrok-cli (smithy#184 build). Register writes only, no flash.
set -u
with-device --require-claim stm32vldiscovery la-rp2040 || exit 2
SR=/opt/sigrok/bin/sigrok-cli
C=conn=/dev/serial/by-id/usb-Raspberry_Pi_Pico_E665D0C59B2C152B-if00
O="-f interface/stlink-hla.cfg -f target/stm32f1x.cfg"
cap() { $SR -d raspberrypi-pico:$C -C D2,D3,D4,D5 -c samplerate=1000000 --samples 100000 -O binary -o $1; echo "$1 rc=$? bytes=$(stat -c %s $1)"; }
echo "== A"; sh m1_posctl.sh read | grep -E 'c34|034|434|834' | tr '\n' ' '; echo; cap srA.bin
echo "== B2 halted"
openocd $O -c "hla vid_pid 0x0483 0x3744" -c init -c halt -c "mww 0x40012C34 312" -c "mww 0x40014034 625" -c "mww 0x40014434 1250" -c "mww 0x40014834 1875" -c "mdw 0x40012C34 1" -c "mdw 0x40014834 1" -c shutdown 2>&1 | grep -E '^0x'
cap srB2.bin
echo "== C2 reset"; sh m1_posctl.sh reset | grep -E 'c34|034|434|834' | tr '\n' ' '; echo; cap srC2.bin
