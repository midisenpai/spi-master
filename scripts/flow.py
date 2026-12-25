#!/usr/bin/env python3
"""Regression, mutations, contracts and synthesis of spi_master.

    scripts/flow.py regress          Everything a change has to pass, with Vivado's simulator
    scripts/flow.py -h               All commands

The runs are those of scripts/fx_flow.py of fixed_point_pkg, looked for next to this
repository or in FX_PKG_DIR.
"""

import os
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(Path(os.environ.get("FX_PKG_DIR", ROOT.parent / "fixed-point-pkg")) / "scripts"))
from fx_flow import Contract, Flow, Mutation, Synthesis, main  # noqa: E402

TOP = "spi_master.vhd"

MUTATIONS = [Mutation(*m) for m in (
    ("setup_one_short", TOP, "timer_r <= CS_SETUP_G - 1;", "timer_r <= CS_SETUP_G - 2;"),
    ("hold_one_short", TOP, "timer_r <= CS_HOLD_G - 1;", "timer_r <= CS_HOLD_G - 2;"),
    ("gap_one_short", TOP, "            state_r <= GAP_STATE;\n            timer_r <= CS_IDLE_G - 1;", "            state_r <= GAP_STATE;\n            timer_r <= CS_IDLE_G - 2;"),
    ("half_one_long", TOP, "            timer_r   <= CLK_DIV_G - 1;", "            timer_r   <= CLK_DIV_G;"),
    ("wrong_phase", TOP, "leading_v = (CLOCK_PHASE_G = 0)", "leading_v = (CLOCK_PHASE_G = 1)"),
    ("last_edge_lost", TOP, "if edge_r >= EDGES_C - 2 then", "if edge_r >= EDGES_C - 4 then"),
    ("last_ignored", TOP, "              if last_r = '1' then", "              if true then"),
    ("last_of_the_next", TOP, "m_axis_tlast  <= last_r;", "m_axis_tlast  <= s_axis_tlast;"),
    ("output_not_awaited", TOP, "(state_r = IDLE_STATE or state_r = NEXT_STATE) and waiting_r = '0'", "(state_r = IDLE_STATE or state_r = NEXT_STATE)"),
    ("bit_order", TOP, "    if MSB_FIRST_G = 1 then", "    if true then", "sim_mode3"),
    ("sample_delay_ignored", TOP, "taken_r       <= sample_r(SAMPLE_DELAY_G);", "taken_r       <= sample_r(0);", "sim_mode2"),
    ("polarity", TOP, "constant IDLE_LEVEL_C : std_logic := level(CLOCK_POLARITY_G);", "constant IDLE_LEVEL_C : std_logic := '0';", "sim_mode3"),
    ("first_bit_late", TOP, "              mosi_r <= tx_v(FRAME_BITS_G - 1);\n", "", "sim_mode0"),
    ("busy_ends_early", TOP, "busy_o        <= '0' when state_r = IDLE_STATE else '1';", "busy_o        <= '0' when state_r = IDLE_STATE or state_r = GAP_STATE else '1';"),
    ("reset_keeps_select", TOP, "        cs_n_r      <= '1';\n        mosi_r", "        mosi_r"),
    ("half_frame_survives", TOP, "        waiting_r     <= '0';\n      end if;\n    end if;\n  end process receive_p;", "      end if;\n    end if;\n  end process receive_p;"),
)]

CONTRACTS = [Contract(good, "spi_master", generics) for good, generics in (
    (True, ""),
    (True, "FRAME_BITS_G=1"),
    (True, "CLK_DIV_G=1 CS_SETUP_G=1 CS_HOLD_G=1 CS_IDLE_G=1"),
    (True, "CLK_DIV_G=4 SAMPLE_DELAY_G=3"),
    (False, "CLK_DIV_G=4 SAMPLE_DELAY_G=4"),
    (False, "CLOCK_POLARITY_G=2"),
    (False, "CLK_DIV_G=0"),
    (False, "CS_IDLE_G=0"))]

PART = "xc7z020clg400-1"
SYNTHESES = [Synthesis("encoder", "spi_master", 5.0, "CLOCK_PHASE_G=1 FRAME_BITS_G=16 CLK_DIV_G=8 CS_SETUP_G=35 CS_IDLE_G=35", PART),
             Synthesis("bytes", "spi_master", 5.0, "", PART)]

if __name__ == "__main__":
    sys.exit(main(Flow(
        root=ROOT, core="midisenpai:comm:spi-master:0.2.0",
        depends=["amba-interfaces", "axis-bfm", "spi-bfm"],
        suites=["sim", "sim_mode0", "sim_mode2", "sim_mode3"],
        mutations=MUTATIONS, contracts=CONTRACTS, syntheses=SYNTHESES)))
