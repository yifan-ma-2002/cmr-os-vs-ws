# Notice

This repository builds on the O-POPE outer-product GEMM engine and its dependencies from the PULP platform.

- O-POPE: https://github.com/pulp-platform/opope (public revision `76e544b`), © ETH Zurich and University of Bologna, Solderpad Hardware License v0.51 / Apache 2.0.
- HCI: https://github.com/pulp-platform/hci, © ETH Zurich and University of Bologna, Solderpad Hardware License v0.51.

Modified copies of upstream files included here:

| File | Upstream origin | Change |
|---|---|---|
| `rtl/cm3_engine.sv` | O-POPE engine | parameterized for the CM-R core |
| `synth/cm3_engine_yosys.sv` | same | Yosys-compatible rewrite (see `synth/cm3_engine_yosys.diff`) |
| `rtl/hci_router_wide_compat.sv`, `rtl/hci_router_reorder_wide_compat.sv`, `rtl/hci_core_fifo_wide_compat.sv` | HCI | wide-port / locked-lane compatibility for the locked dependency set |

All other files are original work for CM-R (© 2026 Yifan Ma). The upstream code itself, its dependencies, EDA tools and the Nangate45 library are **not** redistributed here; fetch them from their sources at the versions listed in the README.
