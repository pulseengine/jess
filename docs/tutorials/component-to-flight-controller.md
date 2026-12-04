<!--
diataxis: tutorial
reader's goal (one sentence): take one falcon flight-control stage from a wasm component to
machine code running on a real Pixhawk 6X-RT, and check at each step that the answer is still
the same answer.
status: DRAFT. Commands come from snippets owned by each tool's repo (docs-contribution skill).
A {{snippet:<repo>/<id>}} slot is waiting on that repo; nothing in a slot is written by jess.
-->

# From a component to the flight controller

In this tutorial you take the falcon flight cascade, five wasm components (rate, mixer,
attitude, position and the invariant EKF), and turn them into machine code that runs on the
i.MX RT1176 Cortex-M7 of a Holybro Pixhawk 6X-RT. At every step you compare the result against
the same code run on your host, so a step that changes the answer shows up straight away.

The flight controller only ever runs code that our toolchain compiled ahead of time. There is
no wasm runtime on the board.

```
components ──meld──▶ one core module ──loom──▶ optimized ──synth──▶ Cortex-M7 object
                          │                                           │
                          └── host reference (wasmtime, kiln)         └── link ▶ emulator ▶ board
```

Each step says where its code ran. "It compiles" and "it links" are not results; a matching
answer from the place the code ran is.

## What you need

- the toolchain pinned with varve: extref://varve/{{page:pin-a-layer}}
- the falcon stage components at the pinned release: extref://relay/{{page:falcon-stages}}
- for step 7 only: a Pixhawk 6X-RT and an NXP MCU-Link on its debug port

## 1. Fuse the five components into one module

Ran on: your host.

meld combines the five components into one core wasm module that shares one memory. Each
stage's data gets its own place in that memory, with a guard after it so one stage cannot read
into the next.

{{snippet:meld/fuse-pack-rebase}}

Fuse twice and compare the bytes. Identical inputs must give an identical module; if they do
not, stop here.

{{snippet:meld/fuse-reproducible}}

Details: extref://meld/{{page:fuse}}

## 2. Optimize

Ran on: your host.

{{snippet:loom/optimize}}

Details: extref://loom/{{page:optimize}}

## 3. Get the reference answer on your host

Ran on: your host, under two independent runtimes.

Call the same export, for example the EKF's `estimate`, under wasmtime and under kiln, with
the same inputs. When the two agree, their output is the answer every later step has to
reproduce. One runtime on its own cannot tell you which side is wrong when the board
disagrees; two that agree can.

{{snippet:kiln/host-differential}}

Details: extref://kiln/{{page:host-differential}}

## 4. Lower to Cortex-M7 machine code

Ran on: your host (the compiler). Nothing has executed on an Arm core yet.

synth compiles the optimized module ahead of time into a relocatable object for the
Cortex-M7 with its double-precision FPU. It also writes out the tables the start-up code needs
to place the module's data and globals in memory.

{{snippet:synth/lower-cortex-m-relocatable}}

Details: extref://synth/{{page:lower-cortex-m}}

## 5. Link it with a minimal harness

Ran on: your host (the linker).

The object is linked with jess's harness: a vector table, start-up code that applies the
synth tables, and a `main` that calls the stages with fixed inputs and leaves the outputs at a
known address. Before linking, a check compares the argument layout the harness assumes with
the layout meld says it produced. A mismatch would pass wrong arguments without any error, so
the check fails the build instead.

{{snippet:jess/link-cascade-harness}}

## 6. Run it in an emulator

Ran on: an emulated RT1176 Cortex-M7 (Renode).

The image runs and its torque output is compared with relay's software-in-the-loop reference,
bit for bit. Two negative controls go with it: a changed input must change the output, and
skipping the start-up tables must give a wrong answer.

{{snippet:jess/renode-cascade-oracle}}

## 7. Run it on the flight controller

Ran on: the real RT1176 Cortex-M7 of a Pixhawk 6X-RT. **bench-recorded**, not re-run on every
release.

The image is loaded into RAM over the debug probe; nothing is written to flash. The runner
refuses to start unless both devices are claimed and the vehicle reports disarmed. Only a
completion marker written by the image counts as a finished run; a run without it is reported
as not finished, never as a result. The outputs are read back and compared with step 3.

{{snippet:jess/on-target-run}}

Recorded runs:
- EKF image on silicon, 2026-11-17, the captures judged in CI by `run-ekf-oracle.sh`: `hardware/silicon/evidence/ekf-rt1176-2026-11-17/`
- full vector table, 2026-11-26 and 2026-12-03, 10 of 10 completed and matched with interrupts
  enabled: `hardware/silicon/evidence/vectors-rt1176-2026-11-26/RESULT.md`

## What this does not cover yet

- **Flash.** Everything above runs from RAM. Nothing is written to the board's flash.
- **gale.** This path links the cascade with a minimal harness, not with gale's OS layer. gale's
  code has run on real silicon on a different chip, the STM32F100 IO processor, where admitting
  a task works and the poll round has not yet dispatched it (0 dispatches against 1 under
  wasmtime). The cause that was recorded is fixed at the current tool versions; a re-run on
  the chip is pending: jess#354.
- **The F100 failsafe and flight.** These are later steps of the ladder and are not claimed
  here.
