# Copyright 2026 Yifan Ma. SPDX-License-Identifier: Apache-2.0 (see LICENSE_SW)
"""sv2v conversion per candidate. Usage: convert.py NAME"""
import os; CMR_WS = os.environ.get('CMR_WS', '.')  # root of the original research workspace (see scripts/README.md)
import subprocess, sys, hashlib, json
from pathlib import Path
S = Path(CMR_WS, 'synth')
fl = Path('/tmp/flist_core.f').read_text().split()
inc = [x[len('+incdir+'):] for x in fl if x.startswith('+incdir+')]
defs = [x[len('+define+'):] for x in fl if x.startswith('+define+')]
files = [x for x in fl if not x.startswith('+')]
REPO = f'{CMR_WS}/src/opope/opope'
# same HCI wide-compat replacement as the E2 runs (behaviour-identical for this core-only cut; kept for source parity)
V5 = Path(CMR_WS, 'round/overlay_v5'); AP = Path(CMR_WS, 'apack/rtl_overlay_apack'); WS = Path(CMR_WS, 'round')
TC = Path(CMR_WS, 'tilecnt/rtl_overlay_tilecnt')
APIPE = Path(CMR_WS, 'apipe/rtl_overlay_apipe')
DEEPOV = Path(CMR_WS, 'deep/rtl_overlay_deep')
ENG = Path(CMR_WS, 'synth/compat/cm3_engine_yosys.sv')  # yosys-compat copy (formal + E2 regression)
COMMON = ['-DCM3_PIPE_ARB', "-DCM3_C_BASE=32'h01000000"]
V5D = ['-DCM3_NSLOTS=3', '-DCM3_NEXT_REGS=1', '-DCM3_INFLIGHT_LOOK=1']
CAND = {
  'BASE_1x4': ([ENG, V5 / 'rtl/cm3_core.sv'], 'cm3_os_synth_top', ['-DCM3_NSLOTS=2']),
  'V5_1x4':   ([ENG, V5 / 'rtl/cm3_core.sv'], 'cm3_os_synth_top', V5D),
  'V5_2x2':   ([ENG, V5 / 'rtl/cm3_core.sv'], 'cm3_os_synth_top', V5D + ['-DCM3_MODE_2X2']),
  'APK_1x4':  ([ENG, AP / 'rtl/cm3_core.sv'], 'cm3_os_synth_top', V5D + ['-DCM3_A_PACK']),
  'ENGINE_ref': ([ENG], 'cm3_engine_synth_top', V5D),
  'TC_V5_1x4':  ([ENG, TC / 'rtl/cm3_core.sv'], 'cm3_os_synth_top', V5D),
  'TC_V5_2x2':  ([ENG, TC / 'rtl/cm3_core.sv'], 'cm3_os_synth_top', V5D + ['-DCM3_MODE_2X2']),
  'TC_APK_1x4': ([ENG, TC / 'rtl/cm3_core.sv'], 'cm3_os_synth_top', V5D + ['-DCM3_A_PACK']),
  'AP_APK_1x4': ([ENG, APIPE / 'rtl/cm3_core.sv'], 'cm3_os_synth_top', V5D + ['-DCM3_A_PACK', '-DCM3_ADDR_PIPE']),
  'AP_V5_2x2':  ([ENG, APIPE / 'rtl/cm3_core.sv'], 'cm3_os_synth_top', V5D + ['-DCM3_MODE_2X2', '-DCM3_ADDR_PIPE']),
  'AP_D4_APK': ([ENG, APIPE / 'rtl/cm3_core.sv'], 'cm3_os_synth_top', [d for d in V5D if 'NSLOTS' not in d] + ['-DCM3_NSLOTS=4', '-DCM3_A_PACK', '-DCM3_ADDR_PIPE']),
  'AP_D5_APK': ([ENG, APIPE / 'rtl/cm3_core.sv'], 'cm3_os_synth_top', [d for d in V5D if 'NSLOTS' not in d] + ['-DCM3_NSLOTS=5', '-DCM3_IDW=3', '-DCM3_A_PACK', '-DCM3_ADDR_PIPE']),
  'AP_D4N_APK': ([ENG, DEEPOV / 'rtl/cm3_core.sv'], 'cm3_os_synth_top', [d for d in V5D if 'NSLOTS' not in d] + ['-DCM3_NSLOTS=4', '-DCM3_A_PACK', '-DCM3_ADDR_PIPE', '-DCM3_ARB_NOMOD']),
  'AP_3N_APK': ([ENG, DEEPOV / 'rtl/cm3_core.sv'], 'cm3_os_synth_top', V5D + ['-DCM3_A_PACK', '-DCM3_ADDR_PIPE', '-DCM3_ARB_NOMOD']),
  'WSM_v1':   ([WS / 'rtl/cm3_ws_core.sv'], 'cm3_ws_synth_top', ['-DCM3_IDW=2']),
}
name = sys.argv[1]; extra, top, d = CAND[name]
extra = extra + [S / {'cm3_ws_synth_top': 'wrap_ws.sv', 'cm3_engine_synth_top': 'wrap_engine.sv'}.get(top, 'wrap_os.sv')]
out = S / 'conv' / f'{name}.v'
cmd = [str(S / 'tools/sv2v'), '--top=' + top, '-w', str(out)] + ['-I' + i for i in inc] + ['-D' + x for x in defs] + COMMON + d + files + [str(p) for p in extra]
r = subprocess.run(cmd, capture_output=True, text=True, cwd=REPO)
(S / 'conv' / f'{name}.sv2v.log').write_text(r.stdout + r.stderr)
meta = dict(name=name, top=top, defines=defs + [x[2:] for x in COMMON + d], rc=r.returncode,
            candidate_sources={str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in extra},
            out_sha256=hashlib.sha256(out.read_bytes()).hexdigest() if out.exists() else None, n_files=len(files) + len(extra))
(S / 'conv' / f'{name}.json').write_text(json.dumps(meta, indent=1))
print(name, 'rc', r.returncode, (r.stderr or '')[-600:])
