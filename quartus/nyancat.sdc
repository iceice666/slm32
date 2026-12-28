# Timing constraints for SLM32.

# 50 MHz board oscillator (CLOCK_50, PIN_P11).
create_clock -name CLOCK_50 -period 20.000 [get_ports {CLOCK_50}]

# Create the PLL clocks from the PLL settings once clk_gen exists.
# See docs/spec.md: one 25 MHz clock
# shared by the CPU and VGA. The SDRAM clock and DRAM_CLK (X2) are still open.
derive_pll_clocks
derive_clock_uncertainty

# SDRAM (IS42S16320, -7). DRAM_CLK is the inverted 25 MHz clock, so commands and
# data have about half a period (20 ns) in both directions.
# Chip: setup 1.5 ns, hold 0.8 ns, access time 6 ns (CL 2), output hold 2.5 ns.
# 0.5 ns is added on each side for the board traces.
create_generated_clock -name DRAM_CLK -invert \
    -source [get_pins {u_clk_gen|u_pll|altpll_component|auto_generated|pll1|clk[0]}] \
    [get_ports {DRAM_CLK}]
set dram_out [get_ports {DRAM_CKE DRAM_CS_N DRAM_RAS_N DRAM_CAS_N DRAM_WE_N DRAM_LDQM DRAM_UDQM DRAM_BA[*] DRAM_ADDR[*] DRAM_DQ[*]}]
set_output_delay -clock DRAM_CLK -max 2.0 $dram_out
set_output_delay -clock DRAM_CLK -min -1.3 $dram_out
set_input_delay -clock DRAM_CLK -max 6.5 [get_ports {DRAM_DQ[*]}]
set_input_delay -clock DRAM_CLK -min 2.0 [get_ports {DRAM_DQ[*]}]

# sdram_loader crosses between TCK and the 25 MHz clock with toggle synchronizers.
set_clock_groups -asynchronous -group [get_clocks {altera_reserved_tck}]

# TODO: false paths for the asynchronous SW / KEY inputs.
