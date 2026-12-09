// Derived from pulp-platform/hci (Copyright ETH Zurich and University of Bologna),
// Solderpad Hardware License v0.51, see LICENSE_HW. SPDX-License-Identifier: SHL-0.51
// Modified 2026 by Yifan Ma for CM-R (wide-port / locked-lane compatibility).
/* Local compatibility router for the locked 9-lane / EXPFIFO2 experiment. */
`include "hci_helpers.svh"
module hci_router
  import hci_package::*;
#(
  parameter int unsigned FIFO_DEPTH=0,
  parameter int unsigned NB_OUT_CHAN=8,
  parameter hci_size_parameter_t `HCI_SIZE_PARAM(in)='0,
  parameter hci_size_parameter_t `HCI_SIZE_PARAM(out)='0
) (
  input logic clk_i,rst_ni,clear_i,
  hci_core_intf.target in,
  hci_core_intf.initiator out[0:NB_OUT_CHAN-1]
);
  localparam int unsigned DWH=`HCI_SIZE_GET_DW(in),AWH=`HCI_SIZE_GET_AW(in),BWH=`HCI_SIZE_GET_BW(in),UWH=`HCI_SIZE_GET_UW(in),EHW=`HCI_SIZE_GET_EHW(in),AWM=`HCI_SIZE_GET_AW(out),NB_IN_CHAN=DWH/32,LSB_COMMON_ADDR=$clog2(NB_OUT_CHAN)+2;
  logic [$clog2(NB_OUT_CHAN)-1:0] bank_offset_s;
  logic [NB_IN_CHAN-1:0] lane_accept,lane_accept_q,lane_return,accept_mask,return_mask;
  logic [DWH-1:0] lane_r_data;
  logic assembly_commit,assembly_complete,service_quiet,safe_clear;
  logic [1:0] unconsumed;
  localparam hci_size_parameter_t `HCI_SIZE_PARAM(postfifo)='{
    DW:DWH,AW:AWH,BW:BWH,UW:UWH,IW:DEFAULT_IW,EW:DEFAULT_EW,EHW:EHW};
  `HCI_INTF(postfifo,clk_i);
  localparam hci_size_parameter_t `HCI_SIZE_PARAM(virt_in)='{
    DW:32,AW:32,BW:8,UW:0,IW:0,EW:0,EHW:EHW};
  hci_core_intf #(.DW(32),.AW(32),.BW(8),.UW(0),.IW(0),.EW(0),.EHW(EHW)
`ifndef SYNTHESIS
    ,.WAIVE_RQ3_ASSERT(1'b1),.WAIVE_RQ4_ASSERT(1'b1)
`endif
  ) virt_in[0:NB_IN_CHAN-1](.clk(clk_i));
  localparam hci_size_parameter_t `HCI_SIZE_PARAM(virt_out)=`HCI_SIZE_PARAM(virt_in);
  `HCI_INTF_ARRAY(virt_out,clk_i,0:NB_OUT_CHAN-1);

  if(FIFO_DEPTH==0) begin : no_fifo_gen
    hci_core_assign i_no_fifo(.tcdm_target(in),.tcdm_initiator(postfifo));
    assign accept_mask='0; assign return_mask='0; assign assembly_commit=postfifo.req&&postfifo.gnt; assign assembly_complete=1'b0; assign unconsumed='0; assign service_quiet=1'b0;
  end else begin : fifo_gen
    hci_core_fifo #(.FIFO_DEPTH(FIFO_DEPTH),.`HCI_SIZE_PARAM(tcdm_initiator)(`HCI_SIZE_PARAM(postfifo))) i_fifo(
      .clk_i(clk_i),.rst_ni(rst_ni),.clear_i(safe_clear),.flags_o(),.tcdm_target(in),.tcdm_initiator(postfifo),
      .lane_accept_i(lane_accept),.lane_return_i(lane_return),.lane_r_data_i(lane_r_data),.assembly_wen_i(postfifo.wen),.assembly_id_i(postfifo.id),
      .accept_mask_o(accept_mask),.return_mask_o(return_mask),.assembly_commit_o(assembly_commit),.assembly_complete_o(assembly_complete),.unconsumed_o(unconsumed),.service_quiet_o(service_quiet));
  end

  assign bank_offset_s=postfifo.add[LSB_COMMON_ADDR-1:2];
  for(genvar ii=0;ii<NB_IN_CHAN;ii++) begin : virt_in_bind
    assign virt_in[ii].req=postfifo.req && !accept_mask[ii] && !assembly_complete;
    assign virt_in[ii].wen=postfifo.wen;
    assign virt_in[ii].be=postfifo.be[ii*4 +: 4];
    assign virt_in[ii].data=postfifo.data[ii*32 +: 32];
    assign virt_in[ii].user=postfifo.user; assign virt_in[ii].id=postfifo.id; assign virt_in[ii].ecc=postfifo.ecc; assign virt_in[ii].ereq=postfifo.ereq; assign virt_in[ii].r_eready=postfifo.r_eready;
    assign lane_accept[ii]=virt_in[ii].req&&virt_in[ii].gnt;
    // hci_arbiter deliberately ties its r_valid outputs low.  The frozen
    // bank contract instead makes each actual req&&gnt return exactly next
    // cycle; lane_accept_q is that per-lane return qualification.
    assign lane_return[ii]=lane_accept_q[ii];
    assign lane_r_data[ii*32 +: 32]=virt_in[ii].r_data;
    always_comb begin
      if(bank_offset_s+ii>=NB_OUT_CHAN) virt_in[ii].add={postfifo.add[AWM+$clog2(NB_OUT_CHAN)-1:LSB_COMMON_ADDR]+1,2'b0};
      else virt_in[ii].add={postfifo.add[AWM+$clog2(NB_OUT_CHAN)-1:LSB_COMMON_ADDR],2'b0};
    end
    assign virt_in[ii].r_ready=1'b1;
  end
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if(!rst_ni || safe_clear) lane_accept_q<='0;
    else lane_accept_q<=lane_accept;
  end
  assign safe_clear=clear_i&&service_quiet;
  assign postfifo.gnt=assembly_commit;
  assign postfifo.r_valid=1'b0;
  assign postfifo.r_data='0; assign postfifo.r_user='0; assign postfifo.r_id='0; assign postfifo.r_opc='0; assign postfifo.r_ecc='0;
  for(genvar ii=0;ii<NB_OUT_CHAN;ii++) begin : virt_out_bind
    assign out[ii].req=virt_out[ii].req; assign out[ii].wen=virt_out[ii].wen; assign out[ii].be=virt_out[ii].be; assign out[ii].data=virt_out[ii].data; assign out[ii].add=virt_out[ii].add;
    assign virt_out[ii].gnt=out[ii].gnt; assign virt_out[ii].r_valid=out[ii].r_valid; assign virt_out[ii].r_data=out[ii].r_data;
    assign out[ii].user='0; assign out[ii].id='0; assign out[ii].ecc='0;
  end
  hci_router_reorder #(.NB_IN_CHAN(NB_IN_CHAN),.NB_OUT_CHAN(NB_OUT_CHAN)) i_reorder(.clk_i(clk_i),.rst_ni(rst_ni),.clear_i(safe_clear),.order_i(bank_offset_s),.in(virt_in),.out(virt_out));
  if(EHW>0) begin assign postfifo.egnt='{default:{postfifo.gnt}}; assign postfifo.r_evalid='{default:{postfifo.r_evalid}}; end
  else begin assign postfifo.egnt='1; assign postfifo.r_evalid='0; end
endmodule
