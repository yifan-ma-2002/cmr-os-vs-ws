# Results summary

`power_summary.json` holds the final numbers behind the README tables:

| Field | Contents |
|---|---|
| `period` | Minimum clock period (ns) per design, after detailed routing with OpenRCX parasitics |
| `hold` | Worst hold slack (ns) per design |
| `rows` | Per design and batch: total power and its parts (mW), leakage, energy per cycle (pJ), time and energy per decode step |
| `ratios` | WS / fixed OS for time, time × area and energy |

Designs:
- `D4N`: OS 1×4 mainline: A packing, incremental tile counters, address pipeline, 4 slots, modulo-free arbiter.
- `V52P`: OS 2×2 with address pipeline, the best OS for batch 16.
- `WSM`: the weight-stationary design (WSM v1).

The batch number is the decode batch size. Cycles per decode step come from RTL simulation of every Qwen2.5-0.5B linear-layer shape.
