#!/bin/sh
# positive control with the core HALTED so the failsafe loop cannot re-zero CCR1; timers keep running (DBGMCU stop bits 0)
set -u
with-device --require-claim stm32vldiscovery la-rp2040 || exit 2
P=/dev/serial/by-id/usb-Raspberry_Pi_Pico_E665D0C59B2C152B-if00
O="-f interface/stlink-hla.cfg -f target/stm32f1x.cfg"
echo "== B2: halted, CCR1 = 312/625/1250/1875 of 2500"
openocd $O -c "hla vid_pid 0x0483 0x3744" -c init -c halt -c "mww 0x40012C34 312" -c "mww 0x40014034 625" -c "mww 0x40014434 1250" -c "mww 0x40014834 1875" \
  -c "mdw 0x40012C34" -c "mdw 0x40014034" -c "mdw 0x40014434" -c "mdw 0x40014834" -c "mdw 0xE0042004" -c "mdw 0x40012C24" -c shutdown 2>&1 | grep -E '^0x|Error'
python3 pico_cap.py $P 100000 20000 capB2.bin 2>&1 | grep -vE "^'[ADRLi]"
echo "== C2: reset run"; sh m1_posctl.sh reset | grep -E 'c34|034|434|834'
python3 pico_cap.py $P 100000 20000 capC2.bin 2>&1 | grep -vE "^'[ADRLi]"
