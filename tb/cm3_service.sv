// Copyright 2026 Yifan Ma.
// Licensed under the Solderpad Hardware License v0.51, see LICENSE_HW.
// SPDX-License-Identifier: SHL-0.51
`include "hci_helpers.svh"
module cm3_service(input logic clk,rst_ni,clear_i, output logic service_quiet, input logic compete, output integer hwpe_count,core_count, hci_core_intf.target wide);
  import hci_package::*;
  localparam int N_MEM=16;
  hci_interconnect_ctrl_t ctrl;
  localparam hci_size_parameter_t `HCI_SIZE_PARAM(cores)='{DW:32,AW:32,BW:8,UW:1,IW:8,EW:1,EHW:0};
  localparam hci_size_parameter_t `HCI_SIZE_PARAM(dmas)=`HCI_SIZE_PARAM(cores);
  localparam hci_size_parameter_t `HCI_SIZE_PARAM(exts)=`HCI_SIZE_PARAM(cores);
  localparam hci_size_parameter_t `HCI_SIZE_PARAM(wide)='{DW:288,AW:32,BW:8,UW:1,IW:8,EW:1,EHW:0};
  localparam hci_size_parameter_t `HCI_SIZE_PARAM(banks)='{DW:32,AW:26,BW:8,UW:1,IW:8,EW:1,EHW:0};
  localparam hci_size_parameter_t `HCI_SIZE_PARAM(slow)=`HCI_SIZE_PARAM(wide);
  `HCI_INTF(slow,clk);
  `HCI_INTF_ARRAY(cores,clk,0:0); `HCI_INTF_ARRAY(dmas,clk,0:0); `HCI_INTF_ARRAY(exts,clk,0:0);  `HCI_INTF_ARRAY(banks,clk,0:N_MEM-1);
  hci_interconnect #(.N_HWPE(1),.N_CORE(1),.N_DMA(1),.N_EXT(1),.N_MEM(N_MEM),.SEL_LIC(0),.EXPFIFO(2), .`HCI_SIZE_PARAM(cores)(`HCI_SIZE_PARAM(cores)), .`HCI_SIZE_PARAM(mems)(`HCI_SIZE_PARAM(banks)), .`HCI_SIZE_PARAM(hwpe)(`HCI_SIZE_PARAM(wide))) dut(.clk_i(clk),.rst_ni(rst_ni),.clear_i(clear_i),.ctrl_i(ctrl),.cores(cores),.dma(dmas),.ext(exts),.mems(banks),.hwpe(slow));
  logic [31:0] ram[0:N_MEM-1][int unsigned];
  logic [N_MEM-1:0] bank_rv,bank_req,bank_gnt,bank_wen;
  logic [N_MEM-1:0][31:0] bank_rd,bank_wdata;
  logic [N_MEM-1:0][3:0] bank_be;
  logic [N_MEM-1:0][25:0] bank_addr;
  // S2 idealizes the ENTIRE wide service path, not just RAM latency.
  // S1 is identical to S0: the existing synchronous bank is already one cycle.
  // S3/S4 route only B/A through the ideal path; all requests share two credits.
  integer service_mode=0, outstanding=0, ideal_count=0;
  integer ideal_accepts=0,hci_accepts=0,ideal_responses=0,hci_responses=0;
  logic ideal_head=0,ideal_tail=0;
  logic [287:0] ideal_data[2];
  logic [7:0] ideal_id[2];
  logic ideal_write[2];
  logic route_ideal,ideal_push,ideal_pop,slow_pop;
  integer observed_assembly,observed_unconsumed,observed_words;
  logic [8:0] observed_accept,observed_return;
  initial begin
    void'($value$plusargs("SERVICE=%d",service_mode));
    if(service_mode<0 || service_mode>4) $fatal(1,"unsupported SERVICE (S5 variable bank-return latency is not supported)");
    $display("SERVICE_MODE S%0d ideal_capacity=2 ideal_latency=1 request_beats_per_cycle=1 response_beats_per_cycle=1",service_mode);
  end
  assign route_ideal=(service_mode==2) ||
    (service_mode==3 && wide.add>=32'h00200000 && wide.add<32'h00800000) ||
    (service_mode==4 && wide.add<32'h00200000);
  assign slow.req=wide.req && !route_ideal && outstanding<2;
  assign slow.add=wide.add; assign slow.wen=wide.wen;
  assign slow.data=wide.data; assign slow.be=wide.be;
  assign slow.id=wide.id; assign slow.user=wide.user;
  assign slow.ecc=wide.ecc; assign slow.ereq=wide.ereq;
  assign slow.r_eready=wide.r_eready;
  assign slow.r_ready=wide.r_ready;
  assign wide.gnt=(outstanding<2) && (route_ideal ? (ideal_count<2) : slow.gnt);
  assign wide.r_valid=slow.r_valid || ideal_count>0;
  assign wide.r_data=slow.r_valid ? slow.r_data : ideal_data[ideal_head];
  assign wide.r_id=slow.r_valid ? slow.r_id : ideal_id[ideal_head];
  assign wide.r_user=slow.r_valid ? slow.r_user : ideal_write[ideal_head];
  assign wide.r_opc=slow.r_valid ? slow.r_opc : '0;
  assign wide.r_ecc=slow.r_valid ? slow.r_ecc : '0;
  assign wide.egnt=slow.egnt; assign wide.r_evalid=slow.r_evalid;
  assign ideal_push=wide.req && wide.gnt && route_ideal;
  assign ideal_pop=!slow.r_valid && ideal_count>0 && wide.r_ready;
  assign slow_pop=slow.r_valid && wide.r_ready;
  assign observed_unconsumed=dut.hwpe_branch_gen.i_router.unconsumed+ideal_count;
  assign observed_assembly=int'(dut.hwpe_branch_gen.i_router.assembly_commit)+int'(ideal_push);
  assign observed_words=$countones(dut.hwpe_branch_gen.i_router.return_mask);
  assign observed_accept=dut.hwpe_branch_gen.i_router.lane_accept;
  assign observed_return=dut.hwpe_branch_gen.i_router.lane_return;
  assign service_quiet=dut.hwpe_branch_gen.i_router.fifo_gen.i_fifo.service_quiet_o && ideal_count==0 && outstanding==0;
  always @(posedge clk) begin
    if(!rst_ni||clear_i) begin
      outstanding<=0;ideal_count<=0;ideal_head<=0;ideal_tail<=0;
      ideal_accepts<=0;hci_accepts<=0;ideal_responses<=0;hci_responses<=0;
    end else begin
      assert(outstanding>=0 && outstanding<=2 && ideal_count>=0 && ideal_count<=2) else $fatal(1,"service capacity");
      assert(outstanding==observed_unconsumed) else $fatal(1,"service credit conservation");
      assert(ideal_accepts-ideal_responses==ideal_count) else $fatal(1,"ideal transaction conservation");
      assert(hci_accepts-hci_responses==dut.hwpe_branch_gen.i_router.unconsumed) else $fatal(1,"HCI transaction conservation");
      outstanding<=outstanding+int'(wide.req&&wide.gnt)-int'(wide.r_valid&&wide.r_ready);
      ideal_count<=ideal_count+int'(ideal_push)-int'(ideal_pop);
      if(slow.req&&slow.gnt) hci_accepts<=hci_accepts+1;
      if(slow_pop) hci_responses<=hci_responses+1;
      if(ideal_pop) begin ideal_head<=!ideal_head;ideal_responses<=ideal_responses+1;end
      if(ideal_push) begin
        ideal_accepts<=ideal_accepts+1;ideal_tail<=!ideal_tail;
        ideal_id[ideal_tail]<=wide.id;ideal_write[ideal_tail]<=!wide.wen;
        ideal_data[ideal_tail][287:256]<='0;
        for(int lane=0;lane<8;lane++) begin
          logic [31:0] address;
          address=wide.add+4*lane;
          ideal_data[ideal_tail][32*lane+:32]<=ram[address[5:2]][address[31:6]];
          if(!wide.wen) for(int byteidx=0;byteidx<4;byteidx++)
            if(wide.be[4*lane+byteidx]) ram[address[5:2]][address[31:6]][8*byteidx+:8]=wide.data[32*lane+8*byteidx+:8];
        end
      end
      if(service_mode!=0 && service_mode!=1 && compete) $fatal(1,"ideal service stress contention not defined");
    end
  end
    logic core_fired;
  initial begin ctrl='0;dmas[0].req=0;exts[0].req=0;end
  assign cores[0].req=compete&&!core_fired&&dut.hwpe_branch_gen.i_router.postfifo.req;
  assign cores[0].add=dut.hwpe_branch_gen.i_router.postfifo.add;
  assign cores[0].wen=1'b1; assign cores[0].data='0; assign cores[0].be='1;
  assign cores[0].r_ready=1;assign cores[0].r_eready='1;assign cores[0].ereq='0;
  assign cores[0].user='0;assign cores[0].id='0;assign cores[0].ecc='0;
  always @(posedge clk) begin
    if(!rst_ni||clear_i) begin core_fired<=0;core_count<=0;hwpe_count<=0;end
    else begin
      if(cores[0].req&&cores[0].gnt) begin core_fired<=1;core_count<=core_count+1;end
      hwpe_count<=hwpe_count+$countones(dut.hwpe_branch_gen.i_router.lane_accept);
      assert((dut.hwpe_branch_gen.i_router.lane_accept & dut.hwpe_branch_gen.i_router.accept_mask)=='0) else $fatal(1,"duplicate lane acceptance");
    end
  end
  task automatic preload(input logic [31:0] address,input logic [31:0] value);
    ram[address[5:2]][address[31:6]]=value;
  endtask
  for(genvar b=0;b<N_MEM;b++) begin: bank_model
    assign bank_req[b]=banks[b].req; assign bank_gnt[b]=banks[b].gnt; assign bank_addr[b]=banks[b].add; assign bank_wen[b]=banks[b].wen; assign bank_wdata[b]=banks[b].data; assign bank_be[b]=banks[b].be; assign banks[b].gnt=banks[b].req; assign banks[b].r_valid=bank_rv[b]; assign banks[b].r_data=bank_rd[b]; assign banks[b].r_user='0; assign banks[b].r_id='0; assign banks[b].r_opc='0; assign banks[b].r_ecc='0; assign banks[b].egnt='1; assign banks[b].r_evalid='0;
    // Simulation RAM writes are blocking to avoid whole associative-array NBA copies.
    // bank_rd RHS is sampled before the write: read-first and one-cycle return are retained.
    always @(posedge clk) begin bank_rv[b]<=banks[b].req&&banks[b].gnt; if(banks[b].req&&banks[b].gnt) begin bank_rd[b]<=ram[b][banks[b].add[25:2]]; if(!banks[b].wen) for(int k=0;k<4;k++) if(banks[b].be[k]) ram[b][banks[b].add[25:2]][8*k +:8]=banks[b].data[8*k +:8]; end end
  end

endmodule
