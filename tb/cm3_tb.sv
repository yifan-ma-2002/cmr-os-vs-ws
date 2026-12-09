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
// DUT-driven CM-3 memory model.  It accepts at most one 32B request/cycle and
// has exactly two outstanding read-return slots.  Its CSV is deliberately
// compact: one actual `advance` tag expands to the 64 contractual lane tags.
module cm3_tb;
`ifdef CM3_A_PACK
`define CM3_A_BYTES (32*((m+7)/8)*((k+1)/2))
`else
`define CM3_A_BYTES (2*k*mpad)
`endif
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
  logic response_allow; bit stress; integer read_hold=0,final_hold=0,ack_count=0,install_count=0,done_cycle,blocked_clear=0,blocked_start=0; logic probe_start,probe_clear; integer hwpe_count,core_count,install_wait;
  integer assembled_count=0,request_peak=0,response_peak=0,service_peak=0,slot_peak=0,assembly_peak=0;
  logic response_seen=0;
  logic [1:0] prev_slot_state[`CM3_NSLOTS]; integer prev_install=-1;
  function automatic bit slot_any(input int st); slot_any=0; for(int q=0;q<`CM3_NSLOTS;q++) if(dut.slots[q].state==st) slot_any=1; endfunction
  function automatic int slot_used(); slot_used=0; for(int q=0;q<`CM3_NSLOTS;q++) slot_used+=int'(dut.slots[q].state!=0); endfunction
  always @(negedge clk_i) if(rst_ni) begin
    int rq,rp,uc,used,words;
    rq=grants-assembled_count;rp=assembled_count-read_returns-ack_count;
    uc=service.observed_unconsumed;
    used=slot_used();
    words=service.observed_words;
    assert(rq>=0&&rq<=2&&rp>=0&&rp<=2&&uc>=0&&uc<=2&&uc==grants-read_returns-ack_count) else $fatal(1,"net service capacity");
    if(rq>request_peak) request_peak=rq;
    if(rp>response_peak) response_peak=rp;
    if(uc>service_peak) service_peak=uc;
    if(used>slot_peak) slot_peak=used;
    if(words>assembly_peak) assembly_peak=words;
  end
  localparam hci_size_parameter_t `HCI_SIZE_PARAM(wide)='{DW:288,AW:32,BW:8,UW:1,IW:8,EW:1,EHW:0};
  `HCI_INTF(wide,clk_i);
  cm3_service service(.clk(clk_i),.rst_ni(rst_ni),.clear_i(core_clear),.service_quiet(service_quiet),.compete(stress),.hwpe_count(hwpe_count),.core_count(core_count),.wide(wide));
  cm3_hci_bridge bridge(.start_i(start_i||probe_start),.clear_i(clear_i||probe_clear),.*);
  assign response_allow=!(stress&&((wide.r_valid&&!wide.r_user[0]&&read_hold<3)||(bridge.finish_q&&final_hold<8)));
  assign probe_start=stress&&bridge.finish_q&&!service_quiet;
  assign probe_clear=probe_start;
  logic [15:0] m_i,n_i,k_i; logic busy_o,done_o,clear_done_o;
  logic req_o,we_o; logic [31:0] addr_o; logic [255:0] wdata_o; logic [31:0] be_o;
  logic [`CM3_IDW-1:0] rd_id_o,rid_i; logic gnt_i,rvalid_i=0; logic [255:0] rdata_i;
  integer m,n,k,cycle,fd,fpfd,lfd,pause_budget,write_denies,grants,read_returns,last_grant,jobid,jobs,npad,mpad,midx,start_cycle,last_cwrite,advances,aread,bread,cread,cwrite,frozen_returns,exchange_b_freeze,read_lat,arb_idle,consecutive_grants,credit0,credit1,credit2,b_wait_pending,b_wait_flight,b_wait_returned,b_wait_unsubmitted,b_wrong_work,b_future_returned,req_stable_errors,cls_start,cls_advance,cls_drain,cls_init,cls_final,cls_cwait,cls_extdeny,cls_arbidle,cls_credit,cls_bwait,cls_await,cls_control; string name; bit pause,write_block;
  integer partial [0:262143]; integer kcount [0:262143];
  // 2026-12-03 TB extension: integer shadow is exact in FP16 only while |partial|<=2048. Once exceeded, the
  // in-TB integer comparison is skipped for that output; bit-exact FP16 checking is done by check_fp.py on the trace.
  bit inexact [0:262143]; integer inexact_outputs;
  logic [1:0] pend_valid; integer pend_due[2]; logic [`CM3_IDW-1:0] pend_id[2]; logic [1:0][255:0] pend_data;
  logic prev_req,prev_gnt,prev_we; logic [`CM3_IDW-1:0] prev_rid; logic [31:0] prev_addr,prev_be; logic [255:0] prev_wdata;
  logic need_b,b_pending,b_flight,b_returned,all_credit,port_accept,future_b_blocked;
  integer install_allocate_compete,held_checks,reason,b_reason,credit_used,exchange_cycles;
  // Codes are shared by the per-cycle trace and aggregate ledger.
  localparam START=0, ADVANCE=1, DRAIN=2, INIT=3, FINAL=4, C_WAIT=5,
    EXT_DENY=6, ARB_IDLE=7, CREDIT_WAIT=8, B_WAIT=9, A_WAIT=10, CONTROL=11;
  always_comb begin
    need_b=!dut.bv_q || dut.btile_q!=dut.tile_q || dut.bk_q!=dut.k_q;
`ifndef CM3_MODE_2X2
    need_b=need_b || dut.bh_q!=dut.phase_q[1];
`endif
    b_pending=0;b_flight=0;b_returned=0;future_b_blocked=0;
    for(int q=0;q<`CM3_NSLOTS;q++) if(dut.slots[q].flow==1 && dut.slots[q].tile==dut.tile_q && dut.slots[q].k==dut.k_q
`ifndef CM3_MODE_2X2
      && dut.slots[q].half_b==dut.phase_q[1]
`endif
    ) begin
      if(dut.slots[q].state==1)b_pending=1;
      if(dut.slots[q].state==2)b_flight=1;
      if(dut.slots[q].state==3)b_returned=1;
    end
    for(int q=0;q<`CM3_NSLOTS;q++) if(dut.slots[q].state==3 && dut.slots[q].flow==1 && dut.bv_q &&
      (dut.slots[q].tile!=dut.btile_q || dut.slots[q].k!=dut.bk_q || dut.slots[q].half_b!=dut.bh_q)) future_b_blocked=1;
    all_credit=(slot_used()==`CM3_NSLOTS);
    credit_used=slot_used();
    port_accept=!(pause && dut.exchange && dut.phase_q==2 && pause_budget<3) &&
      ((dut.wvalid_q && !(write_block && write_denies<3)) ||
       (slot_any(1) && (!pend_valid[0] || !pend_valid[1])));
    // B reason: ready=0, unsubmitted=1, pending=2, flight=3, returned=4.
    b_reason=!need_b ? 0 : b_pending ? 2 : b_flight ? 3 : b_returned ? 4 : 1;
    reason=CONTROL;
    if(start_i && dut.state_q==0) reason=START;
    else if(dut.advance && dut.issue_valid) reason=ADVANCE;
    else if(dut.state_q==6) reason=DRAIN;
    else if(dut.state_q==1) reason=INIT;
    else if(dut.state_q==7 || dut.state_q==5) reason=FINAL;
    else if(dut.state_q==3) reason=C_WAIT;
    else if(req_o && !gnt_i) reason=EXT_DENY;
    else if(!req_o && port_accept) reason=ARB_IDLE;
    else if(all_credit && dut.pick_flow>=0) reason=CREDIT_WAIT;
    else if(need_b) reason=B_WAIT;
    else if(!dut.av_q || dut.atile_q!=dut.tile_q || dut.ak_q!=dut.k_akey) reason=A_WAIT;
  end
  logic [1:0] prev_phase; logic [15:0] prev_k; logic prev_stall; logic [3:0] prev_state; logic [7:0][7:0][15:0] prev_fpu; logic [7:0][7:0][31:0] prev_bank;
`ifdef CM3_PIPE_ARB
`define CM3_PIPE_ARB_VALUE 1'b1
`else
`define CM3_PIPE_ARB_VALUE 1'b0
`endif
`ifdef CM3_MODE_2X2
  cm3_core #(.MODE_1X4(1'b0),.PIPE_ARB(`CM3_PIPE_ARB_VALUE),.B_BASE(B_BASE),.C_BASE(C_BASE)) dut(.start_i(core_start),.clear_i(core_clear),.busy_o(core_busy),.done_o(core_done),.clear_done_o(core_clear_done),.*);
`else
  cm3_core #(.MODE_1X4(1'b1),.PIPE_ARB(`CM3_PIPE_ARB_VALUE),.B_BASE(B_BASE),.C_BASE(C_BASE)) dut(.start_i(core_start),.clear_i(core_clear),.busy_o(core_busy),.done_o(core_done),.clear_done_o(core_clear_done),.*);
`endif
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
  bit general_fp;
  string input_dir;
  logic [15:0] input_a[int unsigned], input_b[int unsigned], input_c[int unsigned];
  task automatic load_general_inputs;
    integer f, count, rc, wordbits; string filename;
    for(int region=0;region<3;region++) begin
      filename=$sformatf("%s/%s.hex",input_dir,(region==0)?"A":(region==1)?"B":"C0");
      f=$fopen(filename,"r"); if(f==0) $fatal(1,"cannot open input %s",filename);
      count=(region==0)?k*mpad:(region==1)?k*npad:mpad*npad;
      for(int idx=0;idx<count;idx++) begin
        rc=$fscanf(f,"%h",wordbits);
        if(rc!=1 || wordbits<0 || wordbits>65535) $fatal(1,"invalid input word %s %0d",filename,idx);
        if(region==0) input_a[idx]=16'(wordbits);
        else if(region==1) input_b[idx]=16'(wordbits);
        else input_c[idx]=16'(wordbits);
      end
      rc=$fscanf(f,"%h",wordbits); if(rc==1) $fatal(1,"extra input words %s",filename);
      $fclose(f);
    end
  endtask
  function automatic logic [15:0] a_bits(input integer mm,kk);
    if(general_fp) return input_a[kk*mpad+mm];
    return h(av(mm,kk));
  endfunction
  function automatic logic [15:0] b_bits(input integer kk,nn);
    if(general_fp) return input_b[kk*npad+nn];
    return h(bv(kk,nn));
  endfunction
  function automatic logic [15:0] c_bits(input integer mm,nn);
    if(general_fp) return input_c[mm*npad+nn];
    return h(cv(mm,nn)+jobid);
  endfunction
  function automatic [255:0] read_beat(input [31:0] a);
    integer q,idx,mm,nn,kk,l; reg [255:0] d;
    begin d='0; q=(a>>1);
      for(l=0;l<16;l=l+1) begin idx=q+l;
        if(a>=C_BASE) begin idx=((a-C_BASE)>>1)+l; mm=idx/((n+31)/32*32); nn=idx%((n+31)/32*32); d[l*16+:16]=((mm<m&&nn<n)?c_bits(mm,nn):16'h0000); end
        else if(a>=B_BASE) begin idx=((a-B_BASE)>>1)+l; kk=idx/((n+31)/32*32); nn=idx%((n+31)/32*32); d[l*16+:16]=((kk<k&&nn<n)?b_bits(kk,nn):16'h0000); end
`ifdef CM3_A_PACK
        else begin idx=((a-32'h00100000)>>1)+l; kk=2*((idx/16)%((k+1)/2))+(idx%16)/8; mm=8*((idx/16)/((k+1)/2))+(idx%8); d[l*16+:16]=((kk<k&&mm<m)?a_bits(mm,kk):16'h0000); end
`else
        else begin idx=((a-32'h00100000)>>1)+l; kk=idx/(((m+15)/16)*16); mm=idx%(((m+15)/16)*16); d[l*16+:16]=((kk<k&&mm<m)?a_bits(mm,kk):16'h0000); end
`endif
      end read_beat=d;
    end
  endfunction
  task automatic log_write; integer l,idx,mm,nn,np; begin np=((n+31)/32)*32;
    if(addr_o<C_BASE) $fatal(1,"write outside C");
    for(l=0;l<16;l=l+1) if(be_o[2*l]||be_o[2*l+1]) begin
      idx=((addr_o-C_BASE)>>1)+l; mm=idx/np; nn=idx%np;
      if(mm>=m || nn>=n || be_o[2*l+:2]!=2'b11) $fatal(1,"invalid output byte enable");
      $fdisplay(fd,"write,%0d,%0d,,,%04x",mm,nn,wdata_o[l*16+:16]);
    end
  end endtask
  always @(posedge clk_i) if(rst_ni && (core_start || bridge.active_q)) begin
    $fdisplay(lfd,"%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",cycle,dut.tile_q,dut.k_q,dut.phase_q,dut.state_q,reason,dut.advance && dut.issue_valid,need_b,(dut.state_q==2 || dut.state_q==4) && !dut.advance && need_b,credit_used,dut.want[0],dut.want[1],dut.want[2],dut.free_slot,dut.pick_flow,dut.pick_flow>=0 && dut.free_slot<0,dut.want[1] && dut.free_slot<0,req_o,we_o,addr_o,rd_id_o,gnt_i,req_o && !gnt_i,rvalid_i,rid_i,dut.install,dut.wvalid_q,wide.r_valid && wide.r_ready && wide.r_user[0],dut.cs_q,dut.ctile_q,dut.cwrite_q,dut.bank_lock,dut.av_q,dut.atile_q,dut.ak_q,dut.bv_q,dut.btile_q,dut.bk_q,dut.bh_q,done_o,service_quiet,dut.slots[0].state,dut.slots[0].flow,dut.slots[0].tile,dut.slots[0].k,dut.slots[0].beat,dut.slots[0].half_b,dut.slots[1].state,dut.slots[1].flow,dut.slots[1].tile,dut.slots[1].k,dut.slots[1].beat,dut.slots[1].half_b);
  end
  always @(posedge clk_i) begin
    if(prev_stall && dut.state_q==prev_state) begin
      if(dut.phase_q!==prev_phase || dut.k_q!==prev_k || dut.engine.engine_to_reg_output!==prev_fpu) $fatal(1,"atomic freeze state changed");
      if(prev_state==4 && dut.engine.reg_out_data!==prev_bank) $fatal(1,"exchange bank changed while frozen");
    end
    prev_stall <= (dut.state_q==2 || dut.state_q==4) && !dut.advance; prev_state<=dut.state_q; prev_phase<=dut.phase_q; prev_k<=dut.k_q; prev_fpu<=dut.engine.engine_to_reg_output; prev_bank<=dut.engine.reg_out_data;
    cycle<=cycle+1;
    for(int ss=0;ss<`CM3_NSLOTS;ss++) begin
      if(rst_ni&&!core_clear&&dut.slots[ss].state==0 && prev_slot_state[ss]==3)
        assert(prev_install==ss) else $fatal(1,"slot freed without installation");
      if(rst_ni&&!core_clear&&dut.slots[ss].state==0 && prev_slot_state[ss]==2)
        $fatal(1,"response freed slot before installation");
      prev_slot_state[ss]<=dut.slots[ss].state;
    end
    prev_install<=dut.install;
    if(service.observed_assembly!=0) begin
      assembled_count+=service.observed_assembly;
      if(k<=32) $display("LINK_EVT cycle=%0d kind=assembled",cycle);
    end
    if(k<=32&&(|service.observed_accept || |service.observed_return))
      $display("LINK_LANES cycle=%0d accept=%h return=%h",cycle,service.observed_accept,service.observed_return);
    if(wide.r_valid) begin
      if(!response_seen&&k<=32) $display("LINK_EVT cycle=%0d kind=service_response id=%0d write=%0d",cycle,wide.r_id,wide.r_user);
      response_seen<=!wide.r_ready;
    end else response_seen<=0;
    // Reference queue only: functional returns come solely from HCI.
    if(rvalid_i) begin
      for(int q=0;q<2;q++) if(pend_valid[q] && pend_id[q]==rid_i && pend_data[q]!==rdata_i)
        $fatal(1,"CONNECTED_READ_DATA id=%0d address=%h expected=%h actual=%h",rid_i,dut.slots[rid_i].addr,pend_data[q],rdata_i);
      if(rid_i==pend_id[0] && pend_valid[0]) pend_valid[0]<=0;
      else if(rid_i==pend_id[1] && pend_valid[1]) pend_valid[1]<=0;
      else $fatal(1,"return ID is not pending");
    end
    if(rvalid_i) begin read_returns<=read_returns+1; $display("LINK_EVT cycle=%0d kind=read_return id=%0d",cycle,rid_i); end
    if(dut.install>=0) $display("LINK_EVT cycle=%0d kind=install id=%0d flow=%0d",cycle,dut.install,dut.slots[dut.install].flow);
    if(wide.r_valid&&wide.r_ready&&wide.r_user[0]) begin ack_count++; $display("LINK_EVT cycle=%0d kind=write_ack",cycle); end
    if(rst_ni&&stress) begin
      if(wide.r_valid&&!wide.r_user[0]&&!response_allow) read_hold<=read_hold+1;
      if(bridge.finish_q&&final_hold<8) final_hold<=final_hold+1;
      if(probe_clear) begin blocked_clear++; assert(!core_clear&&!clear_done_o) else $fatal(1,"busy clear escaped"); end
      if(probe_start) begin blocked_start++; assert(!core_start) else $fatal(1,"early start escaped"); end
    end
    for(int ss=0;ss<`CM3_NSLOTS;ss++) if(dut.slots[ss].state==3&&dut.install!=ss) install_wait++;
    if(dut.install>=0) begin
      install_count++;
      assert(dut.slots[dut.install].state==3) else $fatal(1,"install without returned slot");
      assert(dut.slots[dut.install].data===read_beat(dut.slots[dut.install].addr)) else $fatal(1,"install data/owner mismatch");
    end
    if(done_o) begin done_cycle=cycle; assert(service_quiet&&ack_count==cwrite) else $fatal(1,"early external completion");end
    if(core_done) $display("LINK_EVT cycle=%0d kind=core_done quiet=%0d",cycle,service_quiet);
    if(done_o) $display("LINK_EVT cycle=%0d kind=external_done quiet=%0d",cycle,service_quiet);
    if(req_o && gnt_i) begin
      grants<=grants+1; last_grant<=cycle;
      if(k<=32) $display("LINK_EVT cycle=%0d kind=entry id=%0d write=%0d addr=%h",cycle,rd_id_o,we_o,addr_o);
      if((addr_o<B_BASE && (addr_o<32'h00100000 || addr_o+31>=32'h00100000+`CM3_A_BYTES)) ||
         (addr_o>=B_BASE && addr_o<C_BASE && addr_o+31>=B_BASE+2*k*npad) ||
         (addr_o>=C_BASE && addr_o+31>=C_BASE+2*mpad*npad)) $fatal(1,"out of range memory grant");
      if(we_o) begin log_write(); cwrite<=cwrite+1; last_cwrite<=cycle; end
      else begin if(addr_o<B_BASE) aread<=aread+1; else if(addr_o<C_BASE) bread<=bread+1; else cread<=cread+1; end
      if(!we_o && (!pend_valid[0] || !pend_valid[1])) begin
        for(int q=0;q<2;q++) if(pend_valid[q] && pend_id[q]==rd_id_o) $fatal(1,"duplicate in-flight id");
        if(!pend_valid[0]) begin pend_valid[0]<=1; pend_due[0]<=cycle+read_lat; pend_id[0]<=rd_id_o; pend_data[0]<=read_beat(addr_o); end
        else begin pend_valid[1]<=1; pend_due[1]<=cycle+read_lat; pend_id[1]<=rd_id_o; pend_data[1]<=read_beat(addr_o); end
      end
    end
    // Observer: all values are sampled before NBA updates.  It never drives DUT state.
    if(prev_req && !prev_gnt) begin
      held_checks<=held_checks+1;
      if(!req_o || we_o!=prev_we || addr_o!=prev_addr || rd_id_o!=prev_rid || (we_o && (be_o!=prev_be || wdata_o!=prev_wdata))) begin
        req_stable_errors<=req_stable_errors+1; $fatal(1,"request changed or withdrew while denied");
      end
    end
    prev_req<=req_o; prev_gnt<=gnt_i; prev_we<=we_o; prev_addr<=addr_o; prev_rid<=rd_id_o; prev_be<=be_o; prev_wdata<=wdata_o;
    if(core_busy) begin
      if(!req_o && (slot_any(1) || dut.wvalid_q) && port_accept) arb_idle<=arb_idle+1;
      if(!all_credit && slot_used()==0) credit0<=credit0+1;
      else if(all_credit) credit2<=credit2+1; else credit1<=credit1+1;
      if(dut.install>=0 && dut.pick_flow>=0 && all_credit) install_allocate_compete<=install_allocate_compete+1;
      if(dut.state_q==4) exchange_cycles<=exchange_cycles+1;
      if(future_b_blocked) b_future_returned<=b_future_returned+1;
      if(prev_req && prev_gnt && req_o && gnt_i) consecutive_grants<=consecutive_grants+1;
      if((dut.state_q==2 || dut.state_q==4) && !dut.advance && need_b) begin
        if(dut.bv_q) b_wrong_work<=b_wrong_work+1;
        if(b_pending) b_wait_pending<=b_wait_pending+1;
        else if(b_flight) b_wait_flight<=b_wait_flight+1;
        else if(b_returned) b_wait_returned<=b_wait_returned+1;
        else b_wait_unsubmitted<=b_wait_unsubmitted+1;
      end
    end
    // Mutually exclusive task ledger.  This deliberately uses pre-NBA DUT
    // state and counts one category for every start..last-C-write sample.
    if(start_i && dut.state_q==0) credit0<=credit0+1;
    if((start_i && dut.state_q==0) || core_busy) begin
      case(reason)
        START: cls_start<=cls_start+1;
        ADVANCE: cls_advance<=cls_advance+1;
        DRAIN: cls_drain<=cls_drain+1;
        INIT: cls_init<=cls_init+1;
        FINAL: cls_final<=cls_final+1;
        C_WAIT: cls_cwait<=cls_cwait+1;
        EXT_DENY: cls_extdeny<=cls_extdeny+1;
        ARB_IDLE: cls_arbidle<=cls_arbidle+1;
        CREDIT_WAIT: cls_credit<=cls_credit+1;
        B_WAIT: cls_bwait<=cls_bwait+1;
        A_WAIT: cls_await<=cls_await+1;
        default: cls_control<=cls_control+1;
      endcase
      if(k<=32) $fdisplay(fd,"obs,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",cycle,req_o,gnt_i,dut.advance,dut.arb_q,reason,credit_used,b_reason);
    end
    if(pause && dut.exchange && dut.phase_q==2 && req_o && !gnt_i && pause_budget<3) pause_budget<=pause_budget+1;
    if(rvalid_i && !dut.advance && advances>0 && (dut.state_q==2 || dut.exchange)) begin
      frozen_returns<=frozen_returns+1;
      $fdisplay(fd,"frozen_return,%0d,%0d,%0d,%0d,%0d",dut.m0,dut.n0,dut.phase_q,dut.k_q,cycle);
    end
    if(dut.exchange && dut.phase_q==2 && !dut.advance &&
       (!dut.bv_q || dut.bh_q!=dut.phase_q[1] || dut.btile_q!=dut.tile_q || dut.bk_q!=dut.k_q)) begin
      exchange_b_freeze<=exchange_b_freeze+1;
      $fdisplay(fd,"freeze,%0d,%0d,%0d,%0d,%0d",dut.m0,dut.n0,dut.phase_q,dut.k_q,cycle);
    end
    if(write_block && we_o && !gnt_i && write_denies<3) write_denies<=write_denies+1;
    if(dut.advance && dut.issue_valid) begin : operand_check
      integer ii,jj,mm,nn,aa,bb;
      advances<=advances+1;
      aa=dut.phase_q/2; bb=dut.phase_q%2;
      for(ii=0;ii<8;ii=ii+1) for(jj=0;jj<8;jj=jj+1) begin
`ifdef CM3_MODE_2X2
        mm=dut.m0+2*ii+aa; nn=dut.n0+2*jj+bb;
`else
        mm=dut.m0+ii; nn=dut.n0+16*aa+2*jj+bb;
`endif
        midx=mm*npad+nn;
        if(mm<m && nn<n) begin
          if(dut.engine.ce_operands[ii][jj][0] !== a_bits(mm,dut.k_q)) $fatal(1,"A operand identity mismatch");
          if(dut.engine.ce_operands[ii][jj][1] !== b_bits(dut.k_q,nn)) $fatal(1,"B operand identity mismatch");
          if(!general_fp && !inexact[midx] && dut.engine.ce_operands[ii][jj][2] !== h(partial[midx])) $fatal(1,"feedback/C0 operand mismatch");
          if(kcount[midx] != dut.k_q) $fatal(1,"per-output k ordering mismatch");
          $fdisplay(fpfd,"fp,%0d,%0d,%0d,%0d,%04x,%04x,%04x",mm,nn,dut.k_q,dut.phase_q,dut.engine.ce_operands[ii][jj][0],dut.engine.ce_operands[ii][jj][1],dut.engine.ce_operands[ii][jj][2]);
          if(!general_fp) begin partial[midx]=partial[midx]+av(mm,dut.k_q)*bv(dut.k_q,nn); if((partial[midx]>2048 || partial[midx]<-2048) && !inexact[midx]) begin inexact[midx]=1; inexact_outputs=inexact_outputs+1; end end kcount[midx]=kcount[midx]+1;
        end
      end
      $fdisplay(fd,"advance,%0d,%0d,%0d,%0d,",dut.m0,dut.n0,dut.phase_q,dut.k_q);
    end
    if(done_o) $fdisplay(fd,"done,,,,,%0d",cycle);
  end
  initial begin
    if(!$value$plusargs("M=%d",m))m=8; if(!$value$plusargs("N=%d",n))n=32; if(!$value$plusargs("K=%d",k))k=4; if(!$value$plusargs("JOBS=%d",jobs))jobs=1; if(!$value$plusargs("READ_LAT=%d",read_lat))read_lat=4;
    if(read_lat<1 || read_lat>8) $fatal(1,"READ_LAT must be 1..8");
    if(!$value$plusargs("CASE=%s",name))name="case"; pause=$test$plusargs("PAUSE"); write_block=$test$plusargs("WRITE_BLOCK");
    stress=$test$plusargs("STRESS"); m_i=m; n_i=n; k_i=k; npad=((n+31)/32)*32; mpad=((m+15)/16)*16; cycle=0; pause_budget=0;write_denies=0;grants=0;read_returns=0;frozen_returns=0;exchange_b_freeze=0;last_grant=0;last_cwrite=0;advances=0;aread=0;bread=0;cread=0;cwrite=0;pend_valid='0;arb_idle=0;consecutive_grants=0;credit0=0;credit1=0;credit2=0;b_wait_pending=0;b_wait_flight=0;b_wait_returned=0;b_wait_unsubmitted=0;req_stable_errors=0;held_checks=0;install_allocate_compete=0;prev_req=0;prev_gnt=0;
    if(h(-16)!=16'hcc00 || h(16)!=16'h4c00 || h(-911)!=16'he31e) $fatal(1,"half encoder smoke failure");
    general_fp=$test$plusargs("GENERAL_FP");
    if(general_fp) begin
      if(jobs!=1 || !$value$plusargs("INPUT_DIR=%s",input_dir)) $fatal(1,"general FP requires JOBS=1 and INPUT_DIR");
      load_general_inputs();
    end
    repeat(3) @(negedge clk_i); rst_ni=1;
    fork begin repeat(10000000) @(posedge clk_i); $fatal(1,"CM3 watchdog"); end join_none
    for(jobid=0;jobid<jobs;jobid=jobid+1) begin
      exchange_cycles=0; read_hold=0;final_hold=0;ack_count=0;install_count=0;blocked_clear=0;blocked_start=0;install_wait=0;assembled_count=0;request_peak=0;response_peak=0;service_peak=0;slot_peak=0;assembly_peak=0;
      pause_budget=0;write_denies=0;grants=0;read_returns=0;frozen_returns=0;exchange_b_freeze=0;
      advances=0;aread=0;bread=0;cread=0;cwrite=0;arb_idle=0;consecutive_grants=0;credit0=0;credit1=0;credit2=0;b_wait_pending=0;b_wait_flight=0;b_wait_returned=0;b_wait_unsubmitted=0;b_wrong_work=0;b_future_returned=0;req_stable_errors=0;held_checks=0;install_allocate_compete=0;prev_gnt=0;cls_start=0;cls_advance=0;cls_drain=0;cls_init=0;cls_final=0;cls_cwait=0;cls_extdeny=0;cls_arbidle=0;cls_credit=0;cls_bwait=0;cls_await=0;cls_control=0;
      for(midx=0;midx<((m+15)/16)*16*npad;midx=midx+1) begin partial[midx]=cv(midx/npad,midx%npad)+jobid; kcount[midx]=0; inexact[midx]=0; end inexact_outputs=0;
      fd=$fopen($sformatf("results/raw/%s_j%0d.csv",name,jobid),"w"); if(fd==0) $fatal(1,"cannot open write CSV"); $fdisplay(fd,"event,m,n,phase,k,value_bits");
      fpfd=$fopen($sformatf("results/raw/%s_j%0d_fp.csv",name,jobid),"w");
      if(fpfd==0) $fatal(1,"cannot open FP trace");
      $fdisplay(fpfd,"event,m,n,k,phase,a_bits,b_bits,acc_bits");
      lfd=$fopen($sformatf("results/raw/%s_j%0d_lifecycle.csv",name,jobid),"w");
      if(lfd==0) $fatal(1,"cannot open lifecycle trace");
      $fdisplay(lfd,"cycle,tile,k,phase,state,reason,advance,need_b,raw_bwait,credit_used,want_a,want_b,want_c,free_slot,pick_flow,blocked_any_no_slot,blocked_b_no_slot,req,write,addr,rd_id,grant,ext_deny,return,return_id,install,write_staged,write_ack,c_state,c_owner,c_beat,bank_lock,a_valid,a_tile,a_k,b_valid,b_tile,b_k,b_half,external_done,quiet,s0_state,s0_flow,s0_tile,s0_k,s0_beat,s0_half_b,s1_state,s1_flow,s1_tile,s1_k,s1_beat,s1_half_b");
      // User-authorized sparse SRAM address space; physical bank mapping/timing unchanged.
      for(int bank=0;bank<16;bank++) service.ram[bank].delete();
      for(int region=0;region<3;region++) begin
        int baseaddr,bytes_count; logic [255:0] initbeat;
        baseaddr=(region==0)?32'h100000:(region==1)?B_BASE:C_BASE;
        bytes_count=(region==0)?`CM3_A_BYTES:(region==1)?2*k*npad:2*mpad*npad;
        for(int offs=0;offs<bytes_count;offs+=32) begin
          initbeat=read_beat(baseaddr+offs);
          for(int lane=0;lane<8;lane++) service.preload(baseaddr+offs+4*lane,initbeat[32*lane+:32]);
        end
      end
      @(negedge clk_i); start_i=1; start_cycle=cycle; @(negedge clk_i); start_i=0;
      wait(done_o); repeat(8) @(negedge clk_i);
      if(pend_valid!='0 || rvalid_i || req_o || slot_used()!=0 || dut.wvalid_q)
        $fatal(1,"not quiet before clear");
      if(grants!=aread+bread+cread+cwrite || read_returns!=aread+bread+cread) $fatal(1,"shared service not conserved");
      if(pause && (exchange_b_freeze==0 || pause_budget==0 || frozen_returns==0)) $fatal(1,"requested B/frozen return not observed");
      if(write_block && write_denies==0) $fatal(1,"write pressure not observed");
      if(hwpe_count!=9*service.hci_accepts) $fatal(1,"physical HCI service conservation");
      if(service.ideal_accepts+service.hci_accepts!=grants || service.ideal_responses+service.hci_responses!=read_returns+ack_count)
        $fatal(1,"wide service transaction conservation");
      if(stress&&core_count!=1) $fatal(1,"competition not hit");
      if(install_count!=read_returns || ack_count!=cwrite) $fatal(1,"installation/ack conservation");
      if(stress&&(read_hold<3||final_hold<8||blocked_clear==0||blocked_start==0)) $fatal(1,"stress coverage missing");
      for(int mm=0;mm<m;mm++) for(int nn=0;nn<n;nn++) begin
        int a; logic [31:0] worddata;
        a=C_BASE+2*(mm*npad+nn);
        worddata=service.ram[a[5:2]][a[31:6]];
        assert((general_fp || inexact[mm*npad+nn] || worddata[16*int'(a[1])+:16]===h(partial[mm*npad+nn])) && kcount[mm*npad+nn]==k) else $fatal(1,"final memory/order mismatch");
        if(general_fp) $fdisplay(fd,"memory,%0d,%0d,,,%04x",mm,nn,worddata[16*int'(a[1])+:16]);
      end
      $display("LINK_CAPACITY physical=%0d core=%0d install_wait=%0d request_peak=%0d response_peak=%0d unconsumed_peak=%0d slot_peak=%0d assembly_word_peak=%0d",hwpe_count,core_count,install_wait,request_peak,response_peak,service_peak,slot_peak,assembly_peak);
      $display("LINK_SUMMARY job=%0d T_external=%0d installs=%0d read_returns=%0d write_acks=%0d blocked_clear=%0d blocked_start=%0d quiet=%0d",jobid,done_cycle-start_cycle+1,install_count,read_returns,ack_count,blocked_clear,blocked_start,service_quiet);
      $display("TBEXT_SUMMARY job=%0d inexact_outputs=%0d",jobid,inexact_outputs);
      clear_i=1; @(posedge clk_i);
      if(!clear_done_o) $fatal(1,"clear not accepted");
      @(negedge clk_i);
      if(dut.av_q || dut.bv_q || dut.a_q!='0 || dut.b_q!='0 || dut.cs_q!=0 || dut.k_q!=0 || dut.phase_q!=0 ||
         dut.creq_q!=0 || slot_used()!=0 ||
         dut.engine.engine_to_reg_output!='0 || dut.engine.reg_out_data!='0) $fatal(1,"clear did not reset data/control");
      clear_i=0;
      if(credit0+credit1+credit2 != last_cwrite-start_cycle+1) $fatal(1,"credit occupancy samples != T");
      if(write_block && (held_checks==0 || install_allocate_compete==0 || credit2==0))
        $fatal(1,"requested held/credit/install competition not observed");
      if(cls_start+cls_advance+cls_drain+cls_init+cls_final+cls_cwait+cls_extdeny+cls_arbidle+cls_credit+cls_bwait+cls_await+cls_control != last_cwrite-start_cycle+1) $fatal(1,"ledger sum != T");
      $display("CM3_METRICS job=%0d T=%0d LEGACY_READ_LAT_UNUSED=%0d advances=%0d Aread=%0d Bread=%0d Cread=%0d Cwrite=%0d grants=%0d returns=%0d START=%0d ADVANCE=%0d DRAIN=%0d INIT=%0d FINAL=%0d C_WAIT=%0d EXT_DENY=%0d ARB_IDLE=%0d CREDIT_WAIT=%0d B_WAIT=%0d A_WAIT=%0d CONTROL=%0d arb_idle=%0d consecutive_grants=%0d credit0=%0d credit1=%0d credit2=%0d install_allocate_compete=%0d held_checks=%0d Bwait_pending=%0d Bwait_flight=%0d Bwait_returned=%0d Bwait_unsubmitted=%0d req_stable_errors=%0d frozen_returns=%0d exchange_b_freeze=%0d pause_denies=%0d write_denies=%0d last_cwrite=%0d start=%0d quiet=8 clear=1 Bwrong_work=%0d Bfuture_returned_blocked=%0d exchange_cycles=%0d",jobid,last_cwrite-start_cycle+1,read_lat,advances,aread,bread,cread,cwrite,grants,read_returns,cls_start,cls_advance,cls_drain,cls_init,cls_final,cls_cwait,cls_extdeny,cls_arbidle,cls_credit,cls_bwait,cls_await,cls_control,arb_idle,consecutive_grants,credit0,credit1,credit2,install_allocate_compete,held_checks,b_wait_pending,b_wait_flight,b_wait_returned,b_wait_unsubmitted,req_stable_errors,frozen_returns,exchange_b_freeze,pause_budget,write_denies,last_cwrite,start_cycle,b_wrong_work,b_future_returned,exchange_cycles);
      $fclose(fpfd); $fclose(lfd); $fclose(fd);
    end
    $finish;
  end
endmodule


