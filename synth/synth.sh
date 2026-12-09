#!/bin/bash
# Copyright 2026 Yifan Ma. SPDX-License-Identifier: Apache-2.0 (see LICENSE_SW)
# usage: synth.sh NAME TOP
set -o pipefail
S=${CMR_WS:-.}/synth; N=$1; TOP=$2; LIB=$S/dl/NangateOpenCellLibrary_typical.lib; R=$S/runs/$N; mkdir -p $R
cat > $R/synth.ys <<YS
read_verilog -sv $S/conv/$N.v
hierarchy -check -top $TOP
synth -top $TOP
dfflibmap -liberty $LIB
abc -liberty $LIB -D 10000 -script "+strash;&get,-n;&fraig,-x;&put;scorr;dc2;dretime;retime,{D};strash;&get,-n;&dch,-f;&nf,{D};&put;buffer,-p;upsize,{D};dnsize,{D};topo;stime,-p"
opt_clean
tee -o $R/stat.txt stat -liberty $LIB -top $TOP
write_verilog -noattr $R/${N}_mapped.v
YS
t0=$(date +%s)
yosys -q -l $R/yosys.log $R/synth.ys > $R/stdout.txt 2>&1
echo "rc=$? elapsed_s=$(( $(date +%s)-t0 ))" > $R/done.txt
