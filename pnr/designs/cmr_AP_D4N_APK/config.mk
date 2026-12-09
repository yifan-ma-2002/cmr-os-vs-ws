export DESIGN_NICKNAME = cmr_AP_D4N_APK
export DESIGN_NAME = cm3_os_synth_top
export PLATFORM    = nangate45
export VERILOG_FILES = $(CMR_NETLIST)  # flat Yosys netlist from synth/; the ORFS synthesis step was skipped and this netlist used as 1_synth.v
export SDC_FILE      = $(DESIGN_HOME)/$(PLATFORM)/cmr_AP_D4N_APK/constraint.sdc
export CORE_UTILIZATION = 40
export PLACE_DENSITY = 0.60
export TNS_END_PERCENT = 5
