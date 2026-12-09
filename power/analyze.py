# Copyright 2026 Yifan Ma. SPDX-License-Identifier: Apache-2.0 (see LICENSE_SW)
"""cm_power_20261209: parse OpenROAD report_power outputs and compute energy per decode step."""
import re, json, sys
from pathlib import Path
P = Path(__file__).resolve().parent
TGT = {'D4N': 4.0, 'WSM': 4.5, 'V52P': 4.25}
PER = {}
for t in TGT:
    f = P / 'wsl_out' / f'sta_{t}.txt'
    if f.exists():
        txt = f.read_text(errors='replace'); r2r = txt.split('=== R2R', 1)[1]
        sl = float(re.search(r'^\s*(-?[\d.]+)\s+slack \(', r2r, re.M).group(1)); PER[t] = round(TGT[t] - sl, 3)
CYC = {('D4N', 1): 90.335712e6, ('D4N', 8): 90.335712e6, ('V52P', 16): 136.089288e6,
       ('WSM', 1): 71747208, ('WSM', 8): 101742024, ('WSM', 16): 159059016}
AREA = {'D4N': 448065, 'WSM': 554861, 'V52P': 452045}
def parse(txt):
    out = {}; cur = None
    for line in txt.splitlines():
        m = re.match(r'^=== ACT .*act_(\w+?)_(\d+)\.tcl', line)
        if m: cur = (m.group(1), int(m.group(2))); out[cur] = {}; continue
        if line.startswith('=== VECTORLESS'): cur = ('vectorless', 0); out[cur] = {}; continue
        m = re.match(r'^(Sequential|Combinational|Clock|Macro|Pad|Total)\s+([-\d.eE+]+)\s+([-\d.eE+]+)\s+([-\d.eE+]+)\s+([-\d.eE+]+)', line)
        if m and cur: out[cur][m.group(1)] = dict(internal=float(m.group(2)), switching=float(m.group(3)), leakage=float(m.group(4)), total=float(m.group(5)))
    return out
rows = []
for tag in PER:
    f = P / 'wsl_out' / f'final_{tag}.txt'
    if not f.exists(): continue
    rep = parse(f.read_text(errors='replace').split('=== POWER_PERIOD',1)[-1])
    for (t, b), g in rep.items():
        if t != tag or 'Total' not in g: continue
        T = g['Total']; cyc = CYC.get((tag, b)); per = PER[tag] * 1e-9
        st = json.loads((P / 'act' / f'act_{tag}_{b}.json').read_text())
        rows.append(dict(design=tag, b=b, period_ns=PER[tag], P_total_mW=T['total'] * 1e3, P_leak_mW=T['leakage'] * 1e3,
                         leak_frac=T['leakage'] / T['total'], P_clock_mW=g.get('Clock', {}).get('total', 0) * 1e3,
                         P_seq_mW=g.get('Sequential', {}).get('total', 0) * 1e3, P_comb_mW=g.get('Combinational', {}).get('total', 0) * 1e3,
                         E_cycle_pJ=T['total'] * per * 1e12, cycles_step=cyc, E_step_mJ=T['total'] * per * cyc * 1e3,
                         coverage=st['coverage'], mean_act=st['mean_activity_annotated']))
json.dump(rows, open(P / 'power_rows.json', 'w'), indent=1)
by = {(r['design'], r['b']): r for r in rows}
for b, os_ in ((1, 'D4N'), (8, 'D4N'), (16, 'V52P')):
    if ('WSM', b) in by and (os_, b) in by:
        w, o = by[('WSM', b)], by[(os_, b)]
        print('periods', PER) if b == 1 else None; print(f"b{b}: WS/OS energy per step = {w['E_step_mJ'] / o['E_step_mJ']:.3f}  (WS {w['E_step_mJ']:.3f} mJ, {os_} {o['E_step_mJ']:.3f} mJ); power WS {w['P_total_mW']:.1f} mW, OS {o['P_total_mW']:.1f} mW")
for r in rows: print({k: (round(v, 4) if isinstance(v, float) else v) for k, v in r.items()})
