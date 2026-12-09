// Copyright 2026 Yifan Ma.
// Licensed under the Solderpad Hardware License v0.51, see LICENSE_HW.
// SPDX-License-Identifier: SHL-0.51
`ifndef CM3_NSLOTS
`define CM3_NSLOTS 2
`endif
`ifndef CM3_NEXT_REGS
`define CM3_NEXT_REGS 0
`endif
`ifndef CM3_INFLIGHT_LOOK
`define CM3_INFLIGHT_LOOK 0
`endif
`ifdef CM3_A_PACK
`define CM3_A_PACK_VALUE 1'b1
`else
`define CM3_A_PACK_VALUE 1'b0
`endif
`ifndef CM3_IDW
`define CM3_IDW ((`CM3_NSLOTS>2)?2:1)
`endif
// Fixed-shape CM-3 core. Payload storage: A32+B32+C512+read64+write32 bytes.
// Original engine, accumulator and real FP16 FPU are retained. All external
// reads reserve a response slot before request; a CM3_RETURNED slot is not a bank.
module cm3_core import opope_pkg::*; #(
  parameter bit MODE_1X4 = 1'b1,
  parameter logic [31:0] B_BASE = 32'h00200000,
  parameter logic [31:0] C_BASE = 32'h00800000,
  // 0 preserves CM-3's registered arbitration bubble; 1 selects a ready
  // owner combinationally and only registers it after a denied request.
  parameter bit PIPE_ARB = 1'b0
)(
  input logic clk_i, rst_ni, start_i, clear_i,
  input logic [15:0] m_i,n_i,k_i,
  output logic busy_o,done_o,clear_done_o,
  output logic req_o,we_o,
  output logic [31:0] addr_o,
  output logic [255:0] wdata_o,
  output logic [31:0] be_o,
  output logic [`CM3_IDW-1:0] rd_id_o,
  input logic gnt_i,rvalid_i,
  input logic [`CM3_IDW-1:0] rid_i,
  input logic [255:0] rdata_i
);
  localparam int TH=MODE_1X4?8:16, TW=MODE_1X4?32:16;
  localparam int CM3_IDLE=0,CM3_COLD=1,CM3_RUN=2,CM3_WAIT_NEXT=3,CM3_SWAP=4,CM3_WAIT_DRAIN=5,CM3_DRAIN=6,CM3_FINAL=7;
  localparam int CM3_EMPTY=0,CM3_LOAD=1,CM3_READY=2,CM3_RESULT=3;
  localparam int CM3_FREE=0,CM3_PENDING=1,CM3_FLIGHT=2,CM3_RETURNED=3;
  typedef struct packed {
    logic [1:0] state;
    logic [1:0] flow;
    logic [31:0] tile,k,beat,addr;
    logic half_b;
    logic [7:0] seq;
    logic [255:0] data;
  } slot_t;
  slot_t slots[`CM3_NSLOTS];
`ifdef CM3_ADDR_PIPE
  // CM-R 2026-12-08 candidate: one pipeline register between the allocation decision and the
  // read-address computation. A newly allocated descriptor becomes requestable one cycle later.
  localparam bit ADDR_PIPE=1'b1;
`else
  localparam bit ADDR_PIPE=1'b0;
`endif
  logic [`CM3_NSLOTS-1:0] aok_q;          // descriptor address valid (always 1 when ADDR_PIPE=0)
  logic ap_v_q; int ap_s_q, ap_f_q; logic [31:0] ap_t_q, ap_k_q, ap_b_q; logic ap_h_q;
  localparam int NS=`CM3_NSLOTS, WOWN=`CM3_NSLOTS;  // write owner index = NS
  int state_q,cs_q;
  int unsigned m_q,n_q,ksize_q,mpad_q,npad_q,nt_q,tiles_q;
  int unsigned tile_q,k_q;
  logic [1:0] phase_q;
  int unsigned ctile_q,creq_q,cinstall_q,cwrite_q;
  logic [255:0] a_q,b_q;
  logic av_q,bv_q;
  // F-14s next-operand registers (only used when `CM3_NEXT_REGS!=0)
  logic [255:0] an_q,bn_q; logic anv_q,bnv_q; int unsigned antile_q,ank_q,bntile_q,bnk_q; logic bnh_q;
  localparam bit NEXT=(`CM3_NEXT_REGS!=0);
  localparam bit INFL=(`CM3_INFLIGHT_LOOK!=0);
  // A packing (1x4 only): one A item = one k pair; A beat = [k even rows 0..7 | k odd rows 0..7] of an 8-row block.
  localparam bit APACK=`CM3_A_PACK_VALUE && MODE_1X4;
  int unsigned kpair_q;
  int unsigned a_klim, k_akey;
  assign a_klim=APACK?kpair_q:ksize_q;
  assign k_akey=APACK?(k_q/2):k_q;
  logic [7:0] seqc_q[2];
  int infl_held[2]; int infl_young[2]; int infl_old[2];
  logic a_cons,b_cons,a_inst,b_inst;
  int unsigned abt,abk,bbt,bbk; logic bbh;
  int unsigned atile_q,ak_q,btile_q,bk_q;
  logic bh_q;
  logic wvalid_q;
  logic [255:0] wd_q;
  logic [31:0] wa_q,wb_q;
  int arb_q,arb_sel,rr_q,flow_rr_q;
  // CM-R 2026-12-09: CM3_ARB_NOMOD replaces the round-robin '%' on 32-bit ints by a single conditional
  // subtract. Exact under the invariants s in [0, 2m) (rr_q, arb_sel in [0, NS]; flow_rr_q, pick_flow in [0, 2]).
  function automatic int wrapm(input int s, input int m);
`ifdef CM3_ARB_NOMOD
    return (s >= m) ? s - m : s;
`else
    return s % m;
`endif
  endfunction
  int install,free_slot,pick_flow;
  logic [2:0] want;
  int unsigned dt[3],dk[3],db[3];
  logic dh[3];
  int unsigned desired_tile,desired_k;
  int unsigned m0,n0;
  logic advance,issue_valid,exchange,final_drain,bank_lock;
  logic clear_accept;
  logic armed_q;
  logic [7:0][15:0] x_vec,w_vec;
  logic [15:0][15:0] y_vec,z_vec;
  cntrl_engine_t ctrl;

  // 2026-12-08 tile counter: (ti_q, tj_q) = (tile_q / nt_q, tile_q % nt_q) kept incrementally; no runtime division.
  // Every caller asks for a tile within [tile_q-1, tile_q+2] (checked by the TARGET_VERILATOR assertions below),
  // so the row/column of tile t follows from at most one backward or two forward wraps of the column counter.
  int unsigned ti_q, tj_q;
  function automatic void tile_rc(input int unsigned t, output int unsigned row, output int unsigned col);
    int i, j;
    if(nt_q==0) begin row=0; col=0; return; end
    i=int'(ti_q); j=int'(tj_q)+(int'(t)-int'(tile_q));
    if(j<0) begin j+=int'(nt_q); i-=1; end
    if(j>=int'(nt_q)) begin j-=int'(nt_q); i+=1; end
    if(j>=int'(nt_q)) begin j-=int'(nt_q); i+=1; end
    row=int'(i)*TH; col=int'(j)*TW;
  endfunction
  function automatic int unsigned tile_m(input int unsigned t);
    int unsigned r,c; tile_rc(t,r,c); return r;
  endfunction
  function automatic int unsigned tile_n(input int unsigned t);
    int unsigned r,c; tile_rc(t,r,c); return c;
  endfunction
  function automatic logic [31:0] read_addr(input int f,t,k,b,input logic h);
    int row,col;
    row=tile_m(t); col=tile_n(t);
    if(f==0) return APACK?(32'h100000+32*((row/8)*kpair_q+k)):(32'h100000+2*(k*mpad_q+(row/16)*16));
    if(f==1) return B_BASE+2*(k*npad_q+col+(MODE_1X4?16*int'(h):0));
    row += MODE_1X4?(b/2):(2*(b/2)+(b%2));
    col += MODE_1X4?16*(b%2):0;
    return C_BASE+2*(row*npad_q+col);
  endfunction
  function automatic logic [31:0] write_mask(input int t,b);
    logic [31:0] mask;
    int row,col;
    row=tile_m(t)+(MODE_1X4?(b/2):(2*(b/2)+(b%2)));
    col=tile_n(t)+(MODE_1X4?16*(b%2):0);
    mask='0;
    for(int l=0;l<16;l++) if(row<m_q && col+l<n_q) mask[2*l+:2]=2'b11;
    return mask;
  endfunction

  assign busy_o=(state_q!=CM3_IDLE);
  logic all_free;
  always_comb begin all_free=1; for(int s=0;s<NS;s++) if(slots[s].state!=CM3_FREE) all_free=0; end
  assign clear_accept=clear_i && !busy_o && all_free && !wvalid_q && arb_q==-1;
  assign clear_done_o=clear_accept;
  assign m0=tile_m(tile_q);
`ifdef TARGET_VERILATOR
  always_ff @(posedge clk_i) if(rst_ni) begin
    assert(nt_q==0 || (ti_q==tile_q/nt_q && tj_q==tile_q%nt_q)) else $fatal(1,"tile counter mismatch");
    if(free_slot>=0 && pick_flow>=0 && busy_o)
      assert(int'(dt[pick_flow])-int'(tile_q)>=-1 && int'(dt[pick_flow])-int'(tile_q)<=2) else $fatal(1,"read tile outside [-1,+2]");
    if(cs_q==CM3_RESULT && !wvalid_q && !bank_lock)
      assert(int'(ctile_q)-int'(tile_q)>=-1 && int'(ctile_q)-int'(tile_q)<=2) else $fatal(1,"write tile outside [-1,+2]");
  end
`endif
  assign n0=tile_n(tile_q);
  assign exchange=(state_q==CM3_SWAP);
  assign final_drain=(state_q==CM3_DRAIN);
  assign bank_lock=exchange || final_drain || ((state_q==CM3_RUN) && k_q==0);
  assign advance=final_drain || ((state_q==CM3_RUN || exchange) && av_q && bv_q &&
    atile_q==tile_q && ak_q==k_akey && btile_q==tile_q && bk_q==k_q &&
    (!MODE_1X4 || bh_q==phase_q[1]));
  assign issue_valid=advance && !final_drain;

  // PIPE_ARB=1 chooses only an already existing PENDING descriptor or write
  // slot.  A denial latches that owner in arb_q, so every request field stays
  // stable until its grant; PIPE_ARB=0 retains the historical registered pick.
  always_comb begin
    arb_sel=arb_q;
    if(PIPE_ARB && arb_q==-1) begin
      for(int off=NS;off>=0;off--) begin
        if(wrapm(rr_q+off,NS+1)==WOWN) begin if(wvalid_q) arb_sel=WOWN; end
        else if(slots[wrapm(rr_q+off,NS+1)].state==CM3_PENDING && aok_q[wrapm(rr_q+off,NS+1)]) arb_sel=wrapm(rr_q+off,NS+1);
      end
    end
  end

  // One stable arbitration owner until grant, covering both read and write.
  always_comb begin
    req_o=1'b0; we_o=1'b0; addr_o='0; wdata_o='0; be_o='1; rd_id_o=1'b0;
    if(arb_sel==WOWN) begin
      req_o=wvalid_q; we_o=1'b1; addr_o=wa_q; wdata_o=wd_q; be_o=wb_q;
    end else if(arb_sel>=0 && arb_sel<NS) begin
      req_o=(slots[arb_sel].state==CM3_PENDING) && aok_q[arb_sel]; addr_o=slots[arb_sel].addr;
      rd_id_o=arb_sel[`CM3_IDW-1:0];
    end
  end

  // Determine the current need and at most one look-ahead operand per flow.
  // Never prefetch beyond the next tile's first operand while waiting for C.
  always_comb begin
    desired_tile=tile_q; desired_k=k_q;
    if(state_q==CM3_WAIT_NEXT) begin desired_tile=tile_q+1; desired_k=0; end
    want='0;
    for(int f=0;f<3;f++) begin dt[f]=desired_tile; dk[f]=desired_k; db[f]=0; dh[f]=0; end
    if(APACK) dk[0]=desired_k/2;
    if(state_q==CM3_COLD || state_q==CM3_RUN || state_q==CM3_WAIT_NEXT || state_q==CM3_SWAP) begin
      want[0]=!av_q;
      abt=(NEXT && anv_q)?antile_q:atile_q; abk=(NEXT && anv_q)?ank_q:ak_q;
      if(av_q && atile_q==tile_q && (state_q==CM3_RUN || state_q==CM3_SWAP)) begin
        dt[0]=abt; dk[0]=abk+1;
        if(dk[0]>=a_klim) begin dt[0]=abt+1; dk[0]=0; end
        want[0]=(dt[0]<tiles_q);
      end
      want[1]=!bv_q;
      dh[1]=MODE_1X4 && (state_q!=CM3_WAIT_NEXT) && phase_q[1];
      bbt=(NEXT && bnv_q)?bntile_q:btile_q; bbk=(NEXT && bnv_q)?bnk_q:bk_q; bbh=(NEXT && bnv_q)?bnh_q:bh_q;
      if(bv_q && btile_q==tile_q && (state_q==CM3_RUN || state_q==CM3_SWAP)) begin
        dt[1]=bbt; dk[1]=bbk; dh[1]=0;
        if(MODE_1X4 && !bbh) dh[1]=1;
        else begin
          dk[1]=bbk+1;
          if(dk[1]>=ksize_q) begin dt[1]=bbt+1; dk[1]=0; end
        end
        want[1]=(dt[1]<tiles_q);
      end
    end
    if(cs_q==CM3_LOAD && creq_q<16 && !bank_lock) begin
      want[2]=1; dt[2]=ctile_q; dk[2]=0; db[2]=creq_q;
    end
    if(INFL && (state_q==CM3_RUN || state_q==CM3_SWAP)) begin
      for(int f=0;f<2;f++) begin
        int unsigned bt,bk; logic bh,hb; int age,best;
        infl_held[f]=0; infl_young[f]=-1; best=256; hb=0; bt=0; bk=0; bh=0;
        for(int s=0;s<NS;s++) if(slots[s].state!=CM3_FREE && slots[s].flow==f) begin
          infl_held[f]++; age=int'(8'(seqc_q[f]-slots[s].seq));
          if(age<best) begin best=age; infl_young[f]=s; end
        end
        if(f==0) infl_held[f]+=int'(av_q)+int'(NEXT && anv_q); else infl_held[f]+=int'(bv_q)+int'(NEXT && bnv_q);
        if(infl_young[f]>=0) begin hb=1; bt=slots[infl_young[f]].tile; bk=slots[infl_young[f]].k; bh=slots[infl_young[f]].half_b; end
        else if(f==0 && NEXT && anv_q) begin hb=1; bt=antile_q; bk=ank_q; bh=0; end
        else if(f==0 && av_q) begin hb=1; bt=atile_q; bk=ak_q; bh=0; end
        else if(f==1 && NEXT && bnv_q) begin hb=1; bt=bntile_q; bk=bnk_q; bh=bnh_q; end
        else if(f==1 && bv_q) begin hb=1; bt=btile_q; bk=bk_q; bh=bh_q; end
        if(hb) begin
          want[f]=0;
          if(bt==tile_q && infl_held[f] < (NEXT?2:1)+1) begin
            want[f]=1; dt[f]=bt; dk[f]=bk; dh[f]=0;
            if(f==1 && MODE_1X4 && !bh) dh[f]=1;
            else begin dk[f]=bk+1; if(dk[f]>=((f==0)?a_klim:ksize_q)) begin dt[f]=bt+1; dk[f]=0; end end
          end
        end
      end
    end
    for(int f=0;f<3;f++) begin
      if(dt[f]>=tiles_q) want[f]=0;
      for(int s=0;s<NS;s++) if(slots[s].state!=CM3_FREE && slots[s].flow==f &&
        slots[s].tile==dt[f] && slots[s].k==dk[f] && slots[s].half_b==dh[f] && slots[s].beat==db[f]) want[f]=0;
    end
    for(int f=0;f<2;f++) begin
      int age,worst; infl_old[f]=-1; worst=-1;
      for(int s=0;s<NS;s++) if(slots[s].state!=CM3_FREE && slots[s].flow==f) begin
        age=int'(8'(seqc_q[f]-slots[s].seq)); if(age>worst) begin worst=age; infl_old[f]=s; end
      end
    end
    free_slot=-1; install=-1; pick_flow=-1;
    for(int s=NS-1;s>=0;s--) begin
      if(slots[s].state==CM3_FREE) free_slot=s;
      if(slots[s].state==CM3_RETURNED &&
        ((slots[s].flow==0 && (!av_q || (NEXT && !anv_q)) && (!INFL || infl_old[0]==s)) ||
         (slots[s].flow==1 && (!bv_q || (NEXT && !bnv_q)) && (!INFL || infl_old[1]==s)) ||
         (slots[s].flow==2 && cs_q==CM3_LOAD && !bank_lock))) install=s;
    end
    for(int off=2;off>=0;off--) if(want[wrapm(flow_rr_q+off,3)]) pick_flow=wrapm(flow_rr_q+off,3);
  end

  always_comb begin
    ctrl='0; ctrl.same_fmt=1'b1; ctrl.reg_enable=advance;
    ctrl.in_valid=issue_valid; ctrl.in_ready=issue_valid;
    ctrl.y_bias_selector=(state_q==CM3_RUN && k_q==0)||exchange;
    ctrl.acc_input_selector=exchange||final_drain;
    ctrl.z_read_reg_index=phase_q;
    ctrl.reg_write_to_engine=phase_q;
    ctrl.y_write_row_index='0; ctrl.y_write_reg_index='0;
    y_vec='0;
    if(install>=0 && slots[install].flow==2) begin
      ctrl.y_in_valid=1;
      ctrl.external_loading=1;
      ctrl.y_write_row_index=slots[install].beat/2;
      ctrl.y_write_reg_index=2*(slots[install].beat%2);
      y_vec=slots[install].data;
    end
    if(cs_q==CM3_RESULT && !bank_lock) begin
      ctrl.z_read_row_index=cwrite_q/2;
      ctrl.z_read_reg_index=2*(cwrite_q%2);
    end
    for(int i=0;i<8;i++) begin
      x_vec[i]=a_q[16*(APACK?(8*int'(k_q%2)+i):MODE_1X4?(int'(m0%16)+i):(2*i+int'(phase_q[1])))+:16];
      w_vec[i]=b_q[16*(2*i+int'(phase_q[0]))+:16];
    end
    if(final_drain) begin x_vec='0; w_vec='0; end
  end

  assign a_cons=issue_valid && phase_q==3 && (!APACK || k_q%2==1 || k_q+1==ksize_q);
  assign b_cons=issue_valid && (phase_q==3 || (MODE_1X4 && phase_q==1));
  assign a_inst=(install>=0) && (slots[install].flow==0);
  assign b_inst=(install>=0) && (slots[install].flow==1);
  cm3_engine #(.FpFormat(fpnew_pkg::FP16),.Height(8),.Width(8),
    .NumPipeRegs(4),.PipeConfig(fpnew_pkg::DISTRIBUTED),.Stallable(1'b1)) engine (
    .clk_i(clk_i),.rst_ni(rst_ni && !clear_accept),.clk_en_i(advance),
    .x_input_i(x_vec),.w_input_i(w_vec),.y_bias_i(y_vec),.z_output_o(z_vec),.cntrl_engine_i(ctrl)
  );

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if(!rst_ni) begin
      state_q<=CM3_IDLE; cs_q<=CM3_EMPTY; done_o<=0;armed_q<=1;
      m_q<=0;n_q<=0;ksize_q<=0;kpair_q<=0;mpad_q<=0;npad_q<=0;nt_q<=0;tiles_q<=0;
      tile_q<=0;k_q<=0;phase_q<=0;ctile_q<=0;creq_q<=0;cinstall_q<=0;cwrite_q<=0;ti_q<=0;tj_q<=0;
      a_q<='0;b_q<='0;av_q<=0;bv_q<=0;atile_q<=0;ak_q<=0;btile_q<=0;bk_q<=0;bh_q<=0;
      wvalid_q<=0;wd_q<='0;wa_q<=0;wb_q<=0;arb_q<=-1;rr_q<=0;flow_rr_q<=0;
      for(int s=0;s<NS;s++) slots[s]<='0;
      aok_q<='1; ap_v_q<=0; ap_s_q<=0; ap_f_q<=0; ap_t_q<=0; ap_k_q<=0; ap_b_q<=0; ap_h_q<=0;
      an_q<='0;bn_q<='0;anv_q<=0;bnv_q<=0;antile_q<=0;ank_q<=0;bntile_q<=0;bnk_q<=0;bnh_q<=0;
      seqc_q[0]<=0;seqc_q[1]<=0;
    end else if(clear_accept) begin
      state_q<=CM3_IDLE;cs_q<=CM3_EMPTY;done_o<=0;armed_q<=1;
      m_q<=0;n_q<=0;ksize_q<=0;kpair_q<=0;mpad_q<=0;npad_q<=0;nt_q<=0;tiles_q<=0;
      tile_q<=0;k_q<=0;phase_q<=0;ctile_q<=0;creq_q<=0;cinstall_q<=0;cwrite_q<=0;ti_q<=0;tj_q<=0;
      a_q<='0;b_q<='0;av_q<=0;bv_q<=0;atile_q<=0;ak_q<=0;btile_q<=0;bk_q<=0;bh_q<=0;
      wvalid_q<=0;wd_q<='0;wa_q<=0;wb_q<=0;arb_q<=-1;rr_q<=0;flow_rr_q<=0;
      for(int s=0;s<NS;s++) slots[s]<='0;
      aok_q<='1; ap_v_q<=0; ap_s_q<=0; ap_f_q<=0; ap_t_q<=0; ap_k_q<=0; ap_b_q<=0; ap_h_q<=0;
      an_q<='0;bn_q<='0;anv_q<=0;bnv_q<=0;antile_q<=0;ank_q<=0;bntile_q<=0;bnk_q<=0;bnh_q<=0;
      seqc_q[0]<=0;seqc_q[1]<=0;
    end else begin
      done_o<=0;
      if(start_i && state_q==CM3_IDLE) begin
        assert(armed_q && m_i>0 && n_i>0 && k_i>0) else $fatal(1,"start requires clear and nonzero shape");
        armed_q<=0;
        state_q<=CM3_COLD;cs_q<=CM3_LOAD;m_q<=m_i;n_q<=n_i;ksize_q<=k_i;kpair_q<=(int'(k_i)+1)/2;
        mpad_q<=((int'(m_i)+15)/16)*16;npad_q<=((int'(n_i)+31)/32)*32;
        nt_q<=(int'(n_i)+TW-1)/TW;
        tiles_q<=((int'(m_i)+TH-1)/TH)*((int'(n_i)+TW-1)/TW);
        tile_q<=0;k_q<=0;phase_q<=0;ctile_q<=0;creq_q<=0;cinstall_q<=0;cwrite_q<=0;ti_q<=0;tj_q<=0;
      end
      if(!PIPE_ARB && arb_q==-1) begin
        // Round-robin across the two reserved read descriptors and write slot.
        for(int off=NS;off>=0;off--) begin
          if(wrapm(rr_q+off,NS+1)==WOWN) begin if(wvalid_q) arb_q<=WOWN; end
          else if(slots[wrapm(rr_q+off,NS+1)].state==CM3_PENDING && aok_q[wrapm(rr_q+off,NS+1)]) arb_q<=wrapm(rr_q+off,NS+1);
        end
      end
      if(req_o && !gnt_i && PIPE_ARB && arb_q==-1) arb_q<=arb_sel;
      if(req_o && gnt_i) begin
        arb_q<=-1;rr_q<=wrapm(arb_sel+1,NS+1);
        if(we_o) begin
          wvalid_q<=0;
          if(cwrite_q==15) begin
            cwrite_q<=0;
            if(state_q==CM3_FINAL) begin state_q<=CM3_IDLE;cs_q<=CM3_EMPTY;done_o<=1; end
            else if(tile_q+1<tiles_q) begin
              cs_q<=CM3_LOAD;ctile_q<=tile_q+1;creq_q<=0;cinstall_q<=0;
            end else cs_q<=CM3_EMPTY;
          end else cwrite_q<=cwrite_q+1;
        end else slots[arb_sel].state<=CM3_FLIGHT;
      end
      if(rvalid_i) begin
        assert(slots[rid_i].state==CM3_FLIGHT) else $fatal(1,"response without reserved CM3_FLIGHT");
        slots[rid_i].state<=CM3_RETURNED;slots[rid_i].data<=rdata_i;
      end
      if(ADDR_PIPE && ap_v_q) begin
        slots[ap_s_q].addr<=read_addr(ap_f_q,ap_t_q,ap_k_q,ap_b_q,ap_h_q);
        aok_q[ap_s_q]<=1'b1; ap_v_q<=1'b0;
      end
      if(free_slot>=0 && pick_flow>=0 && busy_o) begin
        slots[free_slot].state<=CM3_PENDING;slots[free_slot].flow<=pick_flow;
        slots[free_slot].tile<=dt[pick_flow];slots[free_slot].k<=dk[pick_flow];
        slots[free_slot].beat<=db[pick_flow];slots[free_slot].half_b<=dh[pick_flow];
        if(pick_flow<2) begin slots[free_slot].seq<=seqc_q[pick_flow]; seqc_q[pick_flow]<=seqc_q[pick_flow]+8'd1; end
        if(!ADDR_PIPE) slots[free_slot].addr<=read_addr(pick_flow,dt[pick_flow],dk[pick_flow],db[pick_flow],dh[pick_flow]);
        else begin
          aok_q[free_slot]<=1'b0; ap_v_q<=1'b1; ap_s_q<=free_slot; ap_f_q<=pick_flow;
          ap_t_q<=dt[pick_flow]; ap_k_q<=dk[pick_flow]; ap_b_q<=db[pick_flow]; ap_h_q<=dh[pick_flow];
        end
        flow_rr_q<=wrapm(pick_flow+1,3);
        if(pick_flow==2) creq_q<=creq_q+1;
      end
      if(install>=0) begin
        slots[install].state<=CM3_FREE;
        case(slots[install].flow)
          0: if(!NEXT) begin a_q<=slots[install].data;av_q<=1;atile_q<=slots[install].tile;ak_q<=slots[install].k; end
             else if(!av_q || (a_cons && !anv_q)) begin a_q<=slots[install].data;av_q<=1;atile_q<=slots[install].tile;ak_q<=slots[install].k; end
             else begin an_q<=slots[install].data;anv_q<=1;antile_q<=slots[install].tile;ank_q<=slots[install].k; end
          1: if(!NEXT) begin b_q<=slots[install].data;bv_q<=1;btile_q<=slots[install].tile;bk_q<=slots[install].k;bh_q<=slots[install].half_b; end
             else if(!bv_q || (b_cons && !bnv_q)) begin b_q<=slots[install].data;bv_q<=1;btile_q<=slots[install].tile;bk_q<=slots[install].k;bh_q<=slots[install].half_b; end
             else begin bn_q<=slots[install].data;bnv_q<=1;bntile_q<=slots[install].tile;bnk_q<=slots[install].k;bnh_q<=slots[install].half_b; end
          2: begin
            assert(slots[install].tile==ctile_q) else $fatal(1,"C owner mismatch");
            cinstall_q<=cinstall_q+1;
            if(cinstall_q==15) cs_q<=CM3_READY;
          end
        endcase
      end
      if(cs_q==CM3_RESULT && !wvalid_q && !bank_lock) begin
        wvalid_q<=1;wd_q<=z_vec;wa_q<=read_addr(2,ctile_q,0,cwrite_q,0);wb_q<=write_mask(ctile_q,cwrite_q);
      end
      if(state_q==CM3_COLD && cs_q==CM3_READY) state_q<=CM3_RUN;
      if(state_q==CM3_WAIT_NEXT && cs_q==CM3_READY) begin state_q<=CM3_SWAP;tile_q<=tile_q+1;k_q<=0;phase_q<=0;
        if(tj_q+1>=nt_q) begin tj_q<=0; ti_q<=ti_q+1; end else tj_q<=tj_q+1; end
      if(state_q==CM3_WAIT_DRAIN && cs_q==CM3_EMPTY) begin state_q<=CM3_DRAIN;phase_q<=0; end
      if(advance) begin
        phase_q<=phase_q+1'b1;
        if(issue_valid && !NEXT) begin
          if(phase_q==3 && (!APACK || k_q%2==1 || k_q+1==ksize_q)) av_q<=0;
          if(phase_q==3 || (MODE_1X4 && phase_q==1)) bv_q<=0;
        end
        if(issue_valid && NEXT) begin
          if(a_cons) begin
            if(anv_q) begin a_q<=an_q;av_q<=1;atile_q<=antile_q;ak_q<=ank_q;anv_q<=a_inst; end
            else if(!a_inst) av_q<=0;
          end
          if(b_cons) begin
            if(bnv_q) begin b_q<=bn_q;bv_q<=1;btile_q<=bntile_q;bk_q<=bnk_q;bh_q<=bnh_q;bnv_q<=b_inst; end
            else if(!b_inst) bv_q<=0;
          end
        end
        if(phase_q==3) begin
          if(state_q==CM3_DRAIN) begin state_q<=CM3_FINAL;cs_q<=CM3_RESULT;ctile_q<=tile_q;cwrite_q<=0; end
          else begin
            k_q<=k_q+1;
            if(state_q==CM3_SWAP) begin cs_q<=CM3_RESULT;ctile_q<=tile_q-1;cwrite_q<=0;state_q<=CM3_RUN; end
            else if(k_q==0) begin
              if(tile_q+1<tiles_q) begin cs_q<=CM3_LOAD;ctile_q<=tile_q+1;creq_q<=0;cinstall_q<=0; end
              else cs_q<=CM3_EMPTY;
            end
            if(k_q+1==ksize_q) begin
              if(tile_q+1<tiles_q) state_q<=CM3_WAIT_NEXT;
              else state_q<=CM3_WAIT_DRAIN;
            end
          end
        end
      end
    end
  end
endmodule
