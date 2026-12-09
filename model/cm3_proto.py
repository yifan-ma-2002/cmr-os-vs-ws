#!/usr/bin/env python3
# Copyright 2026 Yifan Ma. SPDX-License-Identifier: Apache-2.0 (see LICENSE_SW)
"""Cycle-level protocol model of the CM-3 core (cm3_core.sv, PIPE_ARB=1) + frozen S0 service. E1. No fitted parameters.

Core: line-by-line translation of the always_comb / always_ff blocks of the V5 overlay core (and the A-pack overlay),
configured by the same macros: NS (CM3_NSLOTS), NEXT (CM3_NEXT_REGS), INFL (CM3_INFLIGHT_LOOK), APACK (CM3_A_PACK).
Service (validated in q2 on all exposed traces): grant iff outstanding < 2; response cycle = max(grant + L, prev + SP),
L=4, SP=3 (S0); write acks share the queue; outstanding drops on the response edge.
Output: T_metrics = last write grant - start + 1 (TB ledger), T_external = T_metrics + TAIL (TAIL=6 from TB ledger).
"""
IDLE, COLD, RUN, WAIT_NEXT, SWAP, WAIT_DRAIN, DRAIN, FINAL = range(8)
EMPTY, LOAD, READY, RESULT = range(4)
FREE, PENDING, FLIGHT, RETURNED = range(4)
TAIL = 6

def simulate(M, K, N, mode='1x4', NS=3, NEXT=1, INFL=1, APACK=0, L=4, SP=3, cap=50_000_000):
    one_x4 = mode == '1x4'
    APACK = bool(APACK) and one_x4
    TH, TW = (8, 32) if one_x4 else (16, 16)
    nt = (N + TW - 1) // TW
    tiles = ((M + TH - 1) // TH) * nt
    kpair = (K + 1) // 2
    WOWN = NS
    # registers
    st, cs = COLD, LOAD           # start accepted at the cycle-0 edge (IDLE + start_i) -> COLD, cs LOAD
    tile = k = phase = 0
    ctile = creq = cinstall = cwrite = 0
    av = bv = anv = bnv = False
    atile = ak = btile = bk = antile = ank = bntile = bnk = 0
    bh = bnh = 0
    wvalid = False
    arb_q = -1; rr = 0; flow_rr = 0
    slots = [dict(st=FREE, flow=0, tile=0, k=0, beat=0, half=0, seq=0) for _ in range(NS)]
    seqc = [0, 0]
    outstanding = 0; last_ret = -99; flights = []   # (cycle, id, is_write)
    last_wgrant = None
    cyc = 1                        # cycle 0 = start cycle (IDLE->COLD edge); first COLD cycle is 1
    while cyc < cap:
        # ---------------- combinational ----------------
        exchange = st == SWAP; final_drain = st == DRAIN
        bank_lock = exchange or final_drain or (st == RUN and k == 0)
        k_akey = k // 2 if APACK else k
        a_klim = kpair if APACK else K
        advance = final_drain or ((st == RUN or exchange) and av and bv and atile == tile and ak == k_akey and
                                  btile == tile and bk == k and ((not one_x4) or bh == (phase >> 1)))
        issue_valid = advance and not final_drain
        # arbitration (PIPE_ARB=1)
        arb_sel = arb_q
        if arb_q == -1:
            for off in range(NS, -1, -1):
                idx = (rr + off) % (NS + 1)
                if idx == WOWN:
                    if wvalid: arb_sel = WOWN
                elif slots[idx]['st'] == PENDING: arb_sel = idx
        if arb_sel == WOWN: req = wvalid; we = True
        elif 0 <= arb_sel < NS: req = slots[arb_sel]['st'] == PENDING; we = False
        else: req = False; we = False
        # want logic
        desired_tile, desired_k = tile, k
        if st == WAIT_NEXT: desired_tile, desired_k = tile + 1, 0
        want = [False, False, False]
        dt = [desired_tile] * 3; dk = [desired_k] * 3; db = [0, 0, 0]; dh = [0, 0, 0]
        if APACK: dk[0] = desired_k // 2
        if st in (COLD, RUN, WAIT_NEXT, SWAP):
            want[0] = not av
            abt = antile if (NEXT and anv) else atile; abk = ank if (NEXT and anv) else ak
            if av and atile == tile and st in (RUN, SWAP):
                dt[0] = abt; dk[0] = abk + 1
                if dk[0] >= a_klim: dt[0] = abt + 1; dk[0] = 0
                want[0] = dt[0] < tiles
            want[1] = not bv
            dh[1] = 1 if (one_x4 and st != WAIT_NEXT and (phase >> 1)) else 0
            bbt = bntile if (NEXT and bnv) else btile; bbk = bnk if (NEXT and bnv) else bk; bbh = bnh if (NEXT and bnv) else bh
            if bv and btile == tile and st in (RUN, SWAP):
                dt[1] = bbt; dk[1] = bbk; dh[1] = 0
                if one_x4 and not bbh: dh[1] = 1
                else:
                    dk[1] = bbk + 1
                    if dk[1] >= K: dt[1] = bbt + 1; dk[1] = 0
                want[1] = dt[1] < tiles
        if cs == LOAD and creq < 16 and not bank_lock:
            want[2] = True; dt[2] = ctile; dk[2] = 0; db[2] = creq
        if INFL and st in (RUN, SWAP):
            for f in range(2):
                held = 0; young = -1; best = 256; hb = False; bt = bk_ = bh_ = 0
                for s in range(NS):
                    sl = slots[s]
                    if sl['st'] != FREE and sl['flow'] == f:
                        held += 1; age = (seqc[f] - sl['seq']) & 0xFF
                        if age < best: best = age; young = s
                held += (int(av) + int(NEXT and anv)) if f == 0 else (int(bv) + int(NEXT and bnv))
                if young >= 0: hb = True; bt = slots[young]['tile']; bk_ = slots[young]['k']; bh_ = slots[young]['half']
                elif f == 0 and NEXT and anv: hb = True; bt, bk_, bh_ = antile, ank, 0
                elif f == 0 and av: hb = True; bt, bk_, bh_ = atile, ak, 0
                elif f == 1 and NEXT and bnv: hb = True; bt, bk_, bh_ = bntile, bnk, bnh
                elif f == 1 and bv: hb = True; bt, bk_, bh_ = btile, bk, bh
                if hb:
                    want[f] = False
                    if bt == tile and held < (2 if NEXT else 1) + 1:
                        want[f] = True; dt[f] = bt; dk[f] = bk_; dh[f] = 0
                        if f == 1 and one_x4 and not bh_: dh[f] = 1
                        else:
                            dk[f] = bk_ + 1
                            if dk[f] >= (a_klim if f == 0 else K): dt[f] = bt + 1; dk[f] = 0
        for f in range(3):
            if dt[f] >= tiles: want[f] = False
            for s in range(NS):
                sl = slots[s]
                if (sl['st'] != FREE and sl['flow'] == f and sl['tile'] == dt[f] and sl['k'] == dk[f] and
                        sl['half'] == dh[f] and sl['beat'] == db[f]): want[f] = False
        infl_old = [-1, -1]
        for f in range(2):
            worst = -1
            for s in range(NS):
                sl = slots[s]
                if sl['st'] != FREE and sl['flow'] == f:
                    age = (seqc[f] - sl['seq']) & 0xFF
                    if age > worst: worst = age; infl_old[f] = s
        free_slot = install = pick_flow = -1
        for s in range(NS - 1, -1, -1):
            sl = slots[s]
            if sl['st'] == FREE: free_slot = s
            if sl['st'] == RETURNED and (
                    (sl['flow'] == 0 and ((not av) or (NEXT and not anv)) and ((not INFL) or infl_old[0] == s)) or
                    (sl['flow'] == 1 and ((not bv) or (NEXT and not bnv)) and ((not INFL) or infl_old[1] == s)) or
                    (sl['flow'] == 2 and cs == LOAD and not bank_lock)):
                install = s
        for off in range(2, -1, -1):
            if want[(flow_rr + off) % 3]: pick_flow = (flow_rr + off) % 3
        a_cons = issue_valid and phase == 3 and ((not APACK) or k % 2 == 1 or k + 1 == K)
        b_cons = issue_valid and (phase == 3 or (one_x4 and phase == 1))
        a_inst = install >= 0 and slots[install]['flow'] == 0
        b_inst = install >= 0 and slots[install]['flow'] == 1
        # service
        gnt = req and outstanding < 2
        rets = [f for f in flights if f[0] == cyc]
        rvalid = [f for f in rets if not f[2]]
        # ---------------- edge (RTL always_ff order; later assignment wins) ----------------
        n = {}
        if req and not gnt and arb_q == -1: n['arb_q'] = arb_sel
        if req and gnt:
            n['arb_q'] = -1; n['rr'] = (arb_sel + 1) % (NS + 1)
            t_ret = max(cyc + L, last_ret + SP); last_ret = t_ret
            flights.append((t_ret, arb_sel, we))
            if we:
                last_wgrant = cyc
                n['wvalid'] = False
                if cwrite == 15:
                    n['cwrite'] = 0
                    if st == FINAL:
                        return dict(T_metrics=last_wgrant + 1, T_external=last_wgrant + 1 + TAIL, tiles=tiles)
                    elif tile + 1 < tiles: n['cs'] = LOAD; n['ctile'] = tile + 1; n['creq'] = 0; n['cinstall'] = 0
                    else: n['cs'] = EMPTY
                else: n['cwrite'] = cwrite + 1
            else:
                n[('slot', arb_sel, 'st')] = FLIGHT
        d_out = int(req and gnt) - len(rets)
        flights = [f for f in flights if f[0] != cyc]
        for (_, rid, _) in rvalid:
            assert slots[rid]['st'] == FLIGHT
            n[('slot', rid, 'st')] = RETURNED
        if free_slot >= 0 and pick_flow >= 0:
            s = free_slot
            n[('slot', s, 'st')] = PENDING; n[('slot', s, 'flow')] = pick_flow
            n[('slot', s, 'tile')] = dt[pick_flow]; n[('slot', s, 'k')] = dk[pick_flow]
            n[('slot', s, 'beat')] = db[pick_flow]; n[('slot', s, 'half')] = dh[pick_flow]
            if pick_flow < 2:
                n[('slot', s, 'seq')] = seqc[pick_flow]; n[('seqc', pick_flow)] = (seqc[pick_flow] + 1) & 0xFF
            n['flow_rr'] = (pick_flow + 1) % 3
            if pick_flow == 2: n['creq'] = creq + 1
        if install >= 0:
            sl = slots[install]
            n[('slot', install, 'st')] = FREE
            if sl['flow'] == 0:
                if (not NEXT) or (not av) or (a_cons and not anv):
                    n['av'] = True; n['atile'] = sl['tile']; n['ak'] = sl['k']
                else:
                    n['anv'] = True; n['antile'] = sl['tile']; n['ank'] = sl['k']
            elif sl['flow'] == 1:
                if (not NEXT) or (not bv) or (b_cons and not bnv):
                    n['bv'] = True; n['btile'] = sl['tile']; n['bk'] = sl['k']; n['bh'] = sl['half']
                else:
                    n['bnv'] = True; n['bntile'] = sl['tile']; n['bnk'] = sl['k']; n['bnh'] = sl['half']
            else:
                assert sl['tile'] == ctile
                n['cinstall'] = cinstall + 1
                if cinstall == 15: n['cs'] = READY
        if cs == RESULT and not wvalid and not bank_lock: n['wvalid'] = True
        if st == COLD and cs == READY: n['st'] = RUN
        if st == WAIT_NEXT and cs == READY: n['st'] = SWAP; n['tile'] = tile + 1; n['k'] = 0; n['phase'] = 0
        if st == WAIT_DRAIN and cs == EMPTY: n['st'] = DRAIN; n['phase'] = 0
        if advance:
            n['phase'] = (phase + 1) & 3
            if issue_valid and not NEXT:
                if phase == 3 and ((not APACK) or k % 2 == 1 or k + 1 == K): n['av'] = False
                if phase == 3 or (one_x4 and phase == 1): n['bv'] = False
            if issue_valid and NEXT:
                if a_cons:
                    if anv: n['av'] = True; n['atile'] = antile; n['ak'] = ank; n['anv'] = a_inst
                    elif not a_inst: n['av'] = False
                if b_cons:
                    if bnv: n['bv'] = True; n['btile'] = bntile; n['bk'] = bnk; n['bh'] = bnh; n['bnv'] = b_inst
                    elif not b_inst: n['bv'] = False
            if phase == 3:
                if st == DRAIN: n['st'] = FINAL; n['cs'] = RESULT; n['ctile'] = tile; n['cwrite'] = 0
                else:
                    n['k'] = k + 1
                    if st == SWAP: n['cs'] = RESULT; n['ctile'] = tile - 1; n['cwrite'] = 0; n['st'] = RUN
                    elif k == 0:
                        if tile + 1 < tiles: n['cs'] = LOAD; n['ctile'] = tile + 1; n['creq'] = 0; n['cinstall'] = 0
                        else: n['cs'] = EMPTY
                    if k + 1 == K: n['st'] = WAIT_NEXT if tile + 1 < tiles else WAIT_DRAIN
        # commit
        for key, v in n.items():
            if isinstance(key, tuple):
                if key[0] == 'slot': slots[key[1]][key[2]] = v
                else: seqc[key[1]] = v
        g = n.get
        st = g('st', st); cs = g('cs', cs); tile = g('tile', tile); k = g('k', k); phase = g('phase', phase)
        ctile = g('ctile', ctile); creq = g('creq', creq); cinstall = g('cinstall', cinstall); cwrite = g('cwrite', cwrite)
        av = g('av', av); bv = g('bv', bv); anv = g('anv', anv); bnv = g('bnv', bnv)
        atile = g('atile', atile); ak = g('ak', ak); btile = g('btile', btile); bk = g('bk', bk); bh = g('bh', bh)
        antile = g('antile', antile); ank = g('ank', ank); bntile = g('bntile', bntile); bnk = g('bnk', bnk); bnh = g('bnh', bnh)
        wvalid = g('wvalid', wvalid); arb_q = g('arb_q', arb_q); rr = g('rr', rr); flow_rr = g('flow_rr', flow_rr)
        outstanding += d_out
        cyc += 1
    raise RuntimeError('cycle cap')

CFG = {'V5': dict(NS=3, NEXT=1, INFL=1, APACK=0), 'V5A': dict(NS=3, NEXT=1, INFL=1, APACK=1), 'BASE': dict(NS=2, NEXT=0, INFL=0, APACK=0)}

if __name__ == '__main__':
    import sys
    M, K, N = map(int, sys.argv[1:4]); cfg = sys.argv[4]; mode = sys.argv[5]
    print(simulate(M, K, N, mode, **CFG[cfg]))
