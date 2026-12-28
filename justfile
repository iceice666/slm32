# SLM32 task runner.
# Simulation recipes run on macOS and Linux (inside `nix develop`, or with direnv).
# Quartus recipes need Quartus Prime Lite on PATH, so they only work on Linux/Windows.
# Layout and rules: docs/project-structure.md

set shell := ["bash", "-euo", "pipefail", "-c"]

# Same language level for both tools: Quartus Lite parses Verilog-2001 by default.
std := "-g2001"
out := "sim/out"
qproj := "nyancat"

# List recipes.
default:
    @just --list

# Compile and run one testbench: `just sim tb_vga_timing`. Output goes to sim/out/<tb>/.
sim tb:
    #!/usr/bin/env bash
    set -euo pipefail
    tb_file="sim/tb/{{tb}}.v"
    [ -f "$tb_file" ] || { echo "no such testbench: $tb_file" >&2; exit 1; }
    mkdir -p "{{out}}/{{tb}}"
    # Hand-written RTL, shared testbench helpers (sim/lib/) and sim stand-ins for Quartus IP.
    # Generated IP sim models are compiled only if listed in sim/ip-models.f.
    # -s picks the testbench as the only root, so unused modules are not elaborated.
    find rtl sim/lib sim/models -name '*.v' | sort > "{{out}}/{{tb}}/files.f"
    if [ -f sim/ip-models.f ]; then grep -v -e '^#' -e '^$' sim/ip-models.f >> "{{out}}/{{tb}}/files.f" || true; fi
    iverilog {{std}} -Wall -I rtl -I sim/tb -s "{{tb}}" \
        -o "{{out}}/{{tb}}/{{tb}}.vvp" -c "{{out}}/{{tb}}/files.f" "$tb_file"
    # Run from the repo root, so relative paths in $readmemh / $fopen start at the repo root.
    vvp -n "{{out}}/{{tb}}/{{tb}}.vvp"

# Run every testbench in sim/tb/.
sim-all:
    #!/usr/bin/env bash
    set -euo pipefail
    shopt -s nullglob
    tbs=(sim/tb/tb_*.v)
    [ ${#tbs[@]} -gt 0 ] || { echo "no testbenches in sim/tb/ yet"; exit 0; }
    for f in "${tbs[@]}"; do just sim "$(basename "$f" .v)"; done

# Build the OS with each test program and run it on the emulator and on the RTL.
# `just os-multitask order state` runs only those; see sw/tests/os_multitask/README.md.
os-multitask *args:
    python3 sw/tests/os_multitask/check.py {{args}}

# `--mono` after the file name gives a smaller result. Next: `just load-sdram build/sdram/badapple.bin`.
# Convert a video for sw/badapple/ (needs ffmpeg).
badapple-data video *args:
    mkdir -p build/sdram
    python3 scripts/make_badapple.py "{{video}}" build/sdram/badapple.bin {{args}}

# Convert the language model for sw/tinylm/ and write it into the SDRAM, behind the space for Bad Apple.
tinylm-data:
    mkdir -p build/sdram
    python3 scripts/make_tinylm.py sw/tinylm/stories260K.bin sw/tinylm/tok512.bin build/sdram/tinylm.bin
    just load-sdram build/sdram/tinylm.bin 0x2000000

# Convert the Padoru video (needs ffmpeg) and write it into the SDRAM, behind TinyLM.
padoru-data video:
    mkdir -p build/sdram
    python3 scripts/make_padoru.py "{{video}}" build/sdram/padoru.bin
    just load-sdram build/sdram/padoru.bin 0x3000000

# Write a file into the SDRAM of the board over USB-Blaster and read it back:
# `just load-sdram build/sdram/torus.bin [byte offset]`. The board must run a design with sdram_loader.
load-sdram file offset="0":
    quartus_stp -t scripts/load_sdram.tcl {{file}} {{offset}}

# Syntax-check all RTL with Icarus (and Verilator if `verilator=1`).
lint verilator="0":
    #!/usr/bin/env bash
    set -euo pipefail
    files=$(find rtl sim/lib sim/models -name '*.v' | sort)
    [ -n "$files" ] || { echo "no .v files in rtl/ yet"; exit 0; }
    iverilog {{std}} -Wall -I rtl -o /dev/null $files
    if [ "{{verilator}}" = "1" ]; then
        # Stricter check on rtl/ only; stand-ins in sim/models/ are found by module name.
        rtl_files=$(find rtl -name '*.v' | sort)
        [ -z "$rtl_files" ] || verilator --lint-only --no-timing -Wall -Wno-MULTITOP -Wno-STMTDLY -y sim/models $rtl_files
    fi
    echo "lint ok"

# Open a testbench's waveform: `just wave tb_vga_timing` (viewer=surfer for Surfer).
wave tb viewer="gtkwave":
    {{viewer}} "{{out}}/{{tb}}/{{tb}}.vcd"

# Delete simulation output.
clean:
    rm -rf "{{out}}"

# Run swim in the Spade playground: `just spade test`, `just spade build`. Needs `nix develop .#spade`.
spade +args="test":
    cd playground/spade && swim {{args}}

# Full Quartus compile (synthesis, fit, assemble, timing). Needs Quartus on PATH.
build:
    cd quartus && quartus_sh --flow compile {{qproj}}

# Program the board over USB-Blaster with the last build.
program:
    cd quartus && quartus_pgm -m jtag -o "p;output_files/{{qproj}}.sof"

# Delete Quartus build output.
clean-quartus:
    cd quartus && rm -rf db incremental_db output_files simulation greybox_tmp qdb
