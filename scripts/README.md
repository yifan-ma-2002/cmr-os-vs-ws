# Scripts

These are the scripts used in the study, cleaned of machine-specific paths. They are **not** a turnkey flow: they assume the original research workspace layout, whose root is given by the environment variable `CMR_WS` (default `.`):

- `$CMR_WS/src/opope/opope`: the O-POPE checkout (public revision `76e544b`; the original runs used a local working copy, `2457078a`, with identical upstream RTL and `Bender.lock`) with `bender` dependencies resolved.
- `$CMR_WS/tools/bender`: the Bender binary.
- `CMR_VERILATOR`: path to Verilator 5.034, the pinned evidence version.

In that workspace each design variant lived in its own overlay directory (`round/overlay_v5`, `apack/rtl_overlay_apack`, `tilecnt/…`, `apipe/…`, `deep/…`). In this repository the same variants are merged into `rtl/cm3_core.sv` and selected with the defines listed in the main README, so the scripts' overlay paths, intermediate inputs (`/tmp/flist_core.f`, `ref/exploration_environment.json`, `power/wsl_out/`, `power/act/`) and `tb/frozen_fp16_reference.py`'s helper module `mechanism_model` are **not** included. The scripts document exactly how each number was produced; they will not run unmodified from a fresh clone.

| Script | Role |
|---|---|
| `scripts/run_ws_e2.py` | Build harness: takes the Bender file list from O-POPE, swaps in the HCI compat files, adds CM-R RTL/TB, and builds with Verilator. Also runs WS experiments. |
| `synth/convert.py`, `synth/synth.sh`, `synth/strip_sim.py`, `synth/parse.py` | sv2v conversion, hierarchical Yosys + ABC synthesis to Nangate45, and parsing of area/depth reports. |
| `pnr/designs/*/config.mk` | ORFS designs. The ORFS synthesis step was skipped; the flat Yosys netlist was used as `1_synth.v`. |
| `pnr/global_route_noant.diff` | Removes `check_antennas` from ORFS global route (it segfaults in this OpenROAD build); `repair_antennas` is kept. |
| `pnr/sta_power_rcx.tcl` | OpenRCX extraction → `write_spef` → `read_spef` → STA, then `report_power` with annotated activity. Without the SPEF round trip, STA in this OpenROAD build silently uses **no** wire parasitics. |
| `power/gen_cells.py` | Zero-delay Verilog models of Nangate45 cells generated from the liberty. |
| `power/run_power.py` | Builds the RTL testbench with the gate-level netlist running alongside it (`-DCM3_GL`), random FP16 data (`-DCM3_PWR_DATA`), and streams the VCD through a FIFO. |
| `power/vcdtog.cpp` | Streaming VCD toggle and duty counter (the VCD is never written to disk). |
| `power/map_activity.py` | Maps net toggles to driver pins and writes `spa <pin> <activity> <duty>` lines. |
| `power/analyze.py` | Energy per decode step and WS/OS ratios. |

Things learned the hard way with OpenROAD 2.0-12381:

1. `extract_parasitics` alone does not feed STA; write and read back a SPEF.
2. Verilator does not trace signals starting with `_` (all Yosys nets) unless given `--trace-underscore`.
3. `set_power_activity -pins` stops working when wrapped. `sta::set_power_pin_activity` works.
4. Pin activity is per clock cycle in clocked logic and per second in unclocked logic.
