# Copyright 2026 Yifan Ma. SPDX-License-Identifier: Apache-2.0 (see LICENSE_SW)
"""cm_power_20261209: toggles.tsv (from vcdtog, scope cm3_tb.gl) + flat netlist -> set_power_activity Tcl on driver pins.
Usage: map_activity.py toggles.tsv netlist.v out.tcl stats.json"""
import re, sys, json, gzip
tsv, net_v, out_tcl, out_js = sys.argv[1:5]
OUTPINS = {'Z', 'ZN', 'Q', 'QN', 'CO', 'S'}  # Nangate output pin names used here (S is MUX select = input: excluded below)
# 1) driver map: net -> (inst, pin)
drv = {}; nflop = 0; flopq = set(); typ_count = {}
text = open(net_v).read()
inst_re = re.compile(r'^  (\\\S+|[A-Za-z_][A-Za-z0-9_]*) +(\\\S+|[A-Za-z_][A-Za-z0-9_$]*) *(?:/\*[^*]*\*/)? *\((.*?)\n  \);', re.S | re.M)
pin_re = re.compile(r'\.(\w+)\(\s*(\\\S+|[A-Za-z_][\w$]*(?:\s*\[\d+\])?|\S+?)\s*\)')
for m in inst_re.finditer(text):
    typ, inst, body = m.group(1), m.group(2), m.group(3)
    if typ in ('wire', 'input', 'output', 'module', 'assign'): continue
    typ_count[typ] = typ_count.get(typ, 0) + 1
    outs = {'Z', 'ZN', 'Q', 'QN'}
    if typ.startswith('MUX2'): outs = {'Z'}
    for pin, net in pin_re.findall(body):
        if pin in outs:
            net = net.strip().lstrip('\\').replace(' ', '')
            drv[net] = (inst.lstrip('\\'), pin, typ)
            if typ.startswith('DFF'): flopq.add(net)
# 2) toggles
t0 = t1 = None; act = {}
clk_tog = None
for line in open(tsv):
    if line.startswith('#t_start'): t0 = int(line.split()[1]); continue
    if line.startswith('#t_end'): t1 = int(line.split()[1]); continue
    name, w, b, tog, high = line.rstrip('\n').split('\t')
    assert name.startswith('cm3_tb.gl.') or name.startswith('cm3_ws_tb.gl.'), name
    n = name.split('.gl.', 1)[1]; w = int(w); b = int(b)
    mm = re.match(r'^(.*) \[(\d+):(\d+)\]$', n)
    if mm:
        base, msb, lsb = mm.group(1), int(mm.group(2)), int(mm.group(3))
        n = f'{base}[{lsb + b if msb >= lsb else lsb - b}]'
    act[n] = (int(tog), int(high))
    if n == 'clk_i': clk_tog = int(tog)
T = t1 - t0; cycles = clk_tog / 2
# 3) emit Tcl
def esc(s): return s.replace('[', '\\[').replace(']', '\\]')
lines = []; ann = 0; ann_flop = 0; missing = 0; tog_sum = 0.0
for net, (inst, pin, typ) in drv.items():
    a = act.get(net)
    if a is None: missing += 1; continue
    tog, high = a; activity = tog / cycles; duty = high / T
    tog_sum += activity
    lines.append(f'spa {{{esc(inst)}/{pin}}} {activity:.6g} {duty:.6g}')
    ann += 1; ann_flop += net in flopq
# primary inputs
for net, (tog, high) in act.items():
    if net.split('[')[0] in ('rst_ni', 'start_i', 'clear_i', 'm_i', 'n_i', 'k_i', 'gnt_i', 'rvalid_i', 'rid_i', 'rdata_i'):
        lines.append(f'spp {{{esc(net)}}} {tog / cycles:.6g} {high / T:.6g}')
with gzip.open(out_tcl, 'wt') as f: f.write('\n'.join(lines) + '\n')
st = dict(cycles=cycles, sim_time=T, driver_nets=len(drv), annotated=ann, missing=missing, coverage=ann / len(drv),
          flop_q_nets=len(flopq), flop_q_annotated=ann_flop, flop_coverage=ann_flop / max(1, len(flopq)),
          mean_activity_annotated=tog_sum / max(1, ann), cell_types=typ_count)
json.dump(st, open(out_js, 'w'), indent=1); print(json.dumps({k: v for k, v in st.items() if k != 'cell_types'}))
