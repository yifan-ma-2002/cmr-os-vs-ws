# CM-R: operand supply vs. dataflow on a small FP16 outer-product array

A controlled study on a fixed **8×8 FP16 outer-product GEMM array** (derived from [O-POPE](https://github.com/pulp-platform/opope)) behind a **narrow shared-memory port**. It asks a question that many small edge accelerators face:

> When memory bandwidth is the limit, is it worth making the dataflow reconfigurable (output- vs. weight-stationary), or is it enough to get the operand supply right?

**Short answer.** In this setting the supply logic matters more than the dataflow. With good supply, a *fixed* output-stationary (OS) design does at least as well as a weight-stationary (WS) design on LLM decode, on time × area and on energy, for batch sizes 1 to 16.

📝 A longer write-up in Chinese is in [`docs/index.md`](docs/index.md) (published with GitHub Pages).

![Architecture](docs/figs/fig_arch.png)

## Key results

All results are for Qwen2.5-0.5B decode (every linear layer of one decode step), cycle-accurate RTL simulation, and open-source synthesis plus place-and-route (Yosys + OpenROAD/ORFS, Nangate45, typical corner).

**1. The narrow door is a real bottleneck.** In the original O-POPE system, slowdown starts once the memory port gets narrower than about **19 B/cycle**. At the CM-R port width (10.7 B/cycle) the slowdown is **1.74–1.79×**.

![Door curve](docs/figs/fig_door.png)

**2. Operand supply fixes most of it.** All changes below are to the OS core only:

| Change | Effect |
|---|---|
| In-flight-aware prefetch | −35.6 % (1×4) / −19.5 % (2×2) cycles on (8, 896, 896) |
| A-operand packing | 9 → 8 cycles per k step, −10 to −11 % cycles |
| Incremental tile counters (no runtime division) | logic depth 21.1 → 8.6 ns |
| One-stage address pipeline | ~109 → ~214 MHz after place-and-route |
| 4 descriptor slots + modulo-free arbiter | fully recovers the pipeline's +6.2 % cycle cost (90.34 M cycles per step) |

There is an implementation trap. Going from 3 to 4 slots turns the arbiter's `% (NS+1)` from a bit slice into a 32-bit modulo-5, and logic depth doubles (4.69 → 9.40 ns). A single conditional subtract fixes it, and it is cycle-identical to the original.

**3. A fixed OS is not worse than WS.** Frequencies are after detailed routing with OpenRCX parasitics.

| Design | fmax | Area (µm²) |
|---|---:|---:|
| OS 1×4 mainline (D4N) | 214.3 MHz | 448,065 |
| OS 2×2 (for batch 16) | 213.4 MHz | 452,045 |
| WS (WSM v1) | 197.4 MHz | 554,861 |

![WS/OS ratios](docs/figs/fig_ratios.png)

| Decode batch | WS/OS time | WS/OS time × area | WS/OS energy per step |
|---|---:|---:|---:|
| 1 | 0.862 | 1.067 | 1.049 |
| 4 | 1.015 | 1.257 | — |
| 8 | 1.222 | 1.514 | 1.443 |
| 16 | 1.264 | 1.551 | 1.363 |

A ratio above 1 means the fixed OS is better. WS is faster only at batch 1 (by 13.8 %). It also draws 22 % more power there, because it has 50 % more flip-flops and a bigger clock network, so its energy per step is still 4.9 % higher.

![Power](docs/figs/fig_power.png)

**4. A side result.** While studying the original O-POPE under memory stalls we found and fixed a stall-related correctness issue. A report to the upstream project is being prepared; details will be added after that.

## How the study was run

- **One factor at a time.** The array, memory model, testbench and workload are the same throughout; only the factor under study changes.
- **Predictions frozen before results.** Each experiment fixed its pass/fail criteria and predictions before running. Several predictions failed, and those failures are kept in the records.
- **Evidence from model to layout:**
  - zero-fit analytical models (`model/`), checked against RTL;
  - Verilator 5.034 RTL simulation;
  - Yosys synthesis;
  - ORFS place-and-route up to detailed routing;
  - OpenRCX extraction with the SPEF read back for STA;
  - gate-level simulation of the synthesized netlist running alongside the RTL, compared cycle by cycle, with 0 mismatches over 210,260 cycles, used for power.

## Limitations

- **Implementation scope.** One open PDK (Nangate45) at the typical corner. These are not sign-off numbers. Small hold violations (about 30 ps) were left unfixed.
- **Power method.**
  - The clock network is counted as always toggling, so the savings from FMA clock gating are not included. The clock network is 32–47 % of the total.
  - Power uses pseudo-random FP16 data, not real weights or activations.
  - Zero-delay gate-level simulation, so glitch power is not counted.
- **Not included.** Memory (SRAM/TCDM) access energy, attention GEMMs and prefill (prefill is analysed only with the model).
- **Unmapped latches.** 64–65 FMA clock-gate enable latches (`$_DLATCH_N_`) were left unmapped by synthesis and black-boxed during P&R, about 0.07 % of the area.

## Repository layout

```
rtl/      OS core (cm3_core.sv: all variants via defines), WS core (cm3_ws_core.sv), array wrapper, HCI compat
tb/       Testbenches and memory service model; FP16 reference checker
model/    Zero-fit analytical models (OS: cm3_proto.py, WS: ws_model.py)
scripts/  Build/run harness used for the RTL experiments
synth/    Yosys synthesis wrappers and scripts
pnr/      ORFS design configs, global-route patch, RCX STA + power script
power/    Gate-level activity flow (cell models, streaming VCD toggle counter, activity mapper)
results/  Machine-readable summary of the final frequency/power numbers
docs/     Blog post (Chinese) and figures
```

Main variant defines for `cm3_core.sv`:

| Define | Effect |
|---|---|
| `CM3_A_PACK` | A-operand packing |
| `CM3_ADDR_PIPE` | address pipeline |
| `CM3_NSLOTS=4` | four descriptor slots |
| `CM3_ARB_NOMOD` | modulo-free arbiter |
| `CM3_MODE_2X2` | 2×2 output organization |
| `CM3_NEXT_REGS=1`, `CM3_INFLIGHT_LOOK=1` | V5 prefetch |

See [`scripts/README.md`](scripts/README.md) for how the scripts fit together. They are the scripts used in the study, not a one-command flow.

## Dependencies

- O-POPE `pulp-platform/opope` (snapshot `2457078a`) and its Bender-locked dependencies (fpnew, hci, hwpe-stream, ...);
- Verilator 5.034;
- Yosys 0.33;
- OpenROAD 2.0-12381 with OpenROAD-flow-scripts `6ab15b47`;
- Nangate45 Open Cell Library (shipped with ORFS).

## License

- Hardware (`*.sv`): Solderpad Hardware License v0.51 ([LICENSE_HW](LICENSE_HW)).
- Software and scripts: Apache 2.0 ([LICENSE_SW](LICENSE_SW)).
- `rtl/cm3_engine.sv`, `synth/cm3_engine_yosys.sv` and `rtl/hci_*_wide_compat.sv` are modified copies of files from pulp-platform O-POPE / HCI (© ETH Zurich and University of Bologna), as noted in their headers. See [NOTICE.md](NOTICE.md).
