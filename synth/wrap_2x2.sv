// Copyright 2026 Yifan Ma.
// Licensed under the Solderpad Hardware License v0.51, see LICENSE_HW.
// SPDX-License-Identifier: SHL-0.51
// Parameter-override wrapper for the 2x2 organization (core-only synthesis). Ports pass straight through.
`ifndef CM3_IDW
`define CM3_IDW 1
`endif
module cm3_core_2x2_top (
  input logic clk_i, rst_ni, start_i, clear_i,
  input logic [15:0] m_i, n_i, k_i,
  output logic busy_o, done_o, clear_done_o,
  output logic req_o, we_o, output logic [31:0] addr_o, output logic [255:0] wdata_o, output logic [31:0] be_o,
  output logic [`CM3_IDW-1:0] rd_id_o,
  input logic gnt_i, rvalid_i, input logic [`CM3_IDW-1:0] rid_i, input logic [255:0] rdata_i
);
  cm3_core #(.MODE_1X4(1'b0), .PIPE_ARB(1'b1)) i_core (.*);
endmodule
