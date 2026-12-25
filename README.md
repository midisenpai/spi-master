# SPI Master Component

SPI master with AXI-Stream on both sides, in synthesizable, vendor neutral VHDL-2008.

FuseSoC VLNV: `midisenpai:comm:spi-master:0.2.0`

- All four modes, frames of any width, either bit order
- SCLK from a counter in the one clock domain: `clk_i / (2 * CLK_DIV_G)`, up to half of `clk_i`
- Chip select with programmable setup, hold and idle times. A packet of the input is a transaction, `s_axis_tlast` ends it
- A frame received for each one sent. The clock waits when nothing is there to send or nobody takes what came in: nothing is lost
- A later sampling of MISO for slaves that are far away
- All outputs from flip-flops. 49 LUTs and 59 registers for 16 bits, 283 MHz on a Zynq-7020

The head of [`spi_master.vhd`](src/rtl/spi_master.vhd) has the times to the clock cycle.

## From 0.1 to 0.2.0

The interface is a new one. Projects that need the old one can stay with `=midisenpai:comm:spi-master:0.1.2`.

| 0.1.2 | 0.2.0 |
| --- | --- |
| SCLK is `clk_in`, made by a DDR output register | A divider, no primitive |
| Bytes | `FRAME_BITS_G` |
| `trigger`, then data | The first beat starts a transaction |
| `rst_in` with `RST_LEVEL_G`, asynchronous | `rstn_i`, synchronous |
| `busy` was low during a transfer | `busy_o` is high from the first frame to the end of the idle time |
| `m_axis_tready` was ignored | Honored |
| `num_bytes` | Gone |
| Polarity and phase as `std_logic` | As `natural range 0 to 1`, so there is no need for `spi_master_wrapper` |

`spi_master_wrapper.vhd`, `spi_master_top.vhd`, `spi_master_tb.vhd` and `spi_master_top_tb.vhd` belong to 0.1. No target uses
them, and they do not fit the new entity.

## Verify

With `spi-bfm`, `axis-bfm`, `amba-interfaces`, `fixed-point-pkg`, `handshake` and `handshake-vip` next to this repository:

```sh
scripts/flow.py regress -j 4     # Contracts, netlists in Verilator, VHDL in Vivado's simulator
scripts/flow.py mutate -j 4      # Every bug put into the RTL has to be found
scripts/flow.py synth            # Place and route
```

`sim`, `sim_mode0`, `sim_mode2` and `sim_mode3` have one mode, width and set of times each. A monitor checks all times on the bus.
