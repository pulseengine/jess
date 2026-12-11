#!/bin/sh
# M1 F100 probe: register reads (read), CCR1 writes (ctl a b c d), reset (reset). Never flash.
set -u
with-device --require-claim stm32vldiscovery la-rp2040 || exit 2
O="-f interface/stlink-hla.cfg -f target/stm32f1x.cfg"
rd() { openocd $O -c "hla vid_pid 0x0483 0x3744" -c init -c halt \
  -c "mdw 0x40012C2C" -c "mdw 0x4001402C" -c "mdw 0x4001442C" -c "mdw 0x4001482C" \
  -c "mdw 0x40012C34" -c "mdw 0x40014034" -c "mdw 0x40014434" -c "mdw 0x40014834" \
  -c resume -c shutdown 2>&1 | grep -E '^0x|Error'; }
case "$1" in
 read) rd ;;
 ctl) openocd $O -c "hla vid_pid 0x0483 0x3744" -c init -c halt -c "mww 0x40012C34 $2" -c "mww 0x40014034 $3" -c "mww 0x40014434 $4" -c "mww 0x40014834 $5" -c resume -c shutdown 2>&1 | grep -E 'Error'; rd ;;
 reset) openocd $O -c "hla vid_pid 0x0483 0x3744" -c init -c "reset run" -c shutdown 2>&1 | grep -E 'Error'; sleep 1; rd ;;
esac
