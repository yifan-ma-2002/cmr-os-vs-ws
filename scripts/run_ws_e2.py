#!/usr/bin/env python3
# Copyright 2026 Yifan Ma. SPDX-License-Identifier: Apache-2.0 (see LICENSE_SW)
"""WSM v1 round runner (2026-11-13, Claude cloud workspace).
import os; CMR_WS = os.environ.get('CMR_WS', '.')  # root of the original research workspace (see scripts/README.md)
Stages: identity | build_gate | gate | build_v5 | build_ws | ws_smoke | ws_holdout | os_holdout.
Build flags for OS mirror run_holdout.py / run_q2.py (2026-10-26)."""
import hashlib, json, os, re, shutil, subprocess, sys, time, datetime
from pathlib import Path

W = Path(__file__).resolve().parent
REPO = Path(CMR_WS, 'src/opope/opope')
BUNDLE = Path(CMR_WS, 'src')
SNAP = BUNDLE / 'snapshot'
OVL = W / 'overlay_v5'
VL = shutil.which('verilator')
VL = os.environ.get('CMR_VERILATOR', VL)  # evidence runs require the pinned 5.034; 5.020 is used only for non-evidence debugging
BENDER = Path(CMR_WS, 'tools/bender')
RES = W / 'results'
C_BASE_DEF = "-DCM3_C_BASE=32'h01000000"
V5_DEFS = ['-DCM3_NSLOTS=3', '-DCM3_NEXT_REGS=1', '-DCM3_INFLIGHT_LOOK=1']
sys.path.insert(0, str(W / 'osref/ref')); sys.path.insert(0, str(W / 'tb'))

def sh(*a, **k): return subprocess.check_output(list(a), text=True, **k).strip()
def digest(p):
    h = hashlib.sha256()
    with open(p, 'rb') as f:
        for b in iter(lambda: f.read(1 << 20), b''): h.update(b)
    return h.hexdigest()
def now(): return datetime.datetime.now(datetime.timezone.utc).isoformat()
def fields(line): return {k: int(v) for k, v in re.findall(r'(\w+)=(-?\d+)', line)}
def save(p, v): Path(p).write_text(json.dumps(v, indent=2, ensure_ascii=False))

def identity():
    lock = REPO / 'Bender.lock'
    pins, name = {}, None
    for line in lock.read_text().splitlines():
        m = re.match(r'^  ([A-Za-z0-9_-]+):$', line)
        if m: name = m.group(1)
        m = re.match(r'^    revision: (\S+)', line)
        if m and name:
            cos = list((REPO / '.bender/git/checkouts').glob(name + '-*'))
            pins[name] = {'lock': m.group(1), 'checkouts': [sh('git', '-C', str(c), 'rev-parse', 'HEAD') for c in cos]}
    v = {'date_utc': now(), 'environment': 'Claude cloud workspace (Anthropic cloud container), NOT the Ubuntu VM',
         'verilator': sh(VL, '--version'), 'verilator_source': os.environ.get('CMR_VL_SOURCE', 'unknown'),
         'bender': sh(str(BENDER), '--version'),
         'compiler': sh('g++', '--version').splitlines()[0], 'python': sys.version.split()[0], 'kernel': sh('uname', '-r'), 'nproc': os.cpu_count(),
         'base_repo': {'archive_sha256': digest(os.environ.get('CMR_OPOPE_TAR', f'{CMR_WS}/opope_2457078a.tar')),
                       'Bender.lock_sha256': digest(lock)},
         'dependency_pins': pins,
         'snapshot_sha256': {str(p.relative_to(SNAP)): digest(p) for p in sorted(SNAP.glob('*/*.sv'))},
         'overlay_v5_sha256': {str(p.relative_to(OVL)): digest(p) for p in sorted(OVL.glob('*/*.sv'))},
         'ws_sources_sha256': {str(p.relative_to(W)): digest(p) for p in sorted(list((W / 'rtl').glob('*.sv')) + list((W / 'tb').glob('*')))}}
    v['all_pinned'] = all(len(x['checkouts']) == 1 and x['checkouts'][0] == x['lock'] for x in pins.values())
    ref = json.loads((BUNDLE / 'ref/exploration_environment.json').read_text())
    v['vm_reference'] = {k: ref[k] for k in ('base_head', 'verilator', 'bender', 'compiler', 'kernel')}
    v['snapshot_matches_vm_record'] = v['snapshot_sha256'] == ref['source_sha256']['main']
    v['verilator_matches_pinned'] = v['verilator'] == ref['verilator']
    v['bender_matches'] = v['bender'] == ref['bender']
    return v

def deps_base(src):
    deps = sh(str(BENDER), 'script', 'verilator', '--vlog-arg=-sv', cwd=REPO)
    orig = deps
    for pair in ('interco/hci_router', 'interco/hci_router_reorder', 'core/hci_core_fifo'):
        nm = pair.split('/')[-1]
        old = str(REPO / f'.bender/git/checkouts/hci-828c47196dfd35d4/rtl/{pair}.sv')
        assert old in deps, f'missing locked HCI input {pair}'
        deps = deps.replace(old, str(src / f'rtl/{nm}_wide_compat.sv'))
    return orig, deps

def build(tag, files, top, defs):
    obj = W / 'build' / tag
    if obj.exists(): shutil.rmtree(obj)
    obj.mkdir(parents=True)
    src = files[0]
    orig, deps = deps_base(src)
    (obj / 'deps.original.f').write_text(orig + '\n')
    deps += '\n' + '\n'.join(str(p) for p in files[1]) + '\n'
    (obj / 'deps.f').write_text(deps)
    args = [VL, '--binary', '--assert', '--timing', '--bbox-unsup', '-Wno-fatal', '-Wno-lint', '-Wno-BLKANDNBLK',
            '-Wno-UNOPTFLAT', '-Wno-MODDUP', '--top-module', top, '--build-jobs', '2', '-DCM3_PIPE_ARB',
            '-Mdir', str(obj), '-f', str(obj / 'deps.f')] + list(defs)
    (obj / 'command.json').write_text(json.dumps(args))
    t = time.monotonic()
    with open(obj / 'build.log', 'w') as log:
        rc = subprocess.run(args, cwd=REPO, stdout=log, stderr=subprocess.STDOUT).returncode
    r = {'tag': tag, 'top': top, 'defines': list(defs), 'rc': rc, 'elapsed_s': round(time.monotonic() - t, 1), 'command': args}
    if rc == 0: r['binary_sha256'] = digest(obj / f'V{top}')
    save(obj / 'build.json', r)
    return r

def os_files(src):
    return (src, [src / f for f in ('rtl/cm3_engine.sv', 'rtl/cm3_core.sv', 'rtl/cm3_hci_bridge.sv', 'tb/cm3_service.sv', 'tb/cm3_tb.sv')])

def ws_files():
    return (OVL, [OVL / 'rtl/cm3_hci_bridge.sv', OVL / 'tb/cm3_service.sv', W / 'rtl/cm3_ws_core.sv', W / 'tb/cm3_ws_tb.sv'])

def run(tag, top, case_id, mode, M, K, N, service, out_root, limit_s=4 * 3600, cap=3_000_000):
    out = out_root / case_id
    if out.exists(): shutil.rmtree(out)
    (out / 'results/raw').mkdir(parents=True)
    binary = W / 'build' / tag / f'V{top}'
    cmd = [str(binary), f'+M={M}', f'+N={N}', f'+K={K}', f'+CASE={case_id}']
    if service: cmd.append(f'+SERVICE={service}')
    man = {'id': case_id, 'build': tag, 'organization': mode, 'M': M, 'K': K, 'N': N, 'service': service, 'command': cmd,
           'binary_sha256': digest(binary), 'start_utc': now(), 'status': 'RUNNING'}
    t = time.monotonic()
    with open(out / 'run.log', 'w') as log:
        try: rc = subprocess.run(cmd, cwd=out, stdout=log, stderr=subprocess.STDOUT, timeout=limit_s).returncode
        except subprocess.TimeoutExpired: rc = 'TIMEOUT'
    man['elapsed_s'] = round(time.monotonic() - t, 1); man['end_utc'] = now(); man['rc'] = rc
    text = (out / 'run.log').read_text(errors='replace')
    man['log_sha256'] = digest(out / 'run.log')
    try:
        assert rc == 0, f'RTL exit {rc}: ' + text[-400:]
        if top == 'cm3_tb':
            man['metrics'] = fields(re.search(r'^CM3_METRICS.*$', text, re.M).group())
        else:
            man['metrics'] = fields(re.search(r'^WS_METRICS.*$', text, re.M).group())
        man['completion'] = fields(re.search(r'^LINK_SUMMARY.*$', text, re.M).group())
        man['T_external'] = man['completion']['T_external']
        assert man['T_external'] <= cap, 'exceeds contract cycle cap'
        raw = out / 'results/raw'
        if top == 'cm3_tb':
            from check_fp import check
        else:
            from check_fp_ws import check
        man['numerical_check'] = check(raw / f'{case_id}_j0_fp.csv', raw / f'{case_id}_j0.csv', M, N, K, mode)
        man['trace_files'] = [{'path': str(p.relative_to(out)), 'sha256': digest(p), 'bytes': p.stat().st_size} for p in sorted(raw.iterdir())]
        man['status'] = 'PASS'
    except Exception as e:
        man['status'] = 'FAIL'; man['error'] = repr(e)[:2000]
    save(out / 'manifest.json', man)
    return man

GATE = [('h1_1x4_m8_k896_n128_s0', '1x4', 8, 896, 128, 0), ('h1_2x2_m8_k896_n128_s0', '2x2', 8, 896, 128, 0),
        ('h2_1x4_m8_k896_n896_s2', '1x4', 8, 896, 896, 2), ('h2_2x2_m8_k896_n896_s2', '2x2', 8, 896, 896, 2)]

def gate():
    root = RES / 'gate'; root.mkdir(parents=True, exist_ok=True)
    rows = []
    for cid, mode, M, K, N, s in GATE:
        ref = json.loads((BUNDLE / 'gate' / cid / 'manifest.json').read_text())
        m = run(f'GATE_{mode}', 'cm3_tb', 'gate_' + cid, mode, M, K, N, s, root)
        row = {'case': cid, 'status': m['status'], 'T_external': m.get('T_external'), 'T_ref': ref['T_external'],
               'metrics_equal': m.get('metrics') == ref['metrics'], 'completion_equal': m.get('completion') == ref['completion'],
               'output_sha_equal': m.get('numerical_check', {}).get('output_le_sha256') == ref['numerical_check']['output_le_sha256']}
        if not row['metrics_equal'] and m.get('metrics'):
            row['metric_diffs'] = {k: (m['metrics'].get(k), v) for k, v in ref['metrics'].items() if m['metrics'].get(k) != v}
        if m['status'] != 'PASS': row['error'] = m.get('error')
        row['PASS'] = m['status'] == 'PASS' and row['T_external'] == row['T_ref'] and row['metrics_equal'] and row['completion_equal'] and row['output_sha_equal']
        rows.append(row)
    res = {'date_utc': now(), 'rows': rows, 'PASS': all(r['PASS'] for r in rows)}
    save(root / 'gate_result.json', res)
    return res

def ws_holdout(ids=None):
    fz = json.loads((W / 'model/ws_predictions_frozen.json').read_text())
    root = RES / 'ws'; root.mkdir(parents=True, exist_ok=True)
    out = []
    for h in fz['holdout']:
        if ids and h['id'] not in ids: continue
        m = run('WS', 'cm3_ws_tb', f"{h['id']}_WS", 'ws', h['M'], h['K'], h['N'], 0, root)
        out.append({'run': m['id'], 'status': m['status'], 'T_external': m.get('T_external'), 'pred': h['pred_T_external'],
                    'err': (m['T_external'] / h['pred_T_external'] - 1) if m.get('T_external') else None,
                    'output_sha': m.get('numerical_check', {}).get('output_le_sha256'), 'elapsed_s': m['elapsed_s'], 'error': m.get('error')})
        save(root / 'progress.json', out)
    return out

def os_holdout():
    fz = json.loads((W / 'model/ws_predictions_frozen.json').read_text())
    root = RES / 'os_v5'; root.mkdir(parents=True, exist_ok=True)
    out = []
    for h in fz['holdout']:
        modes = ['1x4'] if h['os_v5_run_needed'] else []
        for mode in modes:
            m = run(f'V5_{mode}', 'cm3_tb', f"{h['id']}_V5_{mode}", mode, h['M'], h['K'], h['N'], 0, root)
            out.append({'run': m['id'], 'status': m['status'], 'T_external': m.get('T_external'), 'model': h['os_v5_model'][mode],
                        'output_sha': m.get('numerical_check', {}).get('output_le_sha256'), 'elapsed_s': m['elapsed_s'], 'error': m.get('error')})
            save(root / 'progress.json', out)
    return out

if __name__ == '__main__':
    stage = sys.argv[1]; RES.mkdir(exist_ok=True)
    if stage == 'identity':
        v = identity(); save(RES / 'identity.json', v)
        print(json.dumps({k: v[k] for k in ('verilator', 'bender', 'compiler', 'all_pinned', 'snapshot_matches_vm_record', 'verilator_matches_pinned', 'bender_matches')}, indent=1))
    elif stage == 'build_gate': print([build(f'GATE_{m}', os_files(SNAP), 'cm3_tb', ['-DCM3_MODE_2X2'] if m == '2x2' else []) for m in ('1x4', '2x2')])
    elif stage == 'gate': print(json.dumps(gate(), indent=1))
    elif stage == 'build_v5': print([build(f'V5_{m}', os_files(OVL), 'cm3_tb', (['-DCM3_MODE_2X2'] if m == '2x2' else []) + V5_DEFS + [C_BASE_DEF]) for m in ('1x4',)])
    elif stage == 'build_ws': print(build('WS', ws_files(), 'cm3_ws_tb', ['-DCM3_IDW=2', C_BASE_DEF]))
    elif stage == 'ws_smoke':
        M, K, N = map(int, sys.argv[2:5])
        print(json.dumps(run('WS', 'cm3_ws_tb', f'smoke_{M}_{K}_{N}', 'ws', M, K, N, 0, RES / 'smoke'), indent=1)[:3000])
    elif stage == 'ws_holdout': print(json.dumps(ws_holdout(sys.argv[2:] or None), indent=1))
    elif stage == 'os_holdout': print(json.dumps(os_holdout(), indent=1))
