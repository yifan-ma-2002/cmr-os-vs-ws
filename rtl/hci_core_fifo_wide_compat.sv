// Derived from pulp-platform/hci (Copyright ETH Zurich and University of Bologna),
// Solderpad Hardware License v0.51, see LICENSE_HW. SPDX-License-Identifier: SHL-0.51
// Modified 2026 by Yifan Ma for CM-R (wide-port / locked-lane compatibility).
/* Local HCI FIFO copy: original FIFO2 arrays; original response skid is assembly. */
`include "hci_helpers.svh"
module hci_core_fifo
  import hwpe_stream_package::*;
  import hci_package::*;
#(
  parameter int unsigned FIFO_DEPTH = 8,
  parameter int unsigned LATCH_FIFO = 0,
  parameter hci_size_parameter_t `HCI_SIZE_PARAM(tcdm_initiator) = '0
) (
  input logic clk_i, rst_ni, clear_i,
  output flags_fifo_t flags_o,
  hci_core_intf.target tcdm_target,
  hci_core_intf.initiator tcdm_initiator,
  input logic [`HCI_SIZE_GET_DW(tcdm_initiator)/32-1:0] lane_accept_i,
  input logic [`HCI_SIZE_GET_DW(tcdm_initiator)/32-1:0] lane_return_i,
  input logic [`HCI_SIZE_GET_DW(tcdm_initiator)-1:0] lane_r_data_i,
  input logic assembly_wen_i,
  input logic [hci_package::iomsb(`HCI_SIZE_GET_IW(tcdm_initiator)):0] assembly_id_i,
  output logic [`HCI_SIZE_GET_DW(tcdm_initiator)/32-1:0] accept_mask_o,
  output logic [`HCI_SIZE_GET_DW(tcdm_initiator)/32-1:0] return_mask_o,
  output logic assembly_commit_o, assembly_complete_o,
  output logic [1:0] unconsumed_o,
  output logic service_quiet_o
);
  localparam int unsigned DW=`HCI_SIZE_GET_DW(tcdm_initiator), BW=`HCI_SIZE_GET_BW(tcdm_initiator), AW=`HCI_SIZE_GET_AW(tcdm_initiator), UW=`HCI_SIZE_GET_UW(tcdm_initiator), IW=`HCI_SIZE_GET_IW(tcdm_initiator), EW=`HCI_SIZE_GET_EW(tcdm_initiator), LANES=DW/32;
  flags_fifo_t flags_incoming, flags_outgoing;
  logic [EW+UW+IW+DW-1:0] tcdm_initiator_r_data_q;
  logic tcdm_initiator_r_valid_q;
  logic [LANES-1:0] accept_mask_q, return_mask_q;
  logic [1:0] unconsumed_q;
  logic safe_clear_i, allow_entry;
  hwpe_stream_intf_stream #(.DATA_WIDTH(UW+IW+DW+EW)) stream_incoming_push(.clk(clk_i)),stream_incoming_pop(.clk(clk_i));
  hwpe_stream_intf_stream #(.DATA_WIDTH(AW+UW+IW+DW+DW/BW+EW+1)) stream_outgoing_push(.clk(clk_i)),stream_outgoing_pop(.clk(clk_i));

  assign stream_incoming_push.data=tcdm_initiator_r_data_q;
  assign stream_incoming_push.strb='1;
  assign stream_incoming_push.valid=assembly_commit_o;
  assign tcdm_target.r_data=stream_incoming_pop.data[DW-1:0];
  if(UW>0) assign tcdm_target.r_user=stream_incoming_pop.data[DW +: UW]; else assign tcdm_target.r_user='0;
  if(IW>0) assign tcdm_target.r_id=stream_incoming_pop.data[DW+UW +: IW]; else assign tcdm_target.r_id='0;
  if(EW>0) assign tcdm_target.r_ecc=stream_incoming_pop.data[DW+UW+IW +: EW]; else assign tcdm_target.r_ecc='0;
  assign tcdm_target.r_opc='0;
  assign tcdm_target.r_valid=stream_incoming_pop.valid;
  assign stream_incoming_pop.ready=tcdm_target.r_ready;
  hwpe_stream_fifo #(.DATA_WIDTH(UW+IW+EW+DW),.FIFO_DEPTH(FIFO_DEPTH),.LATCH_FIFO(LATCH_FIFO)) i_fifo_incoming(.clk_i(clk_i),.rst_ni(rst_ni),.clear_i(safe_clear_i),.flags_o(flags_incoming),.push_i(stream_incoming_push.sink),.pop_o(stream_incoming_pop.source));

  assign stream_outgoing_push.data={tcdm_target.ecc,tcdm_target.add,tcdm_target.id,tcdm_target.user,tcdm_target.data,tcdm_target.be,tcdm_target.wen};
  assign stream_outgoing_push.strb='1;
  assign allow_entry=stream_outgoing_push.ready && (unconsumed_q<2);
  assign stream_outgoing_push.valid=tcdm_target.req && allow_entry;
  assign tcdm_target.gnt=allow_entry;
  logic [AW+UW+IW+EW+DW+DW/BW:0] stream_outgoing_pop_data;
  assign stream_outgoing_pop_data=stream_outgoing_pop.data;
  assign { >> {tcdm_initiator.ecc,tcdm_initiator.add,tcdm_initiator.id,tcdm_initiator.user,tcdm_initiator.data,tcdm_initiator.be,tcdm_initiator.wen}}=stream_outgoing_pop_data;
  assign tcdm_initiator.req=stream_outgoing_pop.valid && !tcdm_initiator_r_valid_q;
  assign tcdm_initiator.r_ready=1'b1;
  assign stream_outgoing_pop.ready=tcdm_initiator.gnt;
  hwpe_stream_fifo #(.DATA_WIDTH(AW+UW+IW+EW+DW+DW/BW+1),.FIFO_DEPTH(FIFO_DEPTH),.LATCH_FIFO(LATCH_FIFO)) i_fifo_outgoing(.clk_i(clk_i),.rst_ni(rst_ni),.clear_i(safe_clear_i),.flags_o(flags_outgoing),.push_i(stream_outgoing_push.sink),.pop_o(stream_outgoing_pop.source));

  always_ff @(posedge clk_i or negedge rst_ni) begin
    logic [LANES-1:0] return_next;
    if(!rst_ni || safe_clear_i) begin tcdm_initiator_r_data_q<='0; tcdm_initiator_r_valid_q<=0; accept_mask_q<='0; return_mask_q<='0; end
    else if(assembly_commit_o) begin tcdm_initiator_r_valid_q<=0; accept_mask_q<='0; return_mask_q<='0; end
    else begin
      if(|lane_accept_i) begin
        accept_mask_q<=accept_mask_q|lane_accept_i;
        if(accept_mask_q=='0) begin
          if(UW>0) tcdm_initiator_r_data_q[DW +: UW]<={{(UW-1){1'b0}},~assembly_wen_i};
          if(IW>0) tcdm_initiator_r_data_q[DW+UW +: IW]<=assembly_id_i;
          if(EW>0) tcdm_initiator_r_data_q[DW+UW+IW +: EW]<='0;
        end
      end
      return_next=return_mask_q|(lane_return_i&accept_mask_q&~return_mask_q);
      if(|(lane_return_i&accept_mask_q&~return_mask_q)) begin
        for(int lane=0;lane<LANES;lane++) if(lane_return_i[lane]&&accept_mask_q[lane]&&!return_mask_q[lane]) tcdm_initiator_r_data_q[lane*32 +: 32]<=lane_r_data_i[lane*32 +: 32];
        return_mask_q<=return_next;
        if(return_next=={LANES{1'b1}}) tcdm_initiator_r_valid_q<=1'b1;
      end
    end
  end
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if(!rst_ni || safe_clear_i) unconsumed_q<='0;
    else case({tcdm_target.req&&tcdm_target.gnt,tcdm_target.r_valid&&tcdm_target.r_ready})
      2'b10: unconsumed_q<=unconsumed_q+1'b1;
      2'b01: unconsumed_q<=unconsumed_q-1'b1;
      default: unconsumed_q<=unconsumed_q;
    endcase
  end
  assign accept_mask_o=accept_mask_q; assign return_mask_o=return_mask_q;
  assign assembly_complete_o=tcdm_initiator_r_valid_q;
  assign assembly_commit_o=tcdm_initiator_r_valid_q&&stream_incoming_push.ready;
  assign unconsumed_o=unconsumed_q;
  assign service_quiet_o=flags_incoming.empty&&flags_outgoing.empty&&!tcdm_initiator_r_valid_q&&(accept_mask_q=='0)&&(return_mask_q=='0)&&(unconsumed_q=='0);
  assign safe_clear_i=clear_i&&service_quiet_o;
  assign flags_o.empty=service_quiet_o; assign flags_o.full=flags_incoming.full||flags_outgoing.full; assign flags_o.almost_empty=flags_incoming.almost_empty&&flags_outgoing.almost_empty; assign flags_o.almost_full=flags_incoming.almost_full||flags_outgoing.almost_full; assign flags_o.push_pointer='0; assign flags_o.pop_pointer='0;
  if(`HCI_SIZE_GET_EHW(tcdm_initiator)>0) begin assign tcdm_initiator.ereq='{default:{tcdm_initiator.req}}; assign tcdm_target.egnt='{default:{tcdm_target.gnt}}; assign tcdm_target.r_evalid='{default:{tcdm_target.r_valid}}; assign tcdm_initiator.r_eready='{default:{tcdm_initiator.r_ready}}; end
  else begin assign tcdm_initiator.ereq='0; assign tcdm_target.egnt='1; assign tcdm_target.r_evalid='0; assign tcdm_initiator.r_eready='1; end
endmodule
