# Copyright 2026 Yifan Ma. SPDX-License-Identifier: Apache-2.0 (see LICENSE_SW)
"""Remove simulation-only system tasks ($display/$finish) that sv2v emits for $fatal in fpnew_pkg default branches.
import os; CMR_WS = os.environ.get('CMR_WS', '.')  # root of the original research workspace (see scripts/README.md)
Records counts and SHA256 before/after. Usage: strip_sim.py NAME"""
import re, sys, hashlib, json
from pathlib import Path
p = Path(f'{CMR_WS}/synth/conv/{sys.argv[1]}.v'); t = p.read_text()
before = hashlib.sha256(t.encode()).hexdigest()
lines = t.split('\n'); removed = []
out = []
for i, l in enumerate(lines):
    s = l.strip()
    if s.startswith('$finish') or (s.startswith('$display(') and 'Fatal' in s):
        removed.append((i + 1, s[:120])); continue
    out.append(l)
t2 = '\n'.join(out); p.write_text(t2)
meta = json.loads((p.with_suffix('.json')).read_text())
meta['strip_sim'] = dict(before_sha256=before, after_sha256=hashlib.sha256(t2.encode()).hexdigest(), removed=removed)
p.with_suffix('.json').write_text(json.dumps(meta, indent=1))
print(sys.argv[1], 'removed', len(removed))
