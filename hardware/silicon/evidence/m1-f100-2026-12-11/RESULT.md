# M1 result, 2026-12-11: the F100 failsafe image holds all four motor outputs low, observed on the pins

The board is the STM32VLDISCOVERY (STM32F100RB, DEV_ID 0x10016420) on bench-host-B, running gale's
f100-failsafe bench image flashed on 2026-12-09 (`bench.bin`, 8,516 B, sha256
`1febae2467c27607c09bd0c9ad1450009dca5b7f0fb6219258aa8909cc0a23b6`, re-hashed on the host today).
Nothing was written to flash in this run. The only writes were to TIM CCR1 registers over SWD, and
`reset run` restored the image's own state.

## Wiring (owner, 2026-12-11; photos checked, and confirmed per channel by run B2)

| F100 pin | timer | Pico GPIO | sigrok-pico channel | wire |
|---|---|---|---|---|
| PA8 | TIM1_CH1 | GP2 | D2 (index 0) | red |
| PA2 | TIM15_CH1 | GP3 | D3 (index 1) | orange |
| PB8 | TIM16_CH1 | GP4 | D4 (index 2) | green |
| PB9 | TIM17_CH1 | GP5 | D5 (index 3) | blue |
| GND | | GND | | grey |

## Instrument

A Raspberry Pi Pico running sigrok-pico (identity `SRPICO,A031D21,02`), claimed as `la-rp2040`.
`sigrok-cli` is not installed on the host, and Debian trixie's libsigrok has no driver for this
firmware, so `pico_cap.py` speaks its serial protocol directly. It is a one-off experiment script,
not a tool. It enables D2 to D5, disables the analog channels, samples at 100 kHz with a limit of
20,000 samples, and decodes the run-length stream.

The capture was taken while holding both claims (`stm32vldiscovery` and `la-rp2040`), through
`m1_run.sh` and `m1_run2.sh`. `m1_posctl.sh` does the register reads and writes and the reset.

## Results

| run | F100 state | CCR1 (TIM1, 15, 16, 17), read back | D2 to D5 | capture |
|---|---|---|---|---|
| A | as found | 0, 0, 0, 0 | 0 edges on each line, all low | `capA.bin` |
| B | CCR1 written to 312, 625, 1250 and 1875 with the core running | 0, 0, 0, 0 (the image writes them back to 0) | 0 edges, all low | `capB.bin` |
| B2 | the same writes, core halted (DBGMCU_CR 0x307, so the timers keep counting) | 312, 625, 1250, 1875 of ARR 2500 | 160 edges on each line; high fraction 0.19, 0.29, 0.48, 0.68 | `capB2.bin` |
| C2 | after `reset run` | 0, 0, 0, 0 | 0 edges, all low | `capC2.bin` |

B2 is the positive control, and it shows two things:
- The analyzer sees a high level and an edge on each of the four lines.
- Each line carries its own timer's duty, in the order written, so the wiring map is confirmed for
  each channel. 160 edges in about 25 ms is about 3.2 kHz, which is 8 MHz / 2500.

A, B and C2 differ from B2 in one variable each: the core state, or whether CCR1 is non-zero.

Run B is a second, unplanned result. The image does not let a debugger write hold a duty: CCR1
reads back 0 after a resume.

## What this does not show

- **Sample counts.** The A, B and C2 captures are byte-identical (`8c4ee5d7…`), and so is one taken
  at 10 kHz. They all decode to 47,184 units for a requested 20,000 samples, and B2 decodes to
  2,490. The run-length decode is not verified against a known signal length, so the duty
  fractions are approximate; only their order is relied on.
- **The level during reset.** The capture window was not aligned to the reset, so only the state
  after the image starts again is observed.
- **The trip on a silent link** (20 ms bound, FEATURE-020). It needs FTDI TX wired to PA10 and link
  frames sent first. That is not wired yet.
- **A real ESC load.** The pins drive only the Pico's inputs.
