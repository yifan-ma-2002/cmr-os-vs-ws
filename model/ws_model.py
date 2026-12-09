#!/usr/bin/env python3
# Copyright 2026 Yifan Ma. SPDX-License-Identifier: Apache-2.0 (see LICENSE_SW)
"""Cycle-level model of the minimal W-strict core (WSM v1), written BEFORE its RTL is run.
Mirrors the design in WS_CONTRACT.md: 8x8 PE (rows = k, cols = n), 4-cycle FMA per row,
psum loop (32 entries x 8), A segment buffer 2 slots, weight-pair buffer 3 slots, 4 read ids,
one registered request (writes first), frozen service S0: grant iff outstanding<2,
response at max(grant+4, previous response+3), write acks included."""
import math, sys

ROWS, LAT, DEPTH = 8, 4, 32
ASLOTS, WSLOTS, NIDS, LOOP_E = 2, 3, 4, 32
REL = 29  # slot reusable this many edges after the last wave using it was injected

def params(M, K, N, loop_e=LOOP_E):
    assert 1 <= M <= 16 and K % 8 == 0 and N >= 1
    kt, np_ = K // 8, -(-N // 16)
    P = max(1, min(np_, loop_e // (2 * M)))
    ng = -(-np_ // P)
    return kt, np_, P, ng

def program(M, K, N, loop_e=LOOP_E):
    kt, np_, P, ng = params(M, K, N, loop_e)
    fetch, inject = [], []
    aseq = wseq = 0
    for g in range(ng):
        pb, Pg = g * P, min(P, np_ - g * P)
        for p in range(Pg):
            for m in range(M):
                fetch.append(('C', g, p, m))
        for kc in range(kt):
            for r in range(8):
                fetch.append(('A', aseq, r, kc))
            for p in range(Pg):
                for r in range(8):
                    fetch.append(('W', wseq + p, r, kc, pb + p))
            for p in range(Pg):
                for par in range(2):
                    for m in range(M):
                        last_w = par == 1 and m == M - 1
                        last_a = last_w and p == Pg - 1
                        inject.append((g, kc, p, par, m, aseq, wseq + p, last_w, last_a))
            aseq += 1; wseq += Pg
    return fetch, inject, (kt, np_, P, ng)

def simulate(M, K, N, L=4, SP=3, loop_e=LOOP_E, n_override=None):
    fetch, inject, (kt, np_, P, ng) = program(M, K, N, loop_e)
    gsize = [min(P, np_ - g * P) * M for g in range(ng)]       # writes per group
    abuf = [dict(tag=-1, cnt=0, rel=-1) for _ in range(ASLOTS)]
    wbuf = [dict(tag=-1, cnt=0, rel=-1) for _ in range(WSLOTS)]
    ent = [dict(valid=0, rk=0, fin=0) for _ in range(loop_e)]
    ids = [None] * NIDS
    cur = None
    outstanding, flights, last_ret = 0, [], -99
    fi = ii = 0
    D = [None] * (DEPTH + 1)
    wfifo, wg, wgr, groups_freed = [], 0, 0, 0
    t, core_done, last_ack = 0, None, -1
    stats = dict(inject=0, reads=0, writes=0)
    while True:
        # ---------------- combinational ----------------
        gnt = cur is not None and outstanding < 2
        rets = [f for f in flights if f[0] == t]
        inj = None
        if ii < len(inject):
            g, kc, p, par, m, aq, wq, lw, la = inject[ii]
            e = (2 * p + par) * M + m
            a, w = abuf[aq % ASLOTS], wbuf[wq % WSLOTS]
            if (a['tag'] == aq and a['cnt'] == 8 and w['tag'] == wq and w['cnt'] == 8
                    and ent[e]['valid'] and ent[e]['rk'] == kc):
                inj = (e, kc, wq % WSLOTS, aq % ASLOTS, lw, la, p, m)
        sel = None
        if cur is None or gnt:
            if wfifo:
                sel = ('WR',)
            elif fi < len(fetch) and None in ids:
                it = fetch[fi]
                if it[0] == 'C':
                    ok = groups_freed >= it[1]
                elif it[0] == 'A':
                    s = abuf[it[1] % ASLOTS]
                    ok = (it[2] > 0) or (s['tag'] < 0 or (s['rel'] < 0 and s['cnt'] == 0 and s['tag'] == -2))
                    ok = ok if it[2] > 0 else s['tag'] == -1
                else:
                    s = wbuf[it[1] % WSLOTS]
                    ok = True if it[2] > 0 else s['tag'] == -1
                if ok:
                    sel = ('RD', it)
        # ---------------- edge ----------------
        if gnt:
            ret = max(t + L, last_ret + SP); last_ret = ret
            flights.append((ret, cur)); outstanding += 1
            if cur[0] == 'WR':
                wgr += 1; stats['writes'] += 1
                if wgr == gsize[wg]:
                    for x in ent: x.update(valid=0, rk=0, fin=0)
                    wg += 1; wgr = 0; groups_freed = wg
                    if wg == ng: core_done = t
            else:
                stats['reads'] += 1
        for f in rets:
            flights.remove(f); outstanding -= 1
            req = f[1]
            if req[0] == 'WR':
                last_ack = t
            else:
                it, iid = req[1], req[2]
                ids[iid] = None
                if it[0] == 'A': abuf[it[1] % ASLOTS]['cnt'] += 1
                elif it[0] == 'W': wbuf[it[1] % WSLOTS]['cnt'] += 1
                else:
                    _, g, p, m = it
                    for par in range(2):
                        ent[(2 * p + par) * M + m].update(valid=1, rk=0, fin=0)
        if cur is None or gnt:
            cur = None
            if sel is not None:
                if sel[0] == 'WR':
                    cur = ('WR', wfifo.pop(0))
                else:
                    it = sel[1]
                    iid = ids.index(None); ids[iid] = it
                    if it[0] == 'A' and it[2] == 0: abuf[it[1] % ASLOTS].update(tag=it[1], cnt=0, rel=-1)
                    if it[0] == 'W' and it[2] == 0: wbuf[it[1] % WSLOTS].update(tag=it[1], cnt=0, rel=-1)
                    cur = ('RD', it, iid); fi += 1
        # release countdowns (set this edge -> counted from next edge)
        for s in abuf + wbuf:
            if s['rel'] > 0:
                s['rel'] -= 1
                if s['rel'] == 0: s.update(tag=-1, cnt=0, rel=-1)
        exitd = D[DEPTH]
        for s in range(DEPTH, 0, -1): D[s] = D[s - 1]
        D[0] = None
        if inj is not None:
            e, kc, ws, as_, lw, la, p, m = inj
            D[1] = inj  # D[s] holds the wave injected s cycles ago (row r reads D[4r])
            ii += 1; stats['inject'] += 1
            if lw: wbuf[ws]['rel'] = REL
            if la: abuf[as_]['rel'] = REL
        if exitd is not None:
            e, kc, ws, as_, lw, la, p, m = exitd
            ent[e]['rk'] = kc + 1
            if kc + 1 == kt:
                ent[e]['fin'] = 1
                partner = e + M if (e // M) % 2 == 0 else e - M
                if ent[partner]['fin']:
                    wfifo.append((p, m))
        t += 1
        if core_done is not None and not flights and cur is None:
            break
        if t > 50_000_000: raise RuntimeError('model watchdog')
    # T_external convention: TB counts from the start cycle (core sees start one edge later)
    # to external_done (core done registered, then service quiet): +1 start, +2 done/quiet.
    T_ext = max(core_done, last_ack) + 3
    return dict(T=T_ext, core_done=core_done, last_ack=last_ack, kt=kt, P=P, ng=ng, **stats)

if __name__ == '__main__':
    M, K, N = map(int, sys.argv[1:4])
    print(simulate(M, K, N))
