# CM-R: Operand Supply vs. Dataflow on a Small FP16 Outer-Product Array

A controlled study of a fixed 8×8 FP16 outer-product GEMM array (derived from [O-POPE](https://github.com/pulp-platform/opope)) behind a narrow shared-memory port, addressing a recurring question for small edge accelerators:

> When memory bandwidth is the bottleneck, is it worth making the dataflow reconfigurable (output- vs. weight-stationary), or is it enough to get the operand supply right?

**Short answer.** In this setting, the supply logic matters more than the dataflow. With well-designed operand supply, a fixed output-stationary (OS) design matches or beats a weight-stationary (WS) design on LLM decode: on time × area at every batch size from 1 to 16, and on energy at every batch size measured (1, 8, 16).

📝 A longer write-up is available on GitHub Pages in [English](https://yifan-ma-2002.github.io/cmr-os-vs-ws/en/) and [Chinese](https://yifan-ma-2002.github.io/cmr-os-vs-ws/) (source: [docs/en/index.md](docs/en/index.md), [docs/index.md](docs/index.md)).

![Architecture](docs/figs/fig_arch.png)

## Key Results

All results target Qwen2.5-0.5B decode (every linear layer of one decode step), evaluated with cycle-accurate RTL simulation and an open-source synthesis and place-and-route flow (Yosys + OpenROAD/ORFS, Nangate45, typical corner).

### 1. The narrow port is a real bottleneck

In the original O-POPE system, performance begins to degrade once the memory port narrows below about 19 B/cycle. At the CM-R port width (10.7 B/cycle), the slowdown reaches 1.74–1.79×.

![Door curve](docs/figs/fig_door.png)

### 2. Operand supply resolves most of the bottleneck

All modifications below apply strictly to the OS core:

| Change | Effect |
| --- | --- |
| In-flight-aware prefetch | −35.6 % (1×4) / −19.5 % (2×2) cycles on (8, 896, 896) |
| A-operand packing | 9 → 8 cycles per `k` step, −10 to −11 % cycles |
| Incremental tile counters (no runtime division) | logic depth 21.1 → 8.6 ns |
| One-stage address pipeline | ~109 → ~214 MHz after place-and-route |
| 4 descriptor slots + modulo-free arbiter | fully recovers the pipeline's +6.2 % cycle cost (90.34 M cycles per decode step at batch 1–8) |

**Implementation trap.** Increasing the slot count from 3 to 4 turns the arbiter's `% (NS+1)` expression from a simple bit slice into a 32-bit modulo-5 operation, doubling logic depth (4.69 → 9.40 ns). Replacing it with a single conditional subtract resolves the timing regression while remaining cycle-identical to the original.

### 3. Fixed OS matches or beats WS on time × area and energy

Frequencies are reported after detailed routing with OpenRCX parasitics.

| Design | fmax | Area (µm²) |
| --- | --- | --- |
| OS 1×4 mainline (D4N) | 214.3 MHz | 448,065 |
| OS 2×2 (for batch 16) | 213.4 MHz | 452,045 |
| WS (WSM v1) | 197.4 MHz | 554,861 |

![WS/OS ratios](docs/figs/fig_ratios.png)

**WS/OS ratios** (values above 1 favor the fixed OS; the OS is 1×4 D4N at batch 1–8 and 2×2 at batch 16; batch 4 has no power simulation):

| Decode batch | WS/OS time | WS/OS time × area | WS/OS energy per step |
| --- | --- | --- | --- |
| 1 | 0.862 | 1.067 | 1.049 |
| 4 | 1.015 | 1.257 | — |
| 8 | 1.222 | 1.514 | 1.443 |
| 16 | 1.264 | 1.551 | 1.363 |

WS is faster only at batch 1 (by 13.8 %). Even there, it draws 22 % more power because it has 50 % more flip-flops than the OS 1×4 design (63,152 vs. 42,142) and a larger clock network, leaving its energy per step 4.9 % higher.

![Power](docs/figs/fig_power.png)

### 4. Side result

While studying the original O-POPE under memory stalls, we independently reproduced and root-caused a stall-related correctness issue in its accumulator control FSM (`ACC_Z_RELOAD_Y_ENGINE` in `opope_ctrl.sv`). The upstream developers had already fixed it on the `pgalfano/mempool` branch (commit `a534d87`, August 2026), but that fix has not yet been merged into `main`. Our fix is functionally equivalent, and our stall test matrix independently confirms it: of its 96 test configurations, all 47 that previously produced wrong results now produce 0 errors, and the other 49 keep cycle-identical timing.

## Quick Check (no EDA tools needed)

The zero-fit cycle model in `model/` reproduces the RTL cycle counts of the shared-bank experiments exactly. With plain Python 3:

```bash
python3 model/cm3_proto.py 8 896 896 BASE 1x4   # T_external = 355131  (original supply, 1x4)
python3 model/cm3_proto.py 8 896 896 BASE 2x2   # T_external = 381064  (original supply, 2x2)
python3 model/cm3_proto.py 8 896 896 V5   1x4   # T_external = 228851  (in-flight prefetch, -35.6 %)
python3 model/cm3_proto.py 8 896 896 V5   2x2   # T_external = 306620  (in-flight prefetch, -19.5 %)
python3 model/cm3_proto.py 8 896 896 V5A  1x4   # T_external = 203546  (+ A-operand packing)
python3 model/ws_model.py  1 896 896            # WS core, one (1, 896, 896) GEMM
```

Arguments are `M K N CONFIG MODE`; `CONFIG` is `BASE`, `V5` or `V5A`, and `MODE` is `1x4` or `2x2`. `T_external` is counted from job start to the final write acknowledgement, the same convention as the RTL testbench.

## Relation to the Research Writeup

This repository is the code and data for the later phases of the study described in the accompanying research writeup:

| Writeup | Here |
| --- | --- |
| Table 1 (1×4 vs. 2×2) and Table 2 (in-flight prefetching) | `model/cm3_proto.py` (see Quick Check) and `rtl/cm3_core.sv` |
| Weight-stationary core | `rtl/cm3_ws_core.sv`, `model/ws_model.py` |
| Table 3 and Figure 3 (WS vs. fixed OS) | `results/power_summary.json`, `docs/figs/fig_ratios.png` |
| Post-route timing, area and power flow | `synth/`, `pnr/`, `power/` |

Profiling (equal-runtime and writeback-backpressure measurements) was done on public O-POPE `76e544b` without modifying its RTL; those probe scripts are not included here.

## Methodology

- **One factor at a time.** The array, memory model, testbench, and workload remain fixed throughout; only the factor under study changes.
- **Predictions frozen before execution.** Pass/fail criteria and predictions were locked prior to running each experiment. Several predictions failed, and those failures are preserved in the records.
- **Model-to-layout evidence chain:**
  - Zero-fit analytical models (`model/`), validated against RTL;
  - Verilator 5.034 RTL simulation;
  - Yosys synthesis;
  - ORFS place-and-route through detailed routing;
  - OpenRCX parasitic extraction with SPEF read back for STA;
  - Gate-level simulation of the synthesized netlist alongside RTL, verified cycle by cycle (0 mismatches over 210,260 cycles), used for power estimation.

## Limitations

- **Implementation scope.** Evaluated on a single open PDK (Nangate45) at the typical corner. These are not sign-off numbers, and small hold violations (about 30 ps) were left unfixed.
- **Power methodology.**
  - The clock network is treated as always toggling, so savings from FMA clock gating are excluded. The clock network accounts for 32–47 % of total power.
  - Power estimation uses pseudo-random FP16 data rather than real weights or activations.
  - Gate-level simulation is zero-delay, so glitch power is not captured.
- **Not included.** Memory (SRAM/TCDM) access energy, attention GEMMs, and prefill (prefill is analyzed only with the analytical model).
- **Unmapped latches.** 64–65 FMA clock-gate enable latches (`$_DLATCH_N_`) were left unmapped by synthesis and black-boxed during P&R, accounting for about 0.07 % of total area.

## Repository Layout

```text
rtl/      OS core (cm3_core.sv: all variants via defines), WS core (cm3_ws_core.sv), array wrapper, HCI compat
tb/       Testbenches and memory service model; FP16 reference checker
model/    Zero-fit analytical models (OS: cm3_proto.py, WS: ws_model.py)
scripts/  Build/run harness used for the RTL experiments
synth/    Yosys synthesis wrappers and scripts
pnr/      ORFS design configs, global-route patch, RCX STA + power script
power/    Gate-level activity flow (cell models, streaming VCD toggle counter, activity mapper)
results/  Machine-readable summary of the final frequency/power numbers
docs/     Blog post (Chinese; English in docs/en/) and figures
```

Main variant defines for `cm3_core.sv`:

| Define | Effect |
| --- | --- |
| `CM3_A_PACK` | A-operand packing |
| `CM3_ADDR_PIPE` | Address pipeline |
| `CM3_NSLOTS=4` | Four descriptor slots |
| `CM3_ARB_NOMOD` | Modulo-free arbiter |
| `CM3_MODE_2X2` | 2×2 output organization |
| `CM3_NEXT_REGS=1`, `CM3_INFLIGHT_LOOK=1` | V5 prefetch |

See [`scripts/README.md`](scripts/README.md) for how the scripts fit together. These are the archival scripts used in the study, not a one-command flow: they expect the original workspace's per-variant overlay directories, which are merged into `rtl/cm3_core.sv` here. The `model/` scripts run standalone.

## Dependencies

- O-POPE `pulp-platform/opope` at public revision `76e544b` and its Bender-locked dependencies (`fpnew`, `hci`, `hwpe-stream`, ...). The experiments ran on a local working copy recorded as `2457078a`, which is `76e544b` plus local test and evidence commits; its upstream `rtl/`, `Bender.yml` and `Bender.lock` are identical to `76e544b`, so `76e544b` gives the same build inputs.
- Verilator 5.034
- Yosys 0.33
- OpenROAD 2.0-12381 with OpenROAD-flow-scripts `6ab15b47`
- Nangate45 Open Cell Library (shipped with ORFS)

## License

- Hardware (`*.sv`): Solderpad Hardware License v0.51 ([LICENSE_HW](LICENSE_HW)).
- Software and scripts: Apache 2.0 ([LICENSE_SW](LICENSE_SW)).

`rtl/cm3_engine.sv`, `synth/cm3_engine_yosys.sv`, and `rtl/hci_*_wide_compat.sv` are modified copies of files from pulp-platform O-POPE / HCI (© ETH Zurich and University of Bologna), as noted in their headers. See [NOTICE.md](NOTICE.md).
