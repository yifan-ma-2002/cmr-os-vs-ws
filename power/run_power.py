# Copyright 2026 Yifan Ma. SPDX-License-Identifier: Apache-2.0 (see LICENSE_SW)
"""cm_power_20261209 gate-level activity runner. Usage: run_power.py build TAG | sim TAG M K N"""
import json, os, subprocess, sys, time
CMR_WS = os.environ.get('CMR_WS', '.')  # root of the original research workspace
from pathlib import Path
sys.path.insert(0, f'{CMR_WS}/round'); sv = sys.argv; sys.argv = [sv[0], 'x']
import run_ws_e2 as R
sys.argv = sv
P = Path(CMR_WS, 'power'); NL = Path(CMR_WS, 'eda/study/netlist')
DEEP = Path(CMR_WS, 'deep/rtl_overlay_deep'); APIPE = Path(CMR_WS, 'apipe/rtl_overlay_apipe'); OVL5 = Path(CMR_WS, 'round/overlay_v5')
COMMON = ['--trace', '--trace-underscore', '-DCM3_GL', '-DCM3_PWR_DATA', R.C_BASE_DEF]
CFG = {
  'D4N': dict(top='cm3_tb', ov=DEEP, net='AP_D4N_APK_flat.v', defs=['-DCM3_NEXT_REGS=1', '-DCM3_INFLIGHT_LOOK=1', '-DCM3_A_PACK', '-DCM3_ADDR_PIPE', '-DCM3_NSLOTS=4', '-DCM3_ARB_NOMOD']),
  'V52P': dict(top='cm3_tb', ov=APIPE, net='AP_V5_2x2_flat.v', defs=['-DCM3_MODE_2X2', '-DCM3_ADDR_PIPE', '-DCM3_NSLOTS=3', '-DCM3_NEXT_REGS=1', '-DCM3_INFLIGHT_LOOK=1']),
  'WSM': dict(top='cm3_ws_tb', ov=OVL5, net='WSM_v1_flat.v', defs=['-DCM3_IDW=2']),
}
def files(tag):
    c = CFG[tag]; ov = c['ov']
    if c['top'] == 'cm3_tb':
        lst = [ov / 'rtl/cm3_engine.sv', ov / 'rtl/cm3_core.sv', ov / 'rtl/cm3_hci_bridge.sv', ov / 'tb/cm3_service.sv', P / 'tb/cm3_tb.sv']
    else:
        lst = [OVL5 / 'rtl/cm3_hci_bridge.sv', OVL5 / 'tb/cm3_service.sv', Path(CMR_WS, 'round/rtl/cm3_ws_core.sv'), P / 'tb/cm3_ws_tb.sv']
    return (ov, lst + [NL / c['net'], P / 'nangate_cells_notrace.v'])
if sv[1] == 'build':
    tag = sv[2]; R.W = P
    print(json.dumps(R.build(tag, files(tag), CFG[tag]['top'], CFG[tag]['defs'] + COMMON)), flush=True)
if sv[1] == 'sim':
    tag, M, K, N = sv[2], int(sv[3]), int(sv[4]), int(sv[5]); c = CFG[tag]
    cid = f'PW_{tag}_{M}_{K}_{N}'; out = P / 'runs' / cid
    if out.exists(): import shutil; shutil.rmtree(out)
    (out / 'results/raw').mkdir(parents=True)
    fifo = out / 'gl.fifo'; os.mkfifo(fifo)
    binary = P / 'build' / tag / f"V{c['top']}"
    scope = c['top'] + '.gl'
    t = time.monotonic()
    cnt = subprocess.Popen([str(P / 'vcdtog'), str(fifo), str(out / 'toggles.tsv'), scope])
    cmd = [str(binary), f'+M={M}', f'+N={N}', f'+K={K}', f'+CASE={cid}', f'+GLDUMP={fifo}']
    with open(out / 'run.log', 'w') as log: rc = subprocess.run(cmd, cwd=out, stdout=log, stderr=subprocess.STDOUT).returncode
    cnt.wait(); fifo.unlink()
    for fp in (out / 'results/raw').glob('*'): fp.unlink()
    txt = (out / 'run.log').read_text(errors='replace')
    import re
    eq = R.fields(re.search(r'^GL_EQ.*$', txt, re.M).group()) if 'GL_EQ' in txt else None
    lk = R.fields(re.search(r'^LINK_SUMMARY.*$', txt, re.M).group()) if 'LINK_SUMMARY' in txt else None
    man = dict(id=cid, tag=tag, M=M, K=K, N=N, rc=rc, counter_rc=cnt.returncode, elapsed_s=round(time.monotonic() - t, 1), gl_eq=eq, link=lk,
               binary_sha256=R.digest(binary), toggles_sha256=R.digest(out / 'toggles.tsv'), command=cmd)
    R.save(out / 'manifest.json', man); print(json.dumps(man), flush=True)
