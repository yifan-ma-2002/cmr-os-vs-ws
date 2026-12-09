# Copyright 2026 Yifan Ma. SPDX-License-Identifier: Apache-2.0 (see LICENSE_SW)
"""WSM v1 copy of check_fp.py (2026-11-13): identical exact binary16 fused-RNE reference and strict per-output k order;
the OS phase assertion is removed (WS has no output phases). Reference arithmetic loaded from frozen_fp16_reference.py next to this file."""
import ast
import csv
import hashlib
import json
import sys
from fractions import Fraction
from functools import lru_cache
from pathlib import Path

ROOT=Path(__file__).resolve().parent
# Load only arithmetic from the frozen reference, never its old fitted predictor.
tree=ast.parse((ROOT/'frozen_fp16_reference.py').read_text())
names={'f16_fraction','pow2','round_even','fraction_to_f16','fma','h','av','bv','cv'}
namespace={'Fraction':Fraction}
exec(compile(ast.Module(body=[n for n in tree.body if isinstance(n,ast.FunctionDef) and n.name in names],type_ignores=[]),'<frozen-fp16-arithmetic>','exec'),namespace)
fma=lru_cache(maxsize=65536)(namespace['fma'])
h=lru_cache(maxsize=8192)(namespace['h'])


def check(trace,writes,m,n,k,mode):
    state=[h(((7*mm+nn)%31)-15) for mm in range(m) for nn in range(n)]
    next_k=[0]*(m*n)
    count=0
    with Path(trace).open() as f:
        assert f.readline().strip()=='event,m,n,k,phase,a_bits,b_bits,acc_bits'
        for line in f:
            event,mm,nn,kk,phase,a,b,c=line.strip().split(',')
            mm,nn,kk,phase=int(mm),int(nn),int(kk),int(phase)
            assert event=='fp' and 0<=mm<m and 0<=nn<n and 0<=kk<k
            idx=mm*n+nn
            assert kk==next_k[idx], f'order {mm,nn,kk}'
            a,b,c=int(a,16),int(b,16),int(c,16)
            assert a==h(((mm+2*kk)%3)-1) and b==h(((kk+2*nn)%3)-1),f'operand {mm,nn,kk}'
            assert c==state[idx],f'feedback {mm,nn,kk}: {c:04x} != {state[idx]:04x}'
            state[idx]=fma(a,b,c); next_k[idx]+=1; count+=1
    assert count==m*n*k and all(x==k for x in next_k), 'incomplete FP trace'
    seen=set()
    with Path(writes).open() as f:
        for row in csv.DictReader(f):
            if row['event']!='write': continue
            mm,nn=int(row['m']),int(row['n'])
            assert 0<=mm<m and 0<=nn<n and (mm,nn) not in seen, 'invalid/duplicate write'
            seen.add((mm,nn))
            assert int(row['value_bits'],16)==state[mm*n+nn],f'write mismatch {mm,nn}'
    assert len(seen)==m*n, 'missing final output'
    raw=b''.join(x.to_bytes(2,'little') for x in state)
    return {'status':'PASS','entries':count,'outputs':m*n,'mismatches':0,'first_mismatch':None,
            'output_le_sha256':hashlib.sha256(raw).hexdigest(),'reference':'exact Fraction fused FP16 RNE; finite frozen integer stimulus'}


if __name__=='__main__':
    if sys.argv[1:] == ['self-test']:
        assert h(1)==0x3c00 and fma(0x3c00,0x3c00,0xbc00)==0
        assert namespace['fraction_to_f16'](Fraction(1,2**24))==1
        assert namespace['fraction_to_f16'](Fraction(1,2**25))==0
        # Distinguishes fused from multiply-then-add rounding.
        a,b,c=0x3c01,0x3bfe,0xbc00
        fused=fma(a,b,c)
        split=fma(h(1),fma(a,b,0),c)
        assert fused!=split
        print(json.dumps({'status':'PASS','fused':hex(fused),'split':hex(split)}))
