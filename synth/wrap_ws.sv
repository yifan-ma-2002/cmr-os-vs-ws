// Copyright 2026 Yifan Ma.
// Licensed under the Solderpad Hardware License v0.51, see LICENSE_HW.
// SPDX-License-Identifier: SHL-0.51
// Synthesis wrapper: same parameters as the E2 testbench instantiation (cm3_ws_tb.sv).
module cm3_ws_synth_top (
  input logic clk_i, rst_ni, start_i, clear_i,
  input logic [15:0] m_i, n_i, k_i,
  output logic busy_o, done_o, clear_done_o,
  output logic req_o, we_o, output logic [31:0] addr_o, output logic [255:0] wdata_o, output logic [31:0] be_o,
  output logic [`CM3_IDW-1:0] rd_id_o,
  input logic gnt_i, rvalid_i, input logic [`CM3_IDW-1:0] rid_i, input logic [255:0] rdata_i
);
  cm3_ws_core #(.B_BASE(32'h00200000), .C_BASE(`CM3_C_BASE)) i_core (.*);
endmodule
