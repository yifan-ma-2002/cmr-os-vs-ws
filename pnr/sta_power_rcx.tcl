# Copyright 2026 Yifan Ma. SPDX-License-Identifier: Apache-2.0 (see LICENSE_SW)
# cm_power_20261209 + cm_deep 修订 5：详细布线后 OpenRCX 抽取，并经 SPEF 写出/读回，确保 STA 与功耗真正使用抽取的寄生参数。
# (2026-12-09 发现：此前 report_rcx.tcl 只做了 extract_parasitics，没有 write_spef/read_spef，STA 实际没有线网寄生。)
# env: RES PLAT_DIR TAG OUT PERIOD ACTS
set R $::env(RES)
read_liberty $::env(PLAT_DIR)/lib/NangateOpenCellLibrary_typical.lib
read_db $R/5_route.odb
read_sdc $R/5_route.sdc
set_propagated_clock [all_clocks]
puts "=== NO PARASITICS (target-period SDC)"; report_wns
define_process_corner -ext_model_index 0 X
extract_parasitics -ext_model_file $::env(PLAT_DIR)/rcx_patterns.rules
set spef $::env(OUT)/$::env(TAG).spef
write_spef $spef
read_spef $spef
puts "=== RCX (SPEF read back)"
puts "=== R2R"
report_checks -path_delay max -from [all_registers -clock_pins] -to [all_registers -edge_triggered -data_pins] -path_group core_clock -group_count 1 -digits 3
puts "=== ANY"; report_checks -path_delay max -group_count 1 -digits 3 -format end
puts "=== HOLD"; report_checks -path_delay min -group_count 1 -digits 3 -format end
puts "=== WNS"; report_wns
puts "=== TNS"; report_tns
# ---- power at the RCX min period (reported in R2R above: period = target - r2r_slack); PERIOD env is the value used
if {$::env(ACTS) ne ""} {
  create_clock -name core_clock -period $::env(PERIOD) [get_ports clk_i]
  set_propagated_clock [all_clocks]
  puts "=== POWER_PERIOD $::env(PERIOD)"
  puts "=== VECTORLESS"; report_power -digits 6
  proc spa {n a d} {
    set p [get_pins -quiet $n]
    if {[llength $p] == 0} { incr ::spa_miss; return }
    incr ::spa_ok
    sta::set_power_pin_activity [lindex $p 0] $a $d
  }
  proc spp {n a d} {
    if {[llength [get_ports -quiet $n]] == 0} { incr ::spa_miss; return }
    incr ::spa_ok
    set_power_activity -input_ports $n -activity $a -duty $d
  }
  foreach a $::env(ACTS) {
    set ::spa_miss 0; set ::spa_ok 0
    puts "=== ACT $a"
    set t0 [clock seconds]; source $a
    puts "sourced in [expr [clock seconds]-$t0] s; annotated=$::spa_ok missing_pins=$::spa_miss"
    report_power -digits 6
  }
}
