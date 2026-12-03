# Amendment, 2026-12-03 (committed and pushed before any further attempt)

Owner decision baadbd, answered 2026-12-03 in the session chat: option "resume as pre-registered".

## Why the run stopped

Round 6 of arm P was refused before load. The disarmed gate got `(5, 'Input/output error')` while the board was briefly in the PX4 bootloader during re-enumeration (RESULT.md). Nothing was loaded, so the refusal is not a result about the image. The stop rule in PREREGISTRATION.md worked as written.

## What resumes

The arms and predictions are unchanged, and so are the readings, kill criteria and stop rules:
- P resumes at round 6 (`START=6 N=10`) and appends to `run-P/attempts.tsv`. The refused round 6 row stays as recorded, and the new round 6 is a separate row.
- V runs with 10 attempts and C with 5, in that order.

## One change: the probe host

Between 2026-11-26 and today the 6X-RT and the MCU-Link moved from bench-host-A to bench-host-B (owner decision, 2026-12-03, "Install openocd on B"). bench-host-B had no openocd, so it was installed:

| item | bench-host-A (rounds 1-6) | bench-host-B (from round 6 on) |
|---|---|---|
| OS | Debian 13, aarch64 | Debian 13, aarch64 |
| openocd package | 0.12.0+rpt20250909.cd4873400-1 | same version |
| /usr/bin/openocd sha256 | dafe4509e64718af… | dafe4509e64718af… (byte-identical) |
| with-device | 0.5.0 | 0.5.0 |

The staged files were copied from host-A's `~/jess-vt`. All 10 (the loader, both openocd cfgs, `mav_bench.py`, `preflight-disarmed.py`, `campaign.sh`, both expect files and both images) are hash-equal to b572573, the pre-registration commit. The loader is still 5c76f16b… (`run-P/LOADER.sha256`). main's `tools/bench/on-target-run.sh` has changed by one line since then, and that version is NOT used here.

The board, the probe, the images, the loader and the openocd binary are all unchanged. The host machine and its USB stack are the only differences. If P rounds 6-10 still match with 0 exceptions, that shows the host change did not change the result.

## Addendum, 19:31 UTC: the first resumed round could not run

The resumed round 6 (19:30:01Z) passed the disarmed gate with both claims held. openocd then failed with `could not open device 0x1fc9:0x0143: Access denied (insufficient permissions)`. Nothing was loaded and the loader reported "could not run, not a result". `campaign.sh` records every no-capture, no-load attempt as `refused` and stops, so the row reads `refused`. The cause is in the host setup. The board and the image were not involved: the openocd package's udev rule (`60-openocd.rules`, `ATTRS{product}=="*CMSIS-DAP*"` -> plugdev) was installed while the MCU-Link was already attached, so the rule had not yet been applied to the probe. Re-triggering udev for 1fc9 set the node to `root:plugdev 0660`. The PX4 app came back after the nRST restore (~5 s).

This row stays in `run-P/attempts.tsv` as recorded. P resumes again at round 6 (`START=6`), and that run is a new row with its own timestamp. bench-host-A's original round-6 log is in this commit's tree. bench-host-B's copy of `run-P/ekf.a6.log` was overwritten, so that log is kept as `run-P/ekf.a6.hostB-1.log`.

The second resumed round 6 (19:31:16Z) could not run either: `unable to open CMSIS-DAP device 0x1fc9:0x143`. The trigger had covered the usb subsystem but not hidraw. The MCU-Link's two hidraw nodes, which openocd's CMSIS-DAP v1 path opens, were still `root:root 0600`. Re-triggering hidraw set both to `root:plugdev 0660`. Its log is kept as `run-P/ekf.a6.hostB-2.log`. P resumes once more at round 6. Both rows are "could not run": the gate opened and the board came back, and no image was loaded.
