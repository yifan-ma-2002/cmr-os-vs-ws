// Copyright 2026 Yifan Ma.
// Licensed under the Solderpad Hardware License v0.51, see LICENSE_HW.
// SPDX-License-Identifier: SHL-0.51
`ifndef CM3_IDW
`define CM3_IDW 2
`endif
// WSM v1: minimal W-strict core (2026-11-13). Same external port as cm3_core.
// 8x8 PE (rows = k, cols = n). A wave (tile t, row m, k-chunk kc) enters row 0 and moves down one row
// per 4-cycle FMA; it leaves row 7 after 32 cycles and its 8 partial sums return to the psum loop.
// Strict per-output k order: chunk kc+1 of an entry is injected only after chunk kc has left the array.
// Storage: psum loop 32x8 FP16 (512B), weight-pair buffer 3x8x32B (768B), A segment buffer 2x8x32B (512B).
// The shared service (cm3_service), bridge and the FP16 FMA (opope_ce) are unchanged.
module cm3_ws_core import opope_pkg::*; #(
  parameter logic [31:0] B_BASE = 32'h00200000,
  parameter logic [31:0] C_BASE = 32'h00800000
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
  localparam int ROWS=8, COLS=8, DEPTH=32, LOOP_E=32, ASL=2, WSL=3, NIDS=4, REL=29;
  localparam int K_C=0, K_A=1, K_W=2;
  typedef struct packed {
    logic v; logic [4:0] e; logic [15:0] kc; logic [1:0] ws; logic as_; logic par; logic [3:0] p; logic [3:0] m;
  } desc_t;
  // ---- configuration ----
  logic run_q;
  int unsigned M,K,N,kt,np,P,ng,npad,mpad;
  // ---- buffers ----
  logic [255:0] abuf[ASL][8];  int a_tag[ASL]; int a_cnt[ASL]; int a_rel[ASL];
  logic [255:0] wbuf[WSL][8];  int w_tag[WSL]; int w_cnt[WSL]; int w_rel[WSL];
  logic [7:0][15:0] lp_data[LOOP_E]; logic lp_valid[LOOP_E]; logic lp_fin[LOOP_E]; int unsigned lp_rk[LOOP_E];
  // ---- read ids ----
  logic id_busy[NIDS]; logic [1:0] id_kind[NIDS]; int id_slot[NIDS]; int unsigned id_p[NIDS], id_m[NIDS];
  // ---- request register ----
  logic cur_v,cur_we; logic [31:0] cur_addr,cur_be; logic [255:0] cur_wdata; logic [`CM3_IDW-1:0] cur_id;
  // ---- fetch program ----
  logic f_done; logic [1:0] f_ph; int unsigned f_g,f_p,f_m,f_r,f_kc,f_pg,f_aseq,f_wbase;
  // ---- inject program ----
  logic i_done; int unsigned i_g,i_kc,i_p,i_par,i_m,i_pg,i_aseq,i_wbase;
  // ---- writes ----
  logic [3:0] wf_p[32]; logic [3:0] wf_m[32]; int wf_cnt; int unsigned wg,wgr,groups_freed;
  // ---- array ----
  desc_t D[DEPTH+1];
  desc_t inj, drow[ROWS];
  logic inj_ok;
  logic [ROWS-1:0][COLS-1:0][2:0][15:0] ops;
  logic [ROWS-1:0][COLS-1:0][15:0] z;
  logic clear_accept;

  function automatic int unsigned pairs_in(input int unsigned g);
    return (np - g*P < P) ? (np - g*P) : P;
  endfunction

  assign busy_o = run_q;
  assign clear_accept = clear_i && !run_q && !cur_v;
  assign clear_done_o = clear_accept;

  // ---------------- inject decision (combinational) ----------------
  always_comb begin
    int unsigned e,wq;
    inj='0; inj_ok=0;
    e=(2*i_p+i_par)*M+i_m; wq=i_wbase+i_p;
    if(run_q && !i_done &&
       a_tag[i_aseq%ASL]==int'(i_aseq) && a_cnt[i_aseq%ASL]==8 &&
       w_tag[wq%WSL]==int'(wq) && w_cnt[wq%WSL]==8 &&
       lp_valid[e] && lp_rk[e]==i_kc) begin
      inj_ok=1;
      inj.v=1; inj.e=5'(e); inj.kc=16'(i_kc); inj.ws=2'(wq%WSL); inj.as_=1'(i_aseq%ASL);
      inj.par=1'(i_par); inj.p=4'(i_p); inj.m=4'(i_m);
    end
  end

  // ---------------- PE operands ----------------
  always_comb begin
    for(int r=0;r<ROWS;r++) drow[r]=(r==0)?inj:D[4*r];
    for(int r=0;r<ROWS;r++) for(int c=0;c<COLS;c++) begin
      ops[r][c][0]=abuf[drow[r].as_][r][16*int'(drow[r].m)+:16];
      ops[r][c][1]=wbuf[drow[r].ws][r][16*(8*int'(drow[r].par)+c)+:16];
      ops[r][c][2]=(r==0)?lp_data[drow[0].e][c]:z[r-1][c];
    end
  end
  for(genvar r=0;r<ROWS;r++) begin: g_row
    for(genvar c=0;c<COLS;c++) begin: g_col
      opope_ce #(.FpFormat(fpnew_pkg::FP16),.NumPipeRegs(4),.PipeConfig(fpnew_pkg::DISTRIBUTED),.Stallable(1'b1)) i_ce (
        .clk_i(clk_i),.rst_ni(rst_ni && !clear_accept),.operands_i(ops[r][c]),.same_fmt_i(1'b1),
        .reg_enable_i(1'b1),.z_output_o(z[r][c]));
    end
  end

  // ---------------- request selection (combinational) ----------------
  logic sel_v,sel_we,sel_fetch; logic [31:0] sel_addr,sel_be; logic [255:0] sel_wdata; int sel_id;
  logic gnt_now;
  assign gnt_now = cur_v && gnt_i;
  always_comb begin
    int unsigned pb,e0,e1,col,k;
    sel_v=0; sel_we=0; sel_fetch=0; sel_addr='0; sel_be='1; sel_wdata='0; sel_id=-1;
    for(int i=NIDS-1;i>=0;i--) if(!id_busy[i]) sel_id=i;
    if(run_q && (!cur_v || gnt_now)) begin
      if(wf_cnt>0) begin
        pb=wg*P; e0=(2*wf_p[0])*M+wf_m[0]; e1=(2*wf_p[0]+1)*M+wf_m[0];
        sel_v=1; sel_we=1;
        sel_addr=C_BASE+2*(wf_m[0]*npad+16*(pb+wf_p[0]));
        for(int l=0;l<8;l++) begin sel_wdata[16*l+:16]=lp_data[e0][l]; sel_wdata[16*(8+l)+:16]=lp_data[e1][l]; end
        sel_be='0; col=16*(pb+wf_p[0]);
        for(int l=0;l<16;l++) if(col+l<N) sel_be[2*l+:2]=2'b11;
      end else if(!f_done && sel_id>=0) begin
        pb=f_g*P;
        case(f_ph)
          K_C: if(groups_freed>=f_g) begin sel_v=1; sel_fetch=1; sel_addr=C_BASE+2*(f_m*npad+16*(pb+f_p)); end
          K_A: if(f_r>0 || a_tag[f_aseq%ASL]==-1) begin
                 k=f_kc*8+f_r; sel_v=1; sel_fetch=1; sel_addr=32'h00100000+2*(k*mpad); end
          default: if(f_r>0 || w_tag[(f_wbase+f_p)%WSL]==-1) begin
                 k=f_kc*8+f_r; sel_v=1; sel_fetch=1; sel_addr=B_BASE+2*(k*npad+16*(pb+f_p)); end
        endcase
      end
    end
  end

  assign req_o=cur_v; assign we_o=cur_we; assign addr_o=cur_addr; assign wdata_o=cur_wdata; assign be_o=cur_be;
  assign rd_id_o=cur_id;

  // ---------------- sequential ----------------
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if(!rst_ni) begin
      run_q<=0; done_o<=0; cur_v<=0; cur_we<=0; cur_addr<='0; cur_be<='0; cur_wdata<='0; cur_id<='0;
      M<=0;K<=0;N<=0;kt<=0;np<=0;P<=0;ng<=0;npad<=0;mpad<=0;
      for(int s=0;s<ASL;s++) begin a_tag[s]<=-1; a_cnt[s]<=0; a_rel[s]<=-1; end
      for(int s=0;s<WSL;s++) begin w_tag[s]<=-1; w_cnt[s]<=0; w_rel[s]<=-1; end
      for(int e=0;e<LOOP_E;e++) begin lp_valid[e]<=0; lp_fin[e]<=0; lp_rk[e]<=0; lp_data[e]<='0; end
      for(int i=0;i<NIDS;i++) begin id_busy[i]<=0; id_kind[i]<=0; id_slot[i]<=0; id_p[i]<=0; id_m[i]<=0; end
      f_done<=1; f_ph<=K_C; f_g<=0;f_p<=0;f_m<=0;f_r<=0;f_kc<=0;f_pg<=0;f_aseq<=0;f_wbase<=0;
      i_done<=1; i_g<=0;i_kc<=0;i_p<=0;i_par<=0;i_m<=0;i_pg<=0;i_aseq<=0;i_wbase<=0;
      wf_cnt<=0; wg<=0; wgr<=0; groups_freed<=0;
      for(int s=0;s<=DEPTH;s++) D[s]<='0;
    end else begin
      done_o<=0;
      if(start_i && !run_q) begin
        int unsigned kt_n,np_n,p_n;
        assert(m_i>=1 && m_i<=16 && k_i>0 && (k_i%8)==0 && n_i>0) else $fatal(1,"WSM v1 shape: 1<=M<=16, K%%8==0");
        kt_n=k_i/8; np_n=(n_i+15)/16; p_n=32/(2*m_i); if(p_n>np_n) p_n=np_n; if(p_n<1) p_n=1;
        run_q<=1; M<=m_i; K<=k_i; N<=n_i; kt<=kt_n; np<=np_n; P<=p_n; ng<=(np_n+p_n-1)/p_n;
        npad<=((int'(n_i)+31)/32)*32; mpad<=((int'(m_i)+15)/16)*16;
        f_done<=0; f_ph<=K_C; f_g<=0; f_p<=0; f_m<=0; f_r<=0; f_kc<=0; f_pg<=(np_n<p_n)?np_n:p_n; f_aseq<=0; f_wbase<=0;
        i_done<=0; i_g<=0; i_kc<=0; i_p<=0; i_par<=0; i_m<=0; i_pg<=(np_n<p_n)?np_n:p_n; i_aseq<=0; i_wbase<=0;
        wf_cnt<=0; wg<=0; wgr<=0; groups_freed<=0;
      end
      // ---- grant ----
      if(gnt_now && cur_we) begin
        if(wgr+1==pairs_in(wg)*M) begin
          for(int e=0;e<LOOP_E;e++) begin lp_valid[e]<=0; lp_fin[e]<=0; lp_rk[e]<=0; end
          wg<=wg+1; wgr<=0; groups_freed<=wg+1;
          if(wg+1==ng) begin run_q<=0; done_o<=1; end
        end else wgr<=wgr+1;
      end
      // ---- responses ----
      if(rvalid_i) begin
        assert(id_busy[rid_i]) else $fatal(1,"response for idle id");
        id_busy[rid_i]<=0;
        case(id_kind[rid_i])
          K_A: begin abuf[id_slot[rid_i]][id_p[rid_i]]<=rdata_i; a_cnt[id_slot[rid_i]]<=a_cnt[id_slot[rid_i]]+1; end
          K_W: begin wbuf[id_slot[rid_i]][id_p[rid_i]]<=rdata_i; w_cnt[id_slot[rid_i]]<=w_cnt[id_slot[rid_i]]+1; end
          default: begin
            int unsigned e0,e1;
            e0=(2*id_p[rid_i])*M+id_m[rid_i]; e1=e0+M;
            for(int l=0;l<8;l++) begin lp_data[e0][l]<=rdata_i[16*l+:16]; lp_data[e1][l]<=rdata_i[16*(8+l)+:16]; end
            lp_valid[e0]<=1; lp_rk[e0]<=0; lp_fin[e0]<=0; lp_valid[e1]<=1; lp_rk[e1]<=0; lp_fin[e1]<=0;
          end
        endcase
      end
      // ---- request register ----
      if(!cur_v || gnt_now) begin
        cur_v<=sel_v; cur_we<=sel_we; cur_addr<=sel_addr; cur_be<=sel_we?sel_be:'1; cur_wdata<=sel_wdata;
        cur_id<=(sel_id>=0 && sel_fetch)?`CM3_IDW'(sel_id):'0;
        if(sel_v && sel_we) begin
          for(int i=0;i<31;i++) begin wf_p[i]<=wf_p[i+1]; wf_m[i]<=wf_m[i+1]; end
        end
        if(sel_v && sel_fetch) begin
          id_busy[sel_id]<=1; id_kind[sel_id]<=f_ph;
          case(f_ph)
            K_C: begin
              id_p[sel_id]<=f_p; id_m[sel_id]<=f_m;
              if(f_m+1<M) f_m<=f_m+1;
              else begin f_m<=0; if(f_p+1<f_pg) f_p<=f_p+1; else begin f_p<=0; f_ph<=K_A; f_r<=0; f_kc<=0; end end
            end
            K_A: begin
              id_slot[sel_id]<=f_aseq%ASL; id_p[sel_id]<=f_r;
              if(f_r==0) begin a_tag[f_aseq%ASL]<=f_aseq; a_cnt[f_aseq%ASL]<=0; a_rel[f_aseq%ASL]<=-1; end
              if(f_r+1<8) f_r<=f_r+1; else begin f_r<=0; f_ph<=K_W; f_p<=0; end
            end
            default: begin
              id_slot[sel_id]<=(f_wbase+f_p)%WSL; id_p[sel_id]<=f_r;
              if(f_r==0) begin w_tag[(f_wbase+f_p)%WSL]<=f_wbase+f_p; w_cnt[(f_wbase+f_p)%WSL]<=0; w_rel[(f_wbase+f_p)%WSL]<=-1; end
              if(f_r+1<8) f_r<=f_r+1;
              else begin
                f_r<=0;
                if(f_p+1<f_pg) f_p<=f_p+1;
                else begin
                  f_p<=0; f_aseq<=f_aseq+1; f_wbase<=f_wbase+f_pg;
                  if(f_kc+1<kt) begin f_kc<=f_kc+1; f_ph<=K_A; end
                  else begin
                    f_kc<=0; f_ph<=K_C;
                    if(f_g+1<ng) begin f_g<=f_g+1; f_pg<=pairs_in(f_g+1); end
                    else f_done<=1;
                  end
                end
              end
            end
          endcase
        end
      end
      // ---- write FIFO pop (selection above) and push (exit below) are merged here ----
      // ---- slot release countdowns ----
      for(int s=0;s<ASL;s++) if(a_rel[s]>1) a_rel[s]<=a_rel[s]-1; else if(a_rel[s]==1) begin a_rel[s]<=-1; a_tag[s]<=-1; a_cnt[s]<=0; end
      for(int s=0;s<WSL;s++) if(w_rel[s]>1) w_rel[s]<=w_rel[s]-1; else if(w_rel[s]==1) begin w_rel[s]<=-1; w_tag[s]<=-1; w_cnt[s]<=0; end
      // ---- descriptor pipeline and injection ----
      for(int s=DEPTH;s>1;s--) D[s]<=D[s-1];
      D[1]<=inj;
      if(inj_ok) begin
        logic lw,la;
        lw=(i_par==1 && i_m+1==M); la=lw && (i_p+1==i_pg);
        if(lw) w_rel[(i_wbase+i_p)%WSL]<=REL;
        if(la) a_rel[i_aseq%ASL]<=REL;
        if(i_m+1<M) i_m<=i_m+1;
        else begin
          i_m<=0;
          if(i_par==0) i_par<=1;
          else begin
            i_par<=0;
            if(i_p+1<i_pg) i_p<=i_p+1;
            else begin
              i_p<=0; i_aseq<=i_aseq+1; i_wbase<=i_wbase+i_pg;
              if(i_kc+1<kt) i_kc<=i_kc+1;
              else begin
                i_kc<=0;
                if(i_g+1<ng) begin i_g<=i_g+1; i_pg<=pairs_in(i_g+1); end
                else i_done<=1;
              end
            end
          end
        end
      end
      // ---- exit: wave injected 32 cycles ago leaves row 7 ----
      begin
        int nwf; logic pushed; int unsigned e,pe;
        nwf=wf_cnt - int'(sel_v && sel_we && (!cur_v || gnt_now)); pushed=0;
        if(D[DEPTH].v) begin
          e=D[DEPTH].e;
          for(int c=0;c<COLS;c++) lp_data[e][c]<=z[ROWS-1][c];
          lp_rk[e]<=D[DEPTH].kc+1;
          if(int'(D[DEPTH].kc)+1==int'(kt)) begin
            lp_fin[e]<=1;
            pe=(D[DEPTH].par==0)?e+M:e-M;
            if(lp_fin[pe]) begin
              pushed=1;
              wf_p[nwf]<=D[DEPTH].p; wf_m[nwf]<=D[DEPTH].m;
            end
          end
        end
        wf_cnt<=nwf+int'(pushed);
      end
    end
  end
endmodule
