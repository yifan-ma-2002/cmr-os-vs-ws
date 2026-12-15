---
title: "Choosing a Dataflow for a Small AI Accelerator: A Controlled Study from RTL to Routing and Power"
lang: en
---

<p style="text-align: right;"><a href="../" lang="zh-CN" hreflang="zh-CN">中文版</a> · English</p>

# Choosing a Dataflow for a Small AI Accelerator: A Controlled Study from RTL to Routing and Power

*Yifan Ma · December 2026 · Code and data: [GitHub repository](https://github.com/{{ site.github.repository_nwo }})*

## 1. Where the question comes from

When large models run inference on edge devices, matrix multiplication is usually handed to a small accelerator array. Such arrays have a well-known problem: they can compute faster than they can be fed. Data has to come from shared memory through a narrow port (called "the door" below), and when the door is narrow, the array spends much of its time waiting.

A common answer in the literature is a reconfigurable dataflow: the chip switches between output-stationary (OS, partial sums stay in the array) and weight-stationary (WS, weights stay in the array) and picks whichever suits the workload. The cost is also clear: more area, more complex control logic, and a heavier verification burden.

The question I wanted to answer was simple:

> When the memory door is narrow, is switching dataflows actually worth it? Or is it enough to first get operand supply (how data is delivered into the array) right?

To make the conclusions hold up, I set myself three rules:

- The array is fixed: the 8×8 FP16 outer-product array from the open-source [O-POPE](https://github.com/pulp-platform/opope) project.
- The testbench, memory model, and workload (Qwen2.5-0.5B decode) stay the same, and only one factor changes at a time.
- For every experiment, the pass/fail criteria and the prediction are frozen before it runs. If a prediction turns out wrong, it is recorded as it is, and the criteria are never changed afterwards.

![Overall architecture](../figs/fig_arch.png)

## 2. Step one: is the narrow door really the bottleneck?

I first ran a baseline experiment on the original O-POPE with its real memory system, narrowing the memory door step by step and observing how compute time changed.

![Door width vs. slowdown](../figs/fig_door.png)

The curve is clear. Above roughly 19 B/cycle, the array is essentially compute-bound, and widening the door further gives no benefit. Below that threshold, run time grows in inverse proportion to door width. At our design point the door is 10.7 B/cycle, which makes the array 1.74–1.79× slower, in line with the prediction frozen before the runs.

The premise holds: at our design point, the door really is the bottleneck.

## 3. Changing operand supply, not the dataflow

Since the bottleneck is delivering data, the first step is to make delivery solid. All of the changes below are in the OS operand-supply logic; the array itself is untouched:

| Change | Effect |
| --- | --- |
| Prefetching based on in-flight requests | 20–36% fewer cycles |
| Packing the A matrix | Each `k` step drops from 9 cycles to 8, a further 10–11% faster |
| Incremental tile counters | Removes run-time division; logic depth drops from 21 ns to 8.6 ns |
| One pipeline stage in address computation | Post-place-and-route frequency rises from about 109 MHz to about 214 MHz |
| Descriptor slots increased from 3 to 4 | Offsets the 6.2% cycle cost introduced by the pipeline stage |

**A pitfall worth recording.** When I increased the slots from 3 to 4, the frequency suddenly dropped by half. The cause turned out to be one line in the arbiter, `(rr_q + off) % (NS + 1)`:

- with `NS=3` it is modulo 4, which synthesizes to just taking the low two bits;
- with `NS=4` it becomes a 32-bit integer modulo 5, and the synthesis tool faithfully built a divider, raising logic depth from 4.7 ns to 9.4 ns.

Since both operands are less than 2×5, a single conditional subtraction is enough. A cycle-by-cycle comparison confirmed that the behavior before and after the rewrite is identical, and logic depth returned to 4.9 ns. Before changing a hardware parameter from a power of two to a non-power of two, check the code for modulo operations.

## 4. OS vs. WS under three metrics

With operand supply in place, I compared the fixed OS design against a WS design with the same array and the same memory door. The evaluation uses three metrics together:

- **Time only**: how long each decode step takes (cycles × clock period);
- **Time × area**: how much throughput the same silicon area delivers;
- **Energy**: how much energy each decode step consumes.

Frequency and area come from a complete open-source place-and-route flow (OpenROAD, through detailed routing), with wire parasitics extracted. Power comes from gate-level simulation that records the actual signal toggles, which are then passed to OpenROAD for power analysis.

| Design | Frequency | Area |
| --- | --- | --- |
| OS 1×4 (main design) | 214.3 MHz | 0.448 mm² |
| OS 2×2 (used for batch 16) | 213.4 MHz | 0.452 mm² |
| WS | 197.4 MHz | 0.555 mm² |

![WS / OS ratios](../figs/fig_ratios.png)

The figure shows WS divided by fixed OS; a value above 1 means OS is better (for batch 1–8 the OS design is the 1×4 main design, and for batch 16 it is 2×2):

- **Time only**: WS is faster only at batch 1, by 13.8%; from batch 4 on, OS catches up and then pulls ahead.
- **Time × area**: OS is better at every batch size: 1.07, 1.26, 1.51, 1.55.
- **Energy**: at batch 1, 8, and 16, where power simulation was run, OS uses less energy: 1.05, 1.44, 1.36 (no power simulation was run for batch 4).

The batch 1 result is the most interesting one. WS is clearly faster there, so why does it use more energy? The power breakdown explains it:

![Power breakdown](../figs/fig_power.png)

WS has 50% more flip-flops than OS 1×4 (63,152 vs. 42,142) and a larger clock network. The power of these two parts does not depend on the data; it is consumed whenever the chip is running. The combinational-logic power that WS saves at batch 1 does not make up for this fixed overhead, so its power is 22% higher and its energy per step ends up 5% higher.

**Conclusion: at this design point, a fixed OS design with good operand supply is no worse than WS in speed, area, or energy.** At least for an array of this size, a reconfigurable dataflow is not the first thing to invest in.

## 5. Notes on tool pitfalls

In hardware research, toolchain pitfalls often take more effort than the design itself. Here are a few, for readers who also use open-source tools:

- **Extracting parasitics does not mean they are used.** In the OpenROAD version I used, `extract_parasitics` has to be followed by `write_spef` and then `read_spef` before timing analysis actually includes wire parasitics. I missed this step at first, and the frequencies came out 5–8% too high. I only went back and found it when the numbers did not match during power analysis. That batch of data was discarded and re-measured; the real frequencies differ from the global-routing estimates by less than 2%.
- **Verilator does not trace signals whose names start with an underscore by default**, and almost every net in a Yosys netlist starts with an underscore. The first gate-level simulation captured only 12% of the nets; adding `--trace-underscore` fixed it.
- **OpenROAD's toggle-rate unit depends on the type of logic**: in clocked logic it is interpreted as toggles per cycle, and in unclocked logic as toggles per second. I only confirmed this with a small circuit of a few gates.
- **Latches the synthesis tool leaves unmapped are silently treated as black boxes by place-and-route.** The clock-gating latch in every FMA was not mapped to a standard cell, and place-and-route skipped it with a single warning line. The area impact is small (about 0.07%), but problems like this are hard to notice without reading the logs closely.

In addition, while studying the original O-POPE, I independently reproduced and localized a correctness problem related to memory stalls: within the tile hand-off window, the accumulation-control state machine advanced without waiting for its inputs, which produced wrong results. When I later checked the upstream repository, I found that the developers had already fixed it on the `pgalfano/mempool` branch in August 2026 (commit `a534d87`), but the fix had not yet been merged into the main branch. My fix is equivalent to theirs, and my stall test matrix validates that fix from a different angle: all 47 failing test configurations (of 96) now pass, and the 49 that were already correct keep exactly the same cycle counts. The lesson: before fixing something, check all of the upstream branches.

## 6. Limitations

- **Technology and sign-off**: only one open-source technology (Nangate45) at typical operating conditions was used, and these are not sign-off results; about 30 ps of hold violations remain unfixed.
- **Power methodology**:
  - The clock network is assumed to toggle all the time, so savings from clock gating are not counted. It accounts for 32–47% of total power and is the largest source of uncertainty.
  - The data is pseudo-random FP16, not real model weights and activations.
  - Gate-level simulation is zero-delay, so glitch power is not included.
- **Not covered**:
  - The access energy of the memories themselves (often the largest part in a real system);
  - Attention and the prefill phase.

All of these limitations are documented in the repository, and corrections are welcome.

## 7. Closing thoughts

The main takeaway from this project is not only the conclusion that OS beats WS here, but a way of working that lets the conclusion stand up:

- change one factor at a time;
- write down the prediction before running the experiment;
- connect the evidence from the model all the way to routing and power;
- correct mistakes openly.

If you are working on a similar small accelerator, I hope these data and notes on pitfalls save you some detours. The full code, scripts, and data are in the [GitHub repository](https://github.com/{{ site.github.repository_nwo }}).
