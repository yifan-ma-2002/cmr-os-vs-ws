#!/usr/bin/env python3
# Copyright 2026 Yifan Ma. SPDX-License-Identifier: Apache-2.0 (see LICENSE_SW)
"""Frozen R1 prediction plus exact finite binary16 FMA/RNE trace checker."""
from __future__ import annotations
import argparse, csv, hashlib, json, math
from fractions import Fraction
from pathlib import Path
from mechanism_model import Job, Service, Config, simulate

ROOT = Path(__file__).resolve().parents[2]
CASES = json.loads((ROOT / 'config/cases.json').read_text())['cases']
ANCHORS = {'1x4': ((8,896,896,355131),(12,896,896,710283)), '2x2': ((8,896,896,381064),(12,896,896,381064))}

def f16_fraction(bits: int) -> Fraction:
    sign = -1 if bits >> 15 else 1; exp=(bits>>10)&31; frac=bits&1023
    if exp == 31: raise ValueError('non-finite input outside frozen R1 data')
    if exp == 0: return Fraction(sign*frac, 1) * pow2(-24)
    return Fraction(sign*(1024+frac), 1) * pow2(exp-25)

def pow2(exp: int) -> Fraction:
    return Fraction(1 << exp, 1) if exp >= 0 else Fraction(1, 1 << -exp)

def round_even(q: Fraction) -> int:
    n,d=q.numerator,q.denominator; a,r=divmod(n,d)
    return a + (2*r>d or (2*r==d and a&1))

def fraction_to_f16(x: Fraction) -> int:
    if not x: return 0
    sign=0x8000 if x<0 else 0; x=abs(x)
    e=x.numerator.bit_length()-x.denominator.bit_length()
    while x < pow2(e): e-=1
    while x >= pow2(e+1): e+=1
    if e > 15: return sign | 0x7c00
    if e >= -14:
        mant=round_even(x * pow2(10-e))
        if mant == 2048: mant=1024; e+=1
        if e > 15: return sign | 0x7c00
        return sign | ((e+15)<<10) | (mant-1024)
    sub=round_even(x * (1<<24))
    if sub == 1024: return sign | 0x0400
    return sign | sub

def fma(a:int,b:int,c:int) -> int:
    return fraction_to_f16(f16_fraction(a)*f16_fraction(b)+f16_fraction(c))
def h(x:int)->int: return fraction_to_f16(Fraction(x))
def av(m,k): return ((m+2*k)%3)-1
def bv(k,n): return ((k+2*n)%3)-1
def cv(m,n): return ((7*m+n)%31)-15

def baseline(case,mode):
    m,n,k=case['M'],case['N'],case['K']; r,c=(16,16) if mode=='2x2' else (8,32)
    mp=math.ceil(m/r)*r; np=math.ceil(n/c)*c; u=Fraction(m*n,mp*np)
    g=math.ceil(mp*np*k/64)
    q=32*(math.ceil(2*k*mp/32)+math.ceil(2*k*np/32)+2*math.ceil(2*mp*np/32))
    return {'U':float(u),'tail_score':float(u),'geometry_bandwidth':max(g,q/32)}

def raw_model(m,n,k,mode,lat):
    # All predictions use the state machine: request depth 4, read credits 2
    # retained through installation, single write staging, phase advance and C
    # load/write ownership drive its completion cycle.  No average-bandwidth
    # projection is used as a prediction input.
    # DUT cm3_core always transfers complete physical tile beats: C has 16
    # reads and 16 writes per tile; masked lanes suppress only computation/
    # byte enables.  Run the lifecycle state machine on the padded physical
    # tile extent so its requests and C ownership match that contract.
    rows,cols=(16,16) if mode=='2x2' else (8,32)
    pm=math.ceil(m/rows)*rows; pn=math.ceil(n/cols)*cols
    r=simulate([Job('x',pm,pn,k,mode=mode)], Service(read_latency=lat), Config())
    return r.cycles,dict(r.service_counts),dict(r.cycle_reasons),dict(r.queue_peaks)

def calibration(lat:int):
    out={}
    for mode, anchors in ANCHORS.items():
        xs=[raw_model(m,n,k,mode,lat)[0] for m,n,k,_ in anchors]; ys=[y for *_,y in anchors]
        scale=sum(x*y for x,y in zip(xs,ys))/sum(x*x for x in xs)
        intercept=0.0
        identifiable='non-negative origin-constrained least-squares scale; two same-K anchors cannot identify an independent start/drain intercept'
        out[mode]={'raw_anchors':xs,'actual_anchors':ys,'scale':scale,'intercept':intercept,'identifiability':identifiable}
    return out

def predict(path:Path):
    lat=1; cal=calibration(lat); rows=[]
    for case in CASES:
        item={'id':case['id'],'M':case['M'],'N':case['N'],'K':case['K'],'modes':{}}
        for mode in ('2x2','1x4'):
            raw,counts,reasons,peaks=raw_model(case['M'],case['N'],case['K'],mode,lat); cc=cal[mode]
            item['modes'][mode]={'T_raw':raw,'T_pred':round(cc['scale']*raw+cc['intercept']),'service_beats':counts,'cycle_reasons':reasons,'queue_peaks':peaks,'baseline':baseline(case,mode)}
        item['selection']='2x2' if item['modes']['2x2']['T_pred'] <= item['modes']['1x4']['T_pred'] else '1x4'
        item['tail_selection']='2x2' if item['modes']['2x2']['baseline']['tail_score'] >= item['modes']['1x4']['baseline']['tail_score'] else '1x4'
        item['geometry_selection']='2x2' if item['modes']['2x2']['baseline']['geometry_bandwidth'] <= item['modes']['1x4']['baseline']['geometry_bandwidth'] else '1x4'
        rows.append(item)
    text=json.dumps({'schema':1,'status':'PREFREEZE','source_service':'one-cycle behavioral SRAM return, PIPE_ARB=1, two read credits held through install, one write staging held through grant','calibration':cal,'rows':rows},indent=2,sort_keys=True)+'\n'
    if str(path) == '-': print(text,end='')
    else: path.write_text(text)

def check_trace(path:Path, writes:Path, m:int,n:int,k:int):
    state={(mm,nn):h(cv(mm,nn)) for mm in range(m) for nn in range(n)}; seen=set()
    with path.open(newline='') as f:
        for row in csv.DictReader(f):
            mm,nn,kk,phase=(int(row[x]) for x in ('m','n','k','phase')); a,b,c=(int(row[x],16) for x in ('a_bits','b_bits','acc_bits')); key=(mm,nn,kk,phase)
            if key in seen: raise AssertionError(f'duplicate advance {key}')
            seen.add(key)
            if a != h(av(mm,kk)) or b != h(bv(kk,nn)): raise AssertionError(f'operand mismatch {key}')
            if c != state[mm,nn]: raise AssertionError(f'FP16 feedback mismatch {key}: got {c:04x} expected {state[mm,nn]:04x}')
            state[mm,nn]=fma(a,b,c)
    if len(seen)!=m*n*k: raise AssertionError(f'fp trace entries {len(seen)} != {m*n*k}')
    actual={}
    with writes.open(newline='') as f:
        for row in csv.DictReader(f):
            if row['event'] == 'write': actual[int(row['m']),int(row['n'])]=int(row['value_bits'],16)
    if len(actual) != m*n: raise AssertionError(f'final writes {len(actual)} != {m*n}')
    for coord,bits in state.items():
        if actual.get(coord) != bits: raise AssertionError(f'final FP16 writeback mismatch {coord}: got {actual.get(coord)} expected {bits:04x}')
    digest=hashlib.sha256(''.join(f'{state[x]:04x}' for x in sorted(state)).encode()).hexdigest()
    return {'entries':len(seen),'expected_entries':m*n*k,'final_bits_sha256':digest,'status':'PASS'}

def main():
    ap=argparse.ArgumentParser(); sub=ap.add_subparsers(dest='cmd',required=True); p=sub.add_parser('predict'); p.add_argument('output',type=Path); c=sub.add_parser('check-trace'); c.add_argument('trace',type=Path); c.add_argument('--writes',type=Path,required=True); c.add_argument('--M',type=int,required=True); c.add_argument('--N',type=int,required=True); c.add_argument('--K',type=int,required=True); a=ap.parse_args()
    if a.cmd=='predict': predict(a.output)
    else: print(json.dumps(check_trace(a.trace,a.writes,a.M,a.N,a.K),sort_keys=True))
if __name__=='__main__': main()
