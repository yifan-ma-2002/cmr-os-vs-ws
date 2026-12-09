#!/usr/bin/env python3
# Copyright 2026 Yifan Ma. SPDX-License-Identifier: Apache-2.0 (see LICENSE_SW)
"""Parse hierarchical Yosys/ABC results.
import os; CMR_WS = os.environ.get('CMR_WS', '.')  # root of the original research workspace (see scripts/README.md)
- total area: 'Chip area for top module'
- per-module self area x total instance count (from the design-hierarchy tree) -> array / CE / SDOTP / accumulator shares
- sequential area, FF and latch counts from the aggregated design-hierarchy cell list
- ABC stime per module (max delay and the module it is in); paths crossing module boundaries are not visible."""
import json, re
from pathlib import Path
S = Path(CMR_WS, 'synth'); LIB = S / 'dl/NangateOpenCellLibrary_typical.lib'
area, seq, cur = {}, set(), None
for line in LIB.read_text().splitlines():
    m = re.match(r'\s*cell\s*\(\s*"?(\w+)"?\s*\)', line)
    if m: cur = m.group(1); continue
    if cur and cur not in area:
        a = re.match(r'\s*area\s*:\s*([\d.]+)', line)
        if a: area[cur] = float(a.group(1))
    if cur and re.match(r'\s*(ff|latch)\s*\(', line): seq.add(cur)

def short(n):
    n = n.lstrip('\\')
    return re.sub(r'^\$paramod(\$[0-9a-f]+)?\\', '', n).split('\\')[0]

def parse(n):
    r = S / 'runs' / n
    if not (r / 'done.txt').exists(): return None
    st = (r / 'stat.txt').read_text(); log = (r / 'yosys.log').read_text(errors='replace')
    res = dict(done=(r / 'done.txt').read_text().strip())
    tot = re.search(r"Chip area for top module '.*?':\s*([\d.]+)", st)
    res['total_area'] = float(tot.group(1)) if tot else None
    # per-module self area
    self_area = {short(m.group(1)): float(m.group(2)) for m in re.finditer(r"Chip area for module '(.*?)':\s*([\d.]+)", st)}
    hier = st.split('=== design hierarchy ===')[1]
    tree = re.findall(r'^( +)(\S+)\s+(\d+)\s*$', hier.split('Number of wires')[0], re.M)
    children, stack, inst = {}, [], {}
    for ind, name, cnt in tree:
        lvl = len(ind) // 2; name = short(name); cnt = int(cnt)
        stack = stack[:lvl - 1]
        if stack: children.setdefault(stack[-1][0], {})[name] = cnt
        mult = (stack[-1][1] if stack else 1) * cnt
        stack.append((name, mult)); inst[name] = inst.get(name, 0) + mult
    def sub(m):
        return self_area.get(m, 0) + sum(c * sub(ch) for ch, c in children.get(m, {}).items())
    res['subtree_area'] = {m: sub(m) for m in inst}
    res['module_total_area'] = {k: res['subtree_area'][k] * v for k, v in inst.items()}
    res['instances'] = inst
    agg = hier.split('Number of cells:')[1]
    cells = {m.group(1): int(m.group(2)) for m in re.finditer(r'^\s+(\S+)\s+(\d+)\s*$', agg, re.M)}
    res['seq_area'] = sum(area[c] * k for c, k in cells.items() if c in seq)
    res['ff'] = sum(k for c, k in cells.items() if c in seq and not c.startswith(('DLH', 'DLL', 'TLAT')))
    res['latch_mapped'] = sum(k for c, k in cells.items() if c.startswith(('DLH', 'DLL', 'TLAT')))
    res['latch_unmapped'] = sum(k for c, k in cells.items() if 'DLATCH' in c)
    res['unmapped_other'] = {c: k for c, k in cells.items() if c.startswith('$') and 'DLATCH' not in c}
    res['buf_area'] = sum(area[c] * k for c, k in cells.items() if c.startswith(('BUF', 'CLKBUF')))
    res['n_cells'] = sum(cells.values())
    # ABC per module
    best = (0.0, None, None)
    for blk in re.split(r'Extracting gate netlist of module `', log)[1:]:
        mod = short(blk.split("'")[0])
        d = re.search(r'ABC: WireLoad = .*?Delay =\s*([\d.]+) ps', blk)
        sp = re.search(r'ABC: Start-point = \S+ \((.*?)\)\.\s+End-point = \S+ \((.*?)\)\.', blk)
        if d and float(d.group(1)) > best[0]: best = (float(d.group(1)), mod, (sp.group(1), sp.group(2)) if sp else None)
    res['abc_max_delay_ps'], res['abc_max_module'], res['abc_max_path'] = best
    return res

NAMES = ['BASE_1x4', 'V5_1x4', 'V5_2x2', 'APK_1x4', 'TC_V5_1x4', 'TC_V5_2x2', 'TC_APK_1x4', 'WSM_v1', 'ENGINE_ref']
out = {n: parse(n) for n in NAMES}
out = {k: v for k, v in out.items() if v}
(S / 'runs/summary.json').write_text(json.dumps(out, indent=1))
def g(o, key): return o['module_total_area'].get(key, 0)
ref = out.get('V5_1x4', {}).get('total_area'); base = out.get('BASE_1x4', {}).get('total_area')
print('| 候选 | 总面积 µm² | 相对 V5_1x4 | 相对 BASE | 64×opope_ce | 其中 SDOTP | 64×累加器 | 阵列外（供数/控制/存储） | 时序面积 | FF | 锁存器（未映射） | ABC 最长 ns | 所在模块 |')
print('|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|')
for n, o in out.items():
    ce, sd, acc = g(o, 'opope_ce'), g(o, 'opope_sdotp_wrapper'), g(o, 'opope_accumulator')
    rest = o['total_area'] - ce - acc if n != 'ENGINE_ref' else o['total_area'] - ce - acc
    rv = f"{o['total_area'] - ref:+.0f} ({(o['total_area'] / ref - 1) * 100:+.2f}%)" if ref else '—'
    rb = f"{(o['total_area'] / base - 1) * 100:+.2f}%" if base else '—'
    print(f"| {n} | {o['total_area']:.0f} | {rv} | {rb} | {ce:.0f} | {sd:.0f} | {acc:.0f} | {rest:.0f} | {o['seq_area']:.0f} | {o['ff']} | {o['latch_unmapped']} | {o['abc_max_delay_ps'] / 1000:.2f} | {o['abc_max_module']} |")
for n, o in out.items():
    print(n, 'unmapped:', o['unmapped_other'], '| path:', o['abc_max_path'])
