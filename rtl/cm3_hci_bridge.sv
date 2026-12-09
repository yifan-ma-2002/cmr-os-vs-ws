// Copyright 2026 Yifan Ma.
// Licensed under the Solderpad Hardware License v0.51, see LICENSE_HW.
// SPDX-License-Identifier: SHL-0.51
`ifndef CM3_NSLOTS
`define CM3_NSLOTS 2
`endif
`ifndef CM3_NEXT_REGS
`define CM3_NEXT_REGS 0
`endif
`ifndef CM3_IDW
`define CM3_IDW ((`CM3_NSLOTS>2)?2:1)
`endif
`include "hci_helpers.svh"
// Payload-free connection. Existing HCI user bit distinguishes write replies.
module cm3_hci_bridge(
  input logic clk_i,rst_ni,start_i,clear_i,core_busy,core_done,core_clear_done,
  output logic core_start,core_clear,busy_o,done_o,clear_done_o,
  input logic req_o,we_o,
  input logic [`CM3_IDW-1:0] rd_id_o,
  input logic [31:0] addr_o,be_o,
  input logic [255:0] wdata_o,
  output logic gnt_i,rvalid_i,
  output logic [`CM3_IDW-1:0] rid_i,
  output logic [255:0] rdata_i,
  input logic service_quiet,response_allow,
  hci_core_intf.initiator wide
);
  logic active_q,finish_q,armed_q;
  assign core_start=start_i&&!clear_i&&!active_q&&armed_q&&service_quiet;
  assign core_clear=clear_i&&!active_q&&service_quiet;
  assign clear_done_o=core_clear_done;
  assign busy_o=active_q;
  assign done_o=active_q&&finish_q&&!core_busy&&service_quiet;
  assign wide.req=req_o;
  assign wide.add=addr_o;
  assign wide.wen=!we_o;
  assign wide.data={32'b0,wdata_o};
  assign wide.be=we_o?{4'b0,be_o}:36'hfffffffff;
  assign wide.id={{(8-`CM3_IDW){1'b0}},rd_id_o};
  assign wide.user=we_o;
  assign wide.ecc='0;
  assign wide.ereq='0;
  assign wide.r_eready='1;
  assign wide.r_ready=response_allow;
  assign gnt_i=wide.gnt;
  assign rvalid_i=wide.r_valid&&wide.r_ready&&!wide.r_user[0];
  assign rid_i=wide.r_id[`CM3_IDW-1:0];
  assign rdata_i=wide.r_data[255:0];
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if(!rst_ni) begin active_q<=0;finish_q<=0;armed_q<=1;end
    else begin
      if(core_clear) armed_q<=1;
      if(core_start) begin active_q<=1;finish_q<=0;armed_q<=0;end
      if(core_done) finish_q<=1;
      if(done_o) begin active_q<=0;finish_q<=0;end
      assert(!(done_o&&!service_quiet));
      assert(!(core_clear&&active_q));
    end
  end
endmodule
