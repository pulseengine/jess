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
attitude, position and the invariant EKF), and turn them into machine code for the i.MX RT1176
Cortex-M7 of a Holybro Pixhawk 6X-RT. All five are fused and lowered; the harness runs three of
them (rate, mixer and the EKF). Attitude and position are in the image but not yet called.

At each step something is checked: the fusion is byte-reproducible, the argument layout
matches, and from step 6 on the answers are compared with the host reference.

The flight controller only ever runs code that our toolchain transcoded ahead of time. There is
no wasm runtime on the board.

```
components ──meld──▶ one core module ──loom──▶ optimized ──synth──▶ Cortex-M7 object
                          │                                           │
                          └── host reference (wasmtime)               └── link ▶ emulator ▶ board
```

Each step says where it ran. "It transcodes" and "it links" are not results; a matching
answer from the place the code ran is.

## What you need

- the toolchain pinned with varve: extref://varve/{{page:pin-a-layer}}
- the falcon stage components at the pinned release: extref://relay/{{page:falcon-stages}}
- for step 7 only: a Pixhawk 6X-RT and an NXP MCU-Link on its debug port

## 1. Fuse the five components into one module

Ran on: your host.

meld combines the five components into one core wasm module that shares one memory. Each
stage's data gets its own place in that memory, followed by 7 bytes of padding so that a
scalar access straddling the end of one stage's data cannot reach the next stage's data. This is
layout, not memory protection.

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

Ran on: your host, under wasmtime today; under kiln as well once kiln v0.10.0 ships.

Call the same export, for example the EKF's `estimate`, with fixed inputs. Its output is the
answer every later step has to reproduce. A second, independent runtime is what tells you which
side is wrong when the board disagrees, which is why kiln (an interpreter and runtime) joins this
step once its v0.10.0 release ships.

{{snippet:kiln/host-differential}}

Details: extref://kiln/{{page:host-differential}}

## 4. Lower to Cortex-M7 machine code

Ran on: your host (synth). Nothing has executed on an Arm core yet.

synth transcodes the optimized module ahead of time into a relocatable object for the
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

Ran on: Renode's Cortex-M7 model with jess's own RT1176 platform description. That is not a full
model of the RT1176 SoC.

The rate stage's torque output is compared bit for bit with relay's software-in-the-loop
reference, and the EKF's output words with wasmtime. The mixer's output is not checked yet. Two
negative controls go with it: a changed input must change the output, and skipping the start-up
tables must give a wrong answer.

{{snippet:jess/renode-cascade-oracle}}

## 7. Run it on the flight controller

Ran on: the real RT1176 Cortex-M7 of a Pixhawk 6X-RT. **bench-recorded**, not re-run on every
release.

The image is loaded into RAM over the debug probe; nothing is written to flash. The runner
refuses to start unless both devices are claimed and the vehicle reports disarmed. Only a
completion marker written by the image counts as a finished run; a run without it is reported
as not finished, never as a result. The outputs are register and RAM words read back over the
probe (no electrical measurement), and they are compared with the host reference (wasmtime).

{{snippet:jess/on-target-run}}

Recorded runs:
- EKF image on silicon, captures in `hardware/silicon/evidence/ekf-rt1176-2026-11-17/`, judged in
  CI by `run-ekf-oracle.sh` since jess#318. The verdict is still not a pass: CI reports
  `pixhawk-6xrt/r0: ran=true pass=false`, because negative control B never produced words on
  silicon.
- full vector table, 2026-11-26 and 2026-12-03: with interrupts enabled, 10 of 10 completed and
  matched; with interrupts masked, 10 of 10; the old 2-word table, 0 of 5 (all 5 reset):
  `hardware/silicon/evidence/vectors-rt1176-2026-11-26/RESULT.md`

## What this does not cover yet

- **Flash.** Everything above runs from RAM. Nothing is written to the board's flash.
- **gale.** This path links the cascade with a minimal harness, not with gale's OS layer.
  37 of gale-nano's 38 exports lower for the STM32F100's Cortex-M3 (synth v0.91.0); the
  skipped one is `sleep`, which takes an i64 (synth#929). Correctly
  fused its data does not fit that chip's 8 KB of RAM yet. An earlier run on the chip used an
  incorrectly decoded build and is not evidence about gale-nano (jess AFD-155).
- **The F100 failsafe and flight.** These are later steps of the ladder and are not claimed
  here. gale's F100 failsafe image has run on an STM32F100 development board, not on the
  Pixhawk's IO processor; that run was checked by reading registers over the probe only.
