#+FHDR--------------------------------------------------------------------
# Copyright 2025-2026 Hasunosora IC Design Club
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
#
# Licensed under the Solderpad Hardware License v 2.1 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
# https://solderpad.org/licenses/SHL-2.1/
#-------------------------------------------------------------------------
# FILE NAME: synth.tcl
# AUTHOR:    Onodera Tsusaki
#-------------------------------------------------------------------------
# PURPOSE: Generic Synopsys Design Compiler synthesis script for FuseSoC
#          (Edalize design_compiler backend)
#-------------------------------------------------------------------------

# -------------------------------------------------------------------------
# 1. Host & environment setup
# -------------------------------------------------------------------------
if {[info exists ::env(DC_MAX_CORES)] && $::env(DC_MAX_CORES) ne ""} {
    set max_cores $::env(DC_MAX_CORES)
} else {
    set max_cores 8
}
set_host_options -max_cores $max_cores

# Library configuration (CLI tool options take precedence; env vars as fallback)
if {![info exists target_library] || $target_library eq ""} {
    if {[info exists ::env(DC_TARGET_LIB)] && $::env(DC_TARGET_LIB) ne ""} {
        set target_library [list $::env(DC_TARGET_LIB)]
    } else {
        puts "ERROR: target_library is not set. Pass --target_library=... or set DC_TARGET_LIB."
        exit 1
    }
}

set synthetic_library [list dw_foundation.sldb]

# DC initializes link_library to "* your_library.db" by default; override unless user supplied --libs
if {![info exists link_library] || $link_library eq "" || [lsearch -exact $link_library "your_library.db"] >= 0} {
    if {[info exists ::env(DC_LINK_LIBS)] && $::env(DC_LINK_LIBS) ne ""} {
        set link_library [concat "*" $::env(DC_LINK_LIBS) $synthetic_library]
    } else {
        set link_library [concat "*" $target_library $synthetic_library]
    }
} else {
    if {[lsearch -exact $link_library "dw_foundation.sldb"] < 0} {
        lappend link_library "dw_foundation.sldb"
    }
}

puts "INFO: target_library    = $target_library"
puts "INFO: link_library      = $link_library"
puts "INFO: synthetic_library = $synthetic_library"

# Keep Verilog naming clean and preserve useful hierarchy diagnostics
set hdlin_auto_save_templates false
set verilogout_no_tri         true
set verilogout_show_unconnected_pins true
set_app_var compile_ultra_ungroup_dw false

# Optional retiming mode (off [default] / full)
if {[info exists ::env(DC_RETIME_MODE)] && $::env(DC_RETIME_MODE) ne ""} {
    set dc_retime_mode [string tolower $::env(DC_RETIME_MODE)]
} else {
    set dc_retime_mode "off"
}

# Optional clock gating for pipeline DFFs (0: off [default], 1: enable -gate_clock)
if {[info exists ::env(DC_GATE_CLOCK)] && $::env(DC_GATE_CLOCK) ne ""} {
    set dc_gate_clock $::env(DC_GATE_CLOCK)
} else {
    set dc_gate_clock 0
}
puts "INFO: DC_RETIME_MODE    = $dc_retime_mode"
puts "INFO: DC_GATE_CLOCK     = $dc_gate_clock"

# -------------------------------------------------------------------------
# 2. Extract vlogparam overrides from FuseSoC *.eda.yml
# -------------------------------------------------------------------------
proc extract_fusesoc_vlogparams {eda_yml_path} {
    if {![file exists $eda_yml_path]} {
        return ""
    }
    set fp [open $eda_yml_path r]
    set lines [split [read $fp] "\n"]
    close $fp

    set in_params 0
    set cur_name ""
    set cur_type ""
    set cur_val  ""
    set pairs [list]

    foreach line $lines {
        if {[regexp {^parameters:\s*$} $line]} {
            set in_params 1
            continue
        }
        if {$in_params && [regexp {^[A-Za-z0-9_]+:} $line]} {
            if {$cur_name ne "" && $cur_type eq "vlogparam" && $cur_val ne ""} {
                lappend pairs "${cur_name}=${cur_val}"
            }
            set in_params 0
            break
        }
        if {!$in_params} {
            continue
        }
        if {[regexp {^  ([A-Za-z0-9_]+):\s*$} $line -> pname]} {
            if {$cur_name ne "" && $cur_type eq "vlogparam" && $cur_val ne ""} {
                lappend pairs "${cur_name}=${cur_val}"
            }
            set cur_name $pname
            set cur_type ""
            set cur_val  ""
        } elseif {[regexp {^    paramtype:\s*(\S+)} $line -> ptype]} {
            set cur_type $ptype
        } elseif {[regexp {^    default:\s*(\S+)} $line -> pval]} {
            set cur_val $pval
        }
    }
    if {$in_params && $cur_name ne "" && $cur_type eq "vlogparam" && $cur_val ne ""} {
        lappend pairs "${cur_name}=${cur_val}"
    }
    return [join $pairs ","]
}

# Derive *.eda.yml path from READ_SOURCES (<name>-read-sources)
regsub -- {-read-sources$} $READ_SOURCES "" core_build_name
set eda_yml_file "${core_build_name}.eda.yml"
set elab_params [extract_fusesoc_vlogparams $eda_yml_file]
if {[info exists ::env(DC_ELAB_PARAMS)] && $::env(DC_ELAB_PARAMS) ne ""} {
    set elab_params $::env(DC_ELAB_PARAMS)
}
puts "INFO: TOP_MODULE   = $TOP_MODULE"
puts "INFO: ELAB_PARAMS  = $elab_params"
puts "INFO: REPORT_DIR   = $REPORT_DIR"

# -------------------------------------------------------------------------
# 3. Analyze & Elaborate RTL
# -------------------------------------------------------------------------
file mkdir work
define_design_lib work -path ./work

source -echo -verbose ${READ_SOURCES}.tcl

if {$elab_params ne ""} {
    if {![elaborate $TOP_MODULE -architecture verilog -library work -parameters $elab_params]} {
        puts "ERROR: elaborate failed for $TOP_MODULE with parameters: $elab_params"
        exit 1
    }
} else {
    if {![elaborate $TOP_MODULE -architecture verilog -library work]} {
        puts "ERROR: elaborate failed for $TOP_MODULE"
        exit 1
    }
}

current_design $TOP_MODULE
if {![link]} {
    puts "ERROR: link failed for $TOP_MODULE"
    exit 1
}
uniquify

# -------------------------------------------------------------------------
# 4. Apply Timing Constraints
# -------------------------------------------------------------------------
if {[info exists ::env(DC_SDC_FILE)] && $::env(DC_SDC_FILE) ne ""} {
    set sdc_file $::env(DC_SDC_FILE)
} else {
    set sdc_file "eval_timing_constraint_16nm.sdc"
}

if {[file exists $sdc_file]} {
    puts "INFO: Sourcing SDC file: $sdc_file"
    source -echo -verbose $sdc_file
} else {
    puts "ERROR: SDC file not found: $sdc_file"
    exit 1
}

check_design > ${REPORT_DIR}/check_design_pre.rpt
check_timing > ${REPORT_DIR}/check_timing_pre.rpt

# -------------------------------------------------------------------------
# 5. Synthesis (compile_ultra + optional retiming / clock gating)
# -------------------------------------------------------------------------
set enable_retime 0
set all_regs [all_registers]
if {$dc_retime_mode eq "full"} {
    set enable_retime 1
    set_app_var compile_retime_exception_registers true
    set_app_var compile_ultra_ungroup_dw true

    # Keep valid shift-register chain and final skid buffer fixed; retime datapath freely
    set ctrl_fixed_regs [filter_collection $all_regs "full_name =~ *in_valid_sfr_inst* || full_name =~ *postproc_out_pipe_inst*"]
    if {[sizeof_collection $ctrl_fixed_regs] > 0} {
        set_dont_retime $ctrl_fixed_regs true
    }
    puts "INFO: Enabling full datapath retiming (locked [sizeof_collection $ctrl_fixed_regs] control/output register(s))"
} elseif {$dc_retime_mode ne "off"} {
    puts "WARNING: Unknown DC_RETIME_MODE '$dc_retime_mode', running without retiming."
}

set compile_cmd [list compile_ultra]
if {$enable_retime} {
    lappend compile_cmd -retime
}
if {$dc_gate_clock == 1} {
    lappend compile_cmd -gate_clock
}
puts "INFO: Running: $compile_cmd"
eval $compile_cmd

# -------------------------------------------------------------------------
# 6. Post-synthesis Checks, Reports & Outputs
# -------------------------------------------------------------------------
change_names -rules verilog -hierarchy

check_design > ${REPORT_DIR}/check_design.rpt
check_timing > ${REPORT_DIR}/check_timing.rpt

report_qor                                                                                  > ${REPORT_DIR}/qor.rpt
report_timing -path full -delay max -nworst 1 -max_paths 20 -significant_digits 4 -nets -input_pins -transition_time -capacitance > ${REPORT_DIR}/timing_max.rpt
report_timing -path full -delay max -group REG2REG -nworst 1 -max_paths 15 -significant_digits 4 -nets -input_pins                 > ${REPORT_DIR}/timing_reg2reg.rpt
report_timing -path full -delay min -nworst 1 -max_paths 10 -significant_digits 4                                                   > ${REPORT_DIR}/timing_min.rpt

# Per-pipeline-stage timing breakdown (5-stage fixed pipeline)
redirect ${REPORT_DIR}/timing_stages.rpt {
    puts "INFO: DC_RETIME_MODE=$dc_retime_mode, pipeline=preproc->lut->pmul->pacc->postproc"

    set s1_out_d  [get_pins -quiet -hier *preproc_lut_pipe_inst*/D]
    set s1_out_cp [get_pins -quiet -hier *preproc_lut_pipe_inst*/CP]
    set rom_d     [get_pins -quiet -hier *lut_rom_inst*/D]
    set rom_cp    [get_pins -quiet -hier *lut_rom_inst*/CP]
    set s2_out_d  [get_pins -quiet -hier *lut_pmul_pipe_inst*/D]
    set s2_out_cp [get_pins -quiet -hier *lut_pmul_pipe_inst*/CP]
    set s3_out_d  [get_pins -quiet -hier *pmul_pacc_pipe_inst*/D]
    set s3_out_cp [get_pins -quiet -hier *pmul_pacc_pipe_inst*/CP]
    set s4_out_d  [get_pins -quiet -hier *pacc_postproc_pipe_inst*/D]
    set s4_out_cp [get_pins -quiet -hier *pacc_postproc_pipe_inst*/CP]
    set s5_out_d  [get_pins -quiet -hier *postproc_out_pipe_inst*/D]
    set s5_out_cp [get_pins -quiet -hier *postproc_out_pipe_inst*/CP]

    puts "=== Stage 1: Input -> preproc_lut_pipe_inst (PREPROC) ==="
    report_timing -delay max -to $s1_out_d -max_paths 3 -significant_digits 4
    if {[sizeof_collection $rom_d] > 0} {
        puts "=== Stage 1 (ROM): Input -> lut_rom_inst (PREPROC -> LUT ROM) ==="
        report_timing -delay max -to $rom_d -max_paths 3 -significant_digits 4
    }

    puts "=== Stage 2: preproc_lut_pipe_inst -> lut_pmul_pipe_inst (LUT / SQUARER) ==="
    report_timing -delay max -from $s1_out_cp -to $s2_out_d -max_paths 3 -significant_digits 4
    if {[sizeof_collection $rom_cp] > 0} {
        puts "=== Stage 2 (ROM): lut_rom_inst -> lut_pmul_pipe_inst (LUT ROM -> UNPACK) ==="
        report_timing -delay max -from $rom_cp -to $s2_out_d -max_paths 3 -significant_digits 4
    }

    puts "=== Stage 3: lut_pmul_pipe_inst -> pmul_pacc_pipe_inst (PMUL) ==="
    report_timing -delay max -from $s2_out_cp -to $s3_out_d -max_paths 3 -significant_digits 4

    puts "=== Stage 4: pmul_pacc_pipe_inst -> pacc_postproc_pipe_inst (PACC) ==="
    report_timing -delay max -from $s3_out_cp -to $s4_out_d -max_paths 3 -significant_digits 4

    puts "=== Stage 5: pacc_postproc_pipe_inst -> postproc_out_pipe_inst (POSTPROC) ==="
    report_timing -delay max -from $s4_out_cp -to $s5_out_d -max_paths 3 -significant_digits 4

    puts "=== Output: postproc_out_pipe_inst -> Outputs ==="
    report_timing -delay max -from $s5_out_cp -max_paths 3 -significant_digits 4
}

report_area                                     > ${REPORT_DIR}/area.rpt
report_area -hierarchy -nosplit                 > ${REPORT_DIR}/area_hier.rpt
report_power -analysis_effort high              > ${REPORT_DIR}/power.rpt
report_resources -hierarchy                     > ${REPORT_DIR}/resources.rpt
report_reference -hierarchy                     > ${REPORT_DIR}/reference.rpt
report_constraint -all_violators -verbose       > ${REPORT_DIR}/constraints.rpt

write -format verilog -hierarchy -output ${REPORT_DIR}/${TOP_MODULE}.mapped.v
write -format ddc     -hierarchy -output ${REPORT_DIR}/${TOP_MODULE}.ddc

exit
