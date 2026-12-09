// Copyright 2026 Yifan Ma.
// Licensed under the Solderpad Hardware License v0.51, see LICENSE_HW.
// SPDX-License-Identifier: SHL-0.51
`ifndef CM3_IDW
`define CM3_IDW 2
`endif
// WSM v1 testbench (2026-11-13). Reuses the frozen service (cm3_service), bridge (cm3_hci_bridge),
// memory image, preload, read-data reference queue, conservation checks and T_external definition
// of cm3_tb.sv; OS-specific observers are dropped and a WS FP trace is emitted for check_fp_ws.py.
module cm3_ws_tb;
`ifndef CM3_B_BASE
`define CM3_B_BASE 32'h00200000
`endif
`ifndef CM3_C_BASE
`define CM3_C_BASE 32'h00800000
`endif
  localparam logic [31:0] B_BASE = `CM3_B_BASE;
  localparam logic [31:0] C_BASE = `CM3_C_BASE;
  logic clk_i=0, rst_ni=0, start_i=0, clear_i=0;
  import hci_package::*;
  logic core_start,core_clear,core_busy,core_done,core_clear_done,service_quiet;
  logic response_allow; integer hwpe_count,core_count;
  integer ack_count=0,done_cycle,start_cycle,cycle,grants,read_returns,aread,bread,cread,cwrite,fd,fpfd,m,n,k,npad,mpad,last_cwrite,injects;
  string name;
  localparam hci_size_parameter_t `HCI_SIZE_PARAM(wide)='{DW:288,AW:32,BW:8,UW:1,IW:8,EW:1,EHW:0};
  `HCI_INTF(wide,clk_i);
  cm3_service service(.clk(clk_i),.rst_ni(rst_ni),.clear_i(core_clear),.service_quiet(service_quiet),.compete(1'b0),.hwpe_count(hwpe_count),.core_count(core_count),.wide(wide));
  cm3_hci_bridge bridge(.start_i(start_i),.clear_i(clear_i),.*);
  assign response_allow=1'b1;
  logic [15:0] m_i,n_i,k_i; logic busy_o,done_o,clear_done_o;
  logic req_o,we_o; logic [31:0] addr_o; logic [255:0] wdata_o; logic [31:0] be_o;
  logic [`CM3_IDW-1:0] rd_id_o,rid_i; logic gnt_i,rvalid_i; logic [255:0] rdata_i;
  logic [3:0] pend_valid; logic [`CM3_IDW-1:0] pend_id[4]; logic [255:0] pend_data[4];
  logic [15:0] written[int unsigned];
  cm3_ws_core #(.B_BASE(B_BASE),.C_BASE(C_BASE)) dut(.start_i(core_start),.clear_i(core_clear),.busy_o(core_busy),.done_o(core_done),.clear_done_o(core_clear_done),.*);
  always #5 clk_i=~clk_i;
  function automatic [15:0] h(input integer x);
    integer ax,e,frac; reg sign;
    begin
      if (x>15 || x<-15) begin
        sign=(x<0); ax=sign?-x:x; e=0; while((1<<(e+1))<=ax) e=e+1;
        frac=(ax-(1<<e)); if(e<=10) frac=frac<<(10-e); else frac=frac>>(e-10);
        h={sign,5'(e+15),frac[9:0]};
      end else case(x)
      0:h=16'h0000; 1:h=16'h3c00; -1:h=16'hbc00; 2:h=16'h4000; -2:h=16'hc000;
      3:h=16'h4200; -3:h=16'hc200; 4:h=16'h4400; -4:h=16'hc400; 5:h=16'h4500; -5:h=16'hc500;
      6:h=16'h4600; -6:h=16'hc600; 7:h=16'h4700; -7:h=16'hc700; 8:h=16'h4800; -8:h=16'hc800;
      9:h=16'h4880; -9:h=16'hc880; 10:h=16'h4900; -10:h=16'hc900; 11:h=16'h4980; -11:h=16'hc980;
      12:h=16'h4a00; -12:h=16'hca00; 13:h=16'h4a80; -13:h=16'hca80; 14:h=16'h4b00; -14:h=16'hcb00;
      15:h=16'h4b80; -15:h=16'hcb80; default:h=16'h0000;
    endcase
    end
  endfunction
  function automatic integer av(input integer mm,input integer kk); av=((mm+2*kk)%3)-1; endfunction
  function automatic integer bv(input integer kk,input integer nn); bv=((kk+2*nn)%3)-1; endfunction
  function automatic integer cv(input integer mm,input integer nn); cv=((7*mm+nn)%31)-15; endfunction
  function automatic [255:0] read_beat(input [31:0] a);
    integer idx,mm,nn,kk,l; reg [255:0] d;
    begin d='0;
      for(l=0;l<16;l=l+1) begin
        if(a>=C_BASE) begin idx=((a-C_BASE)>>1)+l; mm=idx/((n+31)/32*32); nn=idx%((n+31)/32*32); d[l*16+:16]=((mm<m&&nn<n)?h(cv(mm,nn)):16'h0000); end
        else if(a>=B_BASE) begin idx=((a-B_BASE)>>1)+l; kk=idx/((n+31)/32*32); nn=idx%((n+31)/32*32); d[l*16+:16]=((kk<k&&nn<n)?h(bv(kk,nn)):16'h0000); end
        else begin idx=((a-32'h00100000)>>1)+l; kk=idx/(((m+15)/16)*16); mm=idx%(((m+15)/16)*16); d[l*16+:16]=((kk<k&&mm<m)?h(av(mm,kk)):16'h0000); end
      end read_beat=d;
    end
  endfunction
  task automatic log_write; integer l,idx,mm,nn; begin
    if(addr_o<C_BASE) $fatal(1,"write outside C");
    for(l=0;l<16;l=l+1) if(be_o[2*l]||be_o[2*l+1]) begin
      idx=((addr_o-C_BASE)>>1)+l; mm=idx/npad; nn=idx%npad;
      if(mm>=m || nn>=n || be_o[2*l+:2]!=2'b11) $fatal(1,"invalid output byte enable");
      if(written.exists(mm*npad+nn)) $fatal(1,"duplicate output write %0d %0d",mm,nn);
      written[mm*npad+nn]=wdata_o[l*16+:16];
      $fdisplay(fd,"write,%0d,%0d,,,%04x",mm,nn,wdata_o[l*16+:16]);
    end
  end endtask
  // FP trace: every valid wave at every row, every in-range column.
  always @(posedge clk_i) if(rst_ni && core_busy) begin
    for(int r=0;r<8;r++) if(dut.drow[r].v) begin
      for(int c=0;c<8;c++) begin
        int nn,kk,mm;
        nn=(int'(dut.wg)*int'(dut.P)+int'(dut.drow[r].p))*16+8*int'(dut.drow[r].par)+c;
        kk=int'(dut.drow[r].kc)*8+r; mm=int'(dut.drow[r].m);
        if(nn<n) $fdisplay(fpfd,"fp,%0d,%0d,%0d,0,%04x,%04x,%04x",mm,nn,kk,dut.ops[r][c][0],dut.ops[r][c][1],dut.ops[r][c][2]);
      end
    end
  end
  always @(posedge clk_i) if(rst_ni) begin
    cycle<=cycle+1;
    if(cycle>10000000) $fatal(1,"WS watchdog");
    if(dut.inj_ok) injects<=injects+1;
    if(rvalid_i) begin
      bit hit; hit=0;
      for(int q=0;q<4;q++) if(!hit && pend_valid[q] && pend_id[q]==rid_i) begin
        hit=1; if(pend_data[q]!==rdata_i) $fatal(1,"CONNECTED_READ_DATA id=%0d",rid_i); pend_valid[q]=0;
      end
      if(!hit) $fatal(1,"return ID is not pending");
      read_returns<=read_returns+1;
    end
    if(wide.r_valid&&wide.r_ready&&wide.r_user[0]) ack_count++;
    if(done_o) begin done_cycle=cycle; assert(service_quiet&&ack_count==cwrite) else $fatal(1,"early external completion"); end
    if(req_o && gnt_i) begin
      grants<=grants+1;
      if((addr_o<B_BASE && (addr_o<32'h00100000 || addr_o+31>=32'h00100000+2*k*mpad)) ||
         (addr_o>=B_BASE && addr_o<C_BASE && addr_o+31>=B_BASE+2*k*npad) ||
         (addr_o>=C_BASE && addr_o+31>=C_BASE+2*mpad*npad)) $fatal(1,"out of range memory grant");
      if(we_o) begin log_write(); cwrite<=cwrite+1; last_cwrite<=cycle; end
      else begin
        bit put; put=0;
        if(addr_o<B_BASE) aread<=aread+1; else if(addr_o<C_BASE) bread<=bread+1; else cread<=cread+1;
        for(int q=0;q<4;q++) if(pend_valid[q] && pend_id[q]==rd_id_o) $fatal(1,"duplicate in-flight id");
        for(int q=0;q<4;q++) if(!put && !pend_valid[q]) begin put=1; pend_valid[q]=1; pend_id[q]=rd_id_o; pend_data[q]=read_beat(addr_o); end
        if(!put) $fatal(1,"reference queue overflow");
      end
    end
  end
  initial begin
    if(!$value$plusargs("M=%d",m))m=1; if(!$value$plusargs("N=%d",n))n=16; if(!$value$plusargs("K=%d",k))k=8;
    if(!$value$plusargs("CASE=%s",name))name="case";
    m_i=m; n_i=n; k_i=k; npad=((n+31)/32)*32; mpad=((m+15)/16)*16; cycle=0;
    grants=0;read_returns=0;aread=0;bread=0;cread=0;cwrite=0;pend_valid='0;injects=0;last_cwrite=0;
    repeat(3) @(negedge clk_i); rst_ni=1;
    fd=$fopen($sformatf("results/raw/%s_j0.csv",name),"w"); if(fd==0) $fatal(1,"cannot open write CSV"); $fdisplay(fd,"event,m,n,phase,k,value_bits");
    fpfd=$fopen($sformatf("results/raw/%s_j0_fp.csv",name),"w"); if(fpfd==0) $fatal(1,"cannot open FP trace");
    $fdisplay(fpfd,"event,m,n,k,phase,a_bits,b_bits,acc_bits");
    for(int bank=0;bank<16;bank++) service.ram[bank].delete();
    for(int region=0;region<3;region++) begin
      int baseaddr,bytes_count; logic [255:0] initbeat;
      baseaddr=(region==0)?32'h100000:(region==1)?B_BASE:C_BASE;
      bytes_count=(region==0)?2*k*mpad:(region==1)?2*k*npad:2*mpad*npad;
      for(int offs=0;offs<bytes_count;offs+=32) begin
        initbeat=read_beat(baseaddr+offs);
        for(int lane=0;lane<8;lane++) service.preload(baseaddr+offs+4*lane,initbeat[32*lane+:32]);
      end
    end
    @(negedge clk_i); start_i=1; start_cycle=cycle; @(negedge clk_i); start_i=0;
    wait(done_o); repeat(8) @(negedge clk_i);
    if(pend_valid!='0 || rvalid_i || req_o || dut.cur_v) $fatal(1,"not quiet before clear");
    if(grants!=aread+bread+cread+cwrite || read_returns!=aread+bread+cread) $fatal(1,"shared service not conserved");
    if(hwpe_count!=9*service.hci_accepts) $fatal(1,"physical HCI service conservation");
    if(service.ideal_accepts+service.hci_accepts!=grants || service.ideal_responses+service.hci_responses!=read_returns+ack_count)
      $fatal(1,"wide service transaction conservation");
    if(ack_count!=cwrite) $fatal(1,"write ack conservation");
    for(int mm=0;mm<m;mm++) for(int nn=0;nn<n;nn++) begin
      int a; logic [31:0] worddata;
      a=C_BASE+2*(mm*npad+nn);
      worddata=service.ram[a[5:2]][a[31:6]];
      if(!written.exists(mm*npad+nn)) $fatal(1,"missing output %0d %0d",mm,nn);
      if(worddata[16*int'(a[1])+:16]!==written[mm*npad+nn]) $fatal(1,"final memory mismatch %0d %0d",mm,nn);
    end
    $display("LINK_SUMMARY job=0 T_external=%0d read_returns=%0d write_acks=%0d quiet=%0d",done_cycle-start_cycle+1,read_returns,ack_count,service_quiet);
    $display("WS_METRICS T_external=%0d last_cwrite=%0d injects=%0d Aread=%0d Bread=%0d Cread=%0d Cwrite=%0d grants=%0d M=%0d K=%0d N=%0d P=%0d groups=%0d",
      done_cycle-start_cycle+1,last_cwrite,injects,aread,bread,cread,cwrite,grants,m,k,n,dut.P,dut.ng);
    clear_i=1; @(posedge clk_i); if(!clear_done_o) $fatal(1,"clear not accepted"); @(negedge clk_i); clear_i=0;
    $fclose(fpfd); $fclose(fd);
    $finish;
  end
endmodule
