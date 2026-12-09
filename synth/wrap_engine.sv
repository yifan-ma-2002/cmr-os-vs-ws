// Copyright 2026 Yifan Ma.
// Licensed under the Solderpad Hardware License v0.51, see LICENSE_HW.
// SPDX-License-Identifier: SHL-0.51
// Reference: the OS FP16 compute array alone (cm3_engine with the exact parameters cm3_core uses).
module cm3_engine_synth_top import opope_pkg::*; (
  input logic clk_i, rst_ni, clk_en_i,
  input logic [7:0][15:0] x_input_i, input logic [7:0][15:0] w_input_i, input logic [15:0][15:0] y_bias_i,
  output logic [15:0][15:0] z_output_o, input cntrl_engine_t cntrl_engine_i
);
  cm3_engine #(.FpFormat(fpnew_pkg::FP16),.Height(8),.Width(8),.NumPipeRegs(4),.PipeConfig(fpnew_pkg::DISTRIBUTED),.Stallable(1'b1)) i_engine (.*);
endmodule
