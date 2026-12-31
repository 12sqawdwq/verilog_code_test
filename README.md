# AXI-Stream header insertion

A Verilog module that puts an optional header of up to one word in front of an AXI-Stream packet. If the header does not fill a word, the payload is shifted so that no gap is left between them.

It is checked at two levels: RTL simulation, and simulation of a routed 45 nm layout with cell and wire delays.

| Result (32-bit version) | Value |
| --- | --- |
| Clock period met after layout | 0.6 ns, with 0.04 ns to spare |
| Cell area | 1420 µm² |
| Throughput | One word per cycle within a packet, confirmed in simulation |
| Process | Nangate 45 nm open library, typical corner (1.1 V, 25 °C), not fabricated |

## Example

With a three-byte header `A0 A1 A2` and a six-byte payload `D0` to `D5`:

```text
header   A0A1A2--  keep 1110
payload  D0D1D2D3  keep 1111
         D4D5----  keep 1100  last
output   A0A1A2D0  keep 1111
         D1D2D3D4  keep 1111
         D5------  keep 1000  last
```

## Waveforms

The same input goes to every version: a three-byte header with a ten-byte payload, then a packet with no header. The receiver pauses for two cycles. The screenshots are from GTKWave and the VCD files are in [docs/waves](docs/waves). To open one with the same signal list:

```sh
gtkwave docs/waves/post_layout.vcd sim/waves.gtkw
```

### RTL and post-layout simulation agree

Both send the same words in the same cycles. After layout, the outputs change later because signals need time to pass through cells and wires.

RTL simulation, no delays:

![RTL waveform in GTKWave](docs/gtkwave_rtl.png)

Post-layout simulation:

![Post-layout waveform in GTKWave](docs/gtkwave_post_layout.png)

Close up, the bits of `data_out` change at slightly different times. For this word the last one settles 231 ps after the clock edge at 3300 ps.

![Post-layout waveform around one clock edge](docs/gtkwave_zoom.png)

### The original RTL lost the payload

The first version (commit `ec14852`) drove the same registers from several `always` blocks. After a header it never accepted the payload, and without a header it dropped words when the receiver paused.

`ready_in` stays low after the header, so `D0D1D2D3` waits forever:

![Original RTL waveform in GTKWave](docs/gtkwave_original.png)

## How it works

**A word is replaced only when the receiver has taken it.** This is what keeps data safe when the receiver pauses.

```verilog
wire out_free = ~valid_out | ready_out;
```

**A header offered together with the first payload word goes first.** The payload waits one cycle while the header is stored.

```verilog
wire wait_header = ~in_packet & ~hdr_valid & valid_insert;
assign ready_in = out_free & ~flush & ~wait_header;
```

**Each payload word is placed right after the bytes before it.** `lead` holds the header, or the bytes left over from the previous word. The upper half of the result is sent now and the lower half is kept for the next cycle.

```verilog
wire [2*DATA_WD-1:0] wide_data =
    {lead_data, {DATA_WD{1'b0}}} | ({data_in, {DATA_WD{1'b0}}} >> {lead_cnt, 3'b000});
```

**If bytes are still left after the last payload word, `flush` sends them in one more word** and marks that word as the last.

## Interface

A word moves only when `valid` and `ready` are both high on a rising clock edge. A sender must hold its signals steady until then.

| Signals | Purpose |
| --- | --- |
| `valid_in`, `data_in`, `keep_in`, `last_in`, `ready_in` | Payload in |
| `valid_insert`, `data_insert`, `keep_insert`, `byte_insert_cnt`, `ready_insert` | Header in |
| `valid_out`, `data_out`, `keep_out`, `last_out`, `ready_out` | Header and payload out |
| `clk`, `rst_n` | Clock and asynchronous active-low reset |

- The most significant byte is sent first. Partial words are left-aligned, so three valid bytes give `keep = 4'b1110`.
- `keep_in` must be all ones except on the last word of a packet.
- `byte_insert_cnt` is the number of header bytes and must match `keep_insert`. A full word is written as 0, because the count does not fit in the port.
- A header offered before or together with the first word of a packet goes in front of that packet. A header offered later waits for the next one. A packet with no header passes through unchanged.
- `DATA_WD` is 32 by default. The byte width must be a power of two, and `DATA_WD` must be at least 16.

## Run it

```sh
make test         # RTL, at 16, 32, 64 and 128 bits
make test-layout  # routed netlist with delays, 0.6 ns clock
make waves        # regenerate the VCD files
make layout       # redo the layout with OpenROAD in Docker
```

The testbench sends random packets and headers, stalls both sides at random and compares every output byte with the expected order. `make test` works with Icarus Verilog 11 or later. The layout simulation needs `-ginterconnect`, which the Icarus Verilog in [OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build) supports.

## Layout

The finished layout, opened from [layout.gds](pnr/results/layout.gds) in KLayout with the FreePDK45 layer colours:

![Full layout in KLayout](docs/klayout_full.png)

A closer view, about 5 µm wide. Red is polysilicon, which forms the transistor gates. Magenta is metal 2 and cyan is metal 3.

![Transistors and wires in KLayout](docs/klayout_zoom.png)

OpenROAD placed and routed the module with no routing rule violations. The netlist, delays, timing report and GDS are in [pnr/results](pnr/results).

The slowest path starts at `in_packet`, which selects the leading bytes, and ends at `last_out`. It passes through the shift logic because the module must know whether any bytes are left over before it can mark the last word.

Limits of these results:

- Icarus Verilog does not check setup and hold times. OpenROAD's static timing analysis does, at the typical corner only.
- Where the delay of a cell depends on its other inputs, the simulation uses the largest value. Reset-to-output delays are not included.
- Only the 32-bit version has been laid out.

## Future work

1. **Shorten the slowest path.** Work out from `keep_in` and the header length whether bytes will be left over, instead of waiting for the shifted result. Then measure how the clock period changes with data width.
2. **Register `ready_in`.** It now depends directly on `ready_out`, so a chain of these modules forms one long path. A two-entry buffer would break the path without losing throughput.
3. **Send one stream to several receivers.** Study how wire length and the number of receivers affect the clock, and compare one long broadcast wire with sending the data in stages.
4. **Accept headers longer than one word,** as network and accelerator packets often need.
5. **Prove the handshake rules formally,** including that data never change while the receiver is paused and that no byte is lost.
6. **Check slow and fast corners and test on an FPGA,** since everything here is simulated at one typical corner.
