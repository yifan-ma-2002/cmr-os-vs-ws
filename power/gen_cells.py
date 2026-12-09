# Copyright 2026 Yifan Ma. SPDX-License-Identifier: Apache-2.0 (see LICENSE_SW)
import re, sys
lib = open(sys.argv[1]).read()
need = set(sys.argv[2].split(','))
out = ['// Auto-generated zero-delay models from NangateOpenCellLibrary_typical.lib (cm_power_20261209)', '`timescale 1ns/1ps']
def blocks(text, kw):
    i = 0
    while True:
        m = re.compile(kw + r'\s*\(\s*"?([^")]*)"?\s*\)\s*\{').search(text, i)
        if not m: return
        d = 1; j = m.end()
        while d:
            c = text[j]
            if c == '{': d += 1
            elif c == '}': d -= 1
            j += 1
        yield m.group(1), text[m.end():j - 1]
        i = j
def conv(f):
    f = f.replace('!', '~').replace('+', '|').replace('*', '&')
    return f
for name, body in blocks(lib, r'\bcell'):
    if name not in need: continue
    pins = []
    for pn, pb in blocks(body, r'\bpin'):
        d = re.search(r'direction\s*:\s*(\w+)', pb).group(1)
        fn = re.search(r'function\s*:\s*"([^"]*)"', pb)
        pins.append((pn, d, fn.group(1) if fn else None))
    ports = [p[0] for p in pins]
    m = [f'module {name} (' + ', '.join(ports) + ');']
    for pn, d, fn in pins: m.append(f'  {d} {pn};')
    if name.startswith('DFF'):
        rn = 'RN' in ports; sn = 'SN' in ports
        m.append('  reg q;')
        m.append('  always @(posedge CK' + (' or negedge RN' if rn else '') + (' or negedge SN' if sn else '') + ')')
        cond = []
        if rn: cond.append("if (!RN) q <= 1'b0;")
        if sn: cond.append(("else " if rn else "") + "if (!SN) q <= 1'b1;")
        m.append('    begin ' + ' '.join(cond) + (' else ' if cond else ' ') + 'q <= D; end')
        if 'Q' in ports: m.append('  assign Q = q;')
        if 'QN' in ports: m.append('  assign QN = ~q;')
    else:
        for pn, d, fn in pins:
            if d == 'output':
                if fn in ('0', '1'): m.append(f"  assign {pn} = 1'b{fn};")
                else: m.append(f'  assign {pn} = {conv(fn)};')
    m.append('endmodule')
    out += m; need.discard(name)
assert not need, need
print('\n'.join(out))
