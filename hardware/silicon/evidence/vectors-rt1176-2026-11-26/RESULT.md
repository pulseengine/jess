# Vector-table run: result

The pre-registration is `PREREGISTRATION.md` at b572573, pushed before any attempt. The amendment is `AMENDMENT-2026-12-03.md`, pushed before any resumed attempt, with two addenda. The probe host changed between rounds 6 and 7 of P's original numbering: rounds 1-5 ran on bench-host-A and everything after on bench-host-B. The openocd binary is byte-identical across the two hosts, and the loader and the 10 staged files are hash-equal to b572573 on both (`run-*/LOADER.sha256`).

## Outcome

**The hypothesis holds, and the full table fixes it.** With interrupts enabled at resume (PRIMASK=0), the new 256-word table completed 10 of 10 attempts and matched. The old 2-word table completed 0 of 5 under the same condition, and every one of those attempts reset. In 9 of the 10 V attempts the exception log records interrupts that reached the new table's handler. This is the first row of the pre-registered readings table.

| arm | image | PRIMASK | loaded | completed + match | external reset | exceptions logged | prediction |
|---|---|---|---|---|---|---|---|
| P | `ekf.elf` (256 words) | 1 | 10 | **10** | 0 | 0 in all 10 | 10/10, 0 exceptions: **met** |
| V | `ekf.elf` (256 words) | 0 | 10 | **10** | 0 | 5-8 in 9 of 10, 0 in 1 | ≥ 9/10, no reset, ≥ 1 exception ≥ 14: **met** |
| C | `ekf_2w.elf` (2 words) | 0 | 5 | **0** | **5** | none (image never finished) | ≤ 1/5, rest reset: **met** |

No attempt read `WRONG`. No V log shows the fault marker 0xDEADFA17: the loader prints "FAULTED" and fails the attempt when it does, and that string appears in none of the 10 logs. All 10 V attempts halted at PC 0x4b2, the spin loop after `_reset`.

## What reached the handler in V

The log keeps the count, the first IPSR and the last IPSR. The ones in between are not recorded.

| | values (count of attempts) |
|---|---|
| first exception | IPSR 118 = IRQ 102 (8), IPSR 41 = IRQ 25 (1) |
| last exception | IPSR 15 = SysTick (4), IPSR 28 = IRQ 12 (2), IPSR 139 = IRQ 123 (2), IPSR 26 = IRQ 10 (1) |
| count | 5 (4), 6 (4), 8 (1); attempt 1: 0 |

All recorded numbers are ≥ 14, as predicted. These are the IRQs PX4 leaves pending or enabled when the debugger halts it. This run gives their numbers only; which peripheral each one belongs to is not checked here.

## Attempts that did not load

There were three `refused` rows in `run-P/attempts.tsv`, and none loaded an image:
- 2026-11-26T08:02:15Z, bench-host-A: the disarmed gate got EIO during a bootloader re-enumeration. This stopped the run, and owner decision baadbd resumed it.
- 2026-12-03T19:30:01Z and 19:31:16Z, bench-host-B: the gate passed, but openocd could not open the MCU-Link. Its usb node, then its hidraw nodes, had not had the newly installed udev rule applied (amendment addenda). These two are "could not run", not results.

## What this does and does not change

- **The default stays PRIMASK=1.** The pre-registration says so whatever V shows, and changing it is a separate decision.
- The table is now shown on silicon to remove the lockup that B2 recorded (2 of 60). That leaves PRIMASK=1 as defence in depth rather than the only fix.
- The B2 runs in `../b2-rt1176-2026-11-22/` used the 2-word table. Arm C reproduces their failure mode 5 of 5.
