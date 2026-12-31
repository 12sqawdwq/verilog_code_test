# AXI-Stream header insertion

**English** | [简体中文](README.zh-CN.md)

A Verilog module that puts an optional header in front of a data packet and leaves no gap between the two. This repository also has a self-checking testbench, a 45 nm layout, and simulations before and after layout.

| Result (32-bit version) | Value |
| --- | --- |
| Clock period met after layout | 0.36 ns, with 0.001 ns to spare |
| Throughput | One word per cycle within a packet, confirmed in simulation |
| Latency | One cycle from a payload word to the output word it completes |
| Size | 1307 µm² of cells, including 123 flip-flops |
| Process | Nangate 45 nm open library, typical corner (1.1 V, 25 °C), not fabricated |

**Contents:** [Problem](#the-problem) · [Interface](#interface) · [How it works](#how-it-works) · [Cycle by cycle](#one-packet-cycle-by-cycle) · [Waveforms](#waveforms) · [Layout](#layout) · [Speed](#how-the-clock-got-faster) · [Testing](#how-it-is-tested) · [Run it](#run-it) · [Limits](#limits) · [Future work](#future-work)

## The problem

Data often travel through a chip as packets: a series of fixed-size words, here 4 bytes each. Many systems need to add a header to the front of a packet, for example an address that says where it should go.

Adding it is simple when the header is exactly one word long. When it is shorter, every payload byte has to move. Take a three-byte header `A0 A1 A2` and a six-byte payload `D0` to `D5`:

```text
header   A0 A1 A2 --
payload  D0 D1 D2 D3
         D4 D5 -- --

output   A0 A1 A2 D0      D0 fills the empty byte after the header
         D1 D2 D3 D4      every later byte moves up as well
         D5 -- -- --      one byte is left over and needs its own word
```

The module must do this while words keep arriving, one per clock cycle, and without losing data when the receiver asks it to wait.

## Interface

The module has two inputs, one for the payload and one for the header, and one output.

| Signals | Purpose |
| --- | --- |
| `valid_in`, `data_in`, `keep_in`, `last_in`, `ready_in` | Payload in |
| `valid_insert`, `data_insert`, `keep_insert`, `byte_insert_cnt`, `ready_insert` | Header in |
| `valid_out`, `data_out`, `keep_out`, `last_out`, `ready_out` | Header and payload out |
| `clk`, `rst_n` | Clock and asynchronous active-low reset |

### The handshake

The sender raises `valid` when it has a word. The receiver raises `ready` when it can take one. **A word moves only on a rising clock edge where both are high.** If `ready` is low, the sender must keep `valid` high and hold the word unchanged.

### Marking bytes and packets

- `keep` has one bit per byte and shows which bytes are real. The most significant byte is sent first and partial words are left-aligned, so three valid bytes give `keep = 4'b1110`. Bytes marked invalid on the output can have any value.
- `last` marks the final word of a packet. `keep_in` must be all ones on every other word.
- `byte_insert_cnt` is the number of header bytes and must match `keep_insert`. A full word is written as 0, because the count does not fit in the port.

### Which packet gets the header

- A header offered before or together with the first word of a packet goes in front of that packet.
- A header offered later waits for the next packet.
- A packet with no header passes through unchanged.

`DATA_WD` sets the word width and is 32 by default. The number of bytes per word must be a power of two, and `DATA_WD` must be at least 16.

## How it works

```text
 header in ---> [ header store ] ---+
                                    v
 payload in ----------------> [ rotate and join ] --> [ output register ] ---> out
                                  ^         |
                                  |         v
                               [ carried bytes ]
```

| Storage | What it holds |
| --- | --- |
| Header store (`hdr_*`) | One header waiting for its packet |
| Carried bytes (`carry_*`) | Bytes that did not fit in the previous output word |
| Alignment (`lead_keep`, `turn`) | How many bytes come before the payload, and how far to rotate it |
| Output register (`*_out`) | The word being offered to the receiver |
| `in_packet` | Set between the first and last word of a packet |
| `flush` | Set when only carried bytes are left to send |

The code is in [axi_stream_insert_header.v](axi_stream_insert_header.v). These are the parts that matter most.

### 1. Never overwrite a word the receiver has not taken

```verilog
wire out_free = ~valid_out | ready_out;
```

The output register can change only if it is empty, or if the receiver is taking its word on this clock edge. When the receiver pauses, `out_free` goes low, the register holds its value and `ready_in` tells the sender to wait too.

### 2. Let the header go first

```verilog
wire wait_header = ~in_packet & ~hdr_valid & valid_insert;
assign ready_in = out_free & ~flush & ~wait_header;
```

If a header and the first payload word arrive together, the payload waits one cycle while the header is stored. `ready_in` is also low during `flush`, because the output is then needed for the leftover bytes.

### 3. Rotate, then join the bytes

```verilog
turned_data = turned_data | (twice_data[8*n +: DATA_WD] & {DATA_WD{turn[n]}});  // for each n
assign joined_data[8*i +: 8] = (flush | lead_keep[i]) ? lead_data[8*i +: 8] : turned_data[8*i +: 8];
```

The payload word is rotated right by the number of bytes that come before it. `lead_data` holds those bytes: the header at the start of a packet, and the carried bytes after that. `lead_keep` says which output bytes they fill, and the rotated payload fills the rest:

```text
data_in            D0 D1 D2 D3
turned_data        D1 D2 D3 D0      rotated right by 3 bytes
lead_data          A0 A1 A2 --
joined_data        A0 A1 A2 D0      sent now
carry_data         D1 D2 D3 --      carried to the next cycle
```

One rotation gives both the bytes to send now and the bytes to carry. `keep` is rotated in the same way. `turn` has one bit for each possible rotation and exactly one of them is set, so choosing a rotation takes one AND and one wide OR.

### 4. Know the alignment before the packet starts

```verilog
end else if (take_in & last_in) begin
    if (in_packet & hdr_valid) begin      // the next header is already waiting
        lead_keep <= hdr_keep;
        turn <= TURN_0 << hdr_cnt;
```

The alignment stays the same for a whole packet, because every payload word is full except the last. The module therefore loads `lead_keep` and `turn` when the previous packet ends, or when the header arrives if that is later. When a payload word comes, the registers already hold the right values and no time is spent choosing them.

### 5. Send what is left at the end

```verilog
wire spill = lead_keep[DATA_BYTE_WD-1] & turned_keep[DATA_BYTE_WD-1];
flush    <= last_in & spill;
last_out <= flush | (last_in & ~spill);
```

`spill` is high when some bytes did not fit. Valid bytes are left-aligned, so checking the first carried byte is enough. If `spill` is high on the last payload word, `last_out` stays low and `flush` sends the remaining bytes in one more word, which is then marked as the last.

## One packet, cycle by cycle

This table comes from the RTL simulation. The header has three bytes, the payload has ten, and the receiver pauses in cycles 5 and 6. Each row shows the values just before a rising clock edge, and only the valid bytes.

| Cycle | Payload in | `ready_in` | Carried bytes | `data_out` | `ready_out` | What happens at this edge |
| --- | --- | --- | --- | --- | --- | --- |
| 1 | – | 0 | – | – | 1 | The header `A0A1A2` is stored |
| 2 | `D0D1D2D3` | 1 | – | – | 1 | Header and first word are joined |
| 3 | `D4D5D6D7` | 1 | `D1D2D3` | `A0A1A2D0` | 1 | First output word is taken |
| 4 | `D8D9` (last) | 1 | `D5D6D7` | `D1D2D3D4` | 1 | Two bytes arrive but only one fits, so `flush` is set |
| 5 | `E0E1E2E3` | 0 | `D9` | `D5D6D7D8` | 0 | Receiver pauses and nothing changes |
| 6 | `E0E1E2E3` | 0 | `D9` | `D5D6D7D8` | 0 | Still paused, and the word is still held |
| 7 | `E0E1E2E3` | 0 | `D9` | `D5D6D7D8` | 1 | Word is taken and `D9` moves to the output |
| 8 | `E0E1E2E3` | 1 | – | `D9` (last) | 1 | Packet ends and the next one is accepted |
| 9 | – | 1 | – | `E0E1E2E3` (last) | 1 | A packet with no header passes unchanged |

## Waveforms

The screenshots below are from GTKWave and show the same packet. The clock period is 0.36 ns, and cycle 3 in the table is the edge at 1980 ps. In cycle 8 `data_out` reads `D90000D8`, but `keep_out` is `1000`, so only `D9` counts. To open a waveform with the same signal list:

```sh
gtkwave docs/waves/post_layout.vcd sim/waves.gtkw
```

### Before layout

RTL simulation runs the Verilog source directly. It checks the logic and has no circuit delays, so outputs change exactly on the clock edge.

![RTL waveform in GTKWave](docs/gtkwave_rtl.png)

### After layout

Post-layout simulation runs the netlist of the finished layout: 700 cells with a delay for each cell and wire. **It sends the same words in the same cycles**, but the outputs change later because signals need time to travel. Data registers have no reset, so `data_out` is unknown (red) for a short time at the start, while `valid_out` is still low.

![Post-layout waveform in GTKWave](docs/gtkwave_post_layout.png)

Close up, the bits of `data_out` do not all change together. For this word they settle one after another, and the last one is stable 216 ps after the clock edge at 1980 ps. The values in between are not errors, because the receiver reads the word only at the next clock edge.

![Post-layout waveform around one clock edge](docs/gtkwave_zoom.png)

### What was wrong with the original version

The first version (commit `ec14852`) wrote to the same registers from several `always` blocks. Such code has no single defined result in hardware, and synthesis reported conflicting drivers. In simulation, two things went wrong:

- After a header, `ready_in` stayed low and the payload was never accepted. In the waveform below, `D0D1D2D3` waits forever.
- Without a header, words were lost when the receiver paused, because the output register was overwritten.

![Original RTL waveform in GTKWave](docs/gtkwave_original.png)

The current version gives each register one `always` block. It also adds `ready_insert`, so the sender can tell when its header has been taken. Designs that used the first version need to connect this new port.

## Layout

OpenROAD turned the Verilog into a layout in these steps:

1. **Synthesis** converts the Verilog into logic gates from the cell library.
2. **Placement** gives each gate a position.
3. **Clock tree synthesis** adds buffers so that the clock reaches all flip-flops at nearly the same time.
4. **Routing** connects the gates with metal wires.
5. **Extraction** calculates the resistance and capacitance of those wires, which give the delays used in post-layout simulation.

The result has no routing rule violations. This is [layout.gds](pnr/results/layout.gds) in KLayout, with the FreePDK45 layer colours:

![Full layout in KLayout](docs/klayout_full.png)

The view below is about 5 µm wide. Red is polysilicon, which forms the transistor gates. Magenta is metal 2, which runs vertically here, and cyan is metal 3, which runs horizontally. The small squares are vias that connect one metal layer to the next.

![Transistors and wires in KLayout](docs/klayout_zoom.png)

### What limits the clock speed

The slowest path starts at `in_packet` and ends at the output `ready_in`. `in_packet` helps to decide whether the payload must wait for a header, and the sender needs that answer within the same cycle.

| Part of the path | Time |
| --- | --- |
| Clock reaches the flip-flop | 0.100 ns |
| The flip-flop output changes | 0.107 ns |
| Three logic gates | 0.081 ns |
| **`ready_in` is stable** | **0.287 ns** |
| Latest time allowed | 0.288 ns |

The limit is 0.288 ns because 20% of the period is reserved for the sender. The slowest path between two registers has 0.004 ns to spare, so both kinds of path now limit the clock. The full report is in [timing.txt](pnr/results/timing.txt).

## How the clock got faster

The previous version (commit `9ec0d7a`) chose between header and carried bytes, shifted `keep`, and then checked for leftover bytes, all in one cycle. The current version differs in four ways:

- The alignment is loaded before the packet starts, so nothing has to be chosen first.
- One rotation of a single word replaces a shift across two words.
- `spill` looks at one byte instead of all carried bytes.
- Data registers have no reset. They matter only while a valid bit is set, and flip-flops without reset are smaller and faster.

Both versions went through the same flow with the same settings. The period was lowered in steps of 0.02 ns until setup timing failed.

| 32-bit version | Before | After | Change |
| --- | --- | --- | --- |
| Shortest period that meets timing | 0.50 ns | 0.36 ns | −28% |
| Fails at | 0.48 ns | 0.34 ns | |
| Cell area at that period | 1453 µm² | 1307 µm² | −10% |
| Flip-flops | 119 | 123 | +4 |
| Latency | 1 cycle | 1 cycle | same |
| Words per cycle within a packet | 1 | 1 | same |

A bounded model check with SymbiYosys found no difference between the two versions in the first 20 cycles after reset, for any legal input: every handshake signal and every valid output byte matched in every cycle.

Small differences in these numbers mean little. Writing the same logic in another way moved the shortest period by about 0.04 ns, because synthesis and placement took different choices.

### Tried and left out: a buffer for `ready_in`

`ready_in` depends directly on `ready_out`, so in a chain of modules this signal has to pass through all of them in one cycle. A two-entry output buffer breaks that path without adding latency.

| Shortest period that meets timing | Without buffer | With buffer |
| --- | --- | --- |
| One module | 0.36 ns | 0.40 ns |
| Four modules in a chain | 0.48 ns | 0.44 ns |
| Flip-flops per module | 123 | 161 |

The buffer helps only in a chain and adds about a third to the cell area, so it is not part of this module. The previous version needed 0.52 ns in the same chain.

## How it is tested

[The testbench](tb_axi_stream_insert_header.v) sends random packets and headers and works out which bytes should leave, in which order. It compares every output byte with that list and prints `PASS` or `FAIL`. It also checks that:

- a word does not change while the receiver is paused
- `last_out` and `keep_out` are correct
- there is no gap inside a packet when both sides run at full speed
- the module recovers from a reset in the middle of a packet

The test uses five traffic patterns, from full speed to slow senders and slow receivers, with 2000 packets each. `make test` repeats it for words of 16, 32, 64 and 128 bits. The original RTL fails this test, and so do fifteen versions of the current RTL with a deliberate mistake.

The same testbench runs on the finished layout with a 0.36 ns clock and 300 packets per pattern. GitHub Actions runs both tests on every push.

## Run it

```sh
make test         # RTL, at four word widths
make test-layout  # finished layout with delays, 0.36 ns clock
make waves        # regenerate the VCD files
make layout       # redo the layout with OpenROAD in Docker
```

`make test` works with Icarus Verilog 11 or later. `make test-layout` and `make waves` need a version that supports `-ginterconnect`, such as the one in [OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build).

| Path | Contents |
| --- | --- |
| [axi_stream_insert_header.v](axi_stream_insert_header.v) | The module |
| [tb_axi_stream_insert_header.v](tb_axi_stream_insert_header.v) | Self-checking testbench |
| [sim](sim) | Short scenario for the waveforms and the GTKWave signal list |
| [docs](docs) | Screenshots and VCD files |
| [pnr](pnr) | Layout settings and scripts |
| [pnr/results](pnr/results) | Netlist, delays, timing report and GDS |

## Limits

- The 0.36 ns result has almost no timing margin. A real design would leave some.
- The timing result is for the typical corner only. Real chips also have to work when transistors are slower or faster, and at other voltages and temperatures.
- Icarus Verilog does not check setup and hold times. OpenROAD's static timing analysis does.
- Where the delay of a cell depends on its other inputs, the simulation uses the largest value. Delays from reset to an output are not included.
- Only the 32-bit version has been laid out. It has not been fabricated or tested on an FPGA.

## Future work

1. **Measure wider words.** Find out how the clock period changes at 64, 128 and 512 bits, where one register has to control many more bits.
2. **Shorten the path to `ready_in`.** Work out one cycle earlier whether the module is waiting for a header.
3. **Send one stream to several receivers.** Study how wire length and the number of receivers affect the clock, and compare one long broadcast wire with sending the data in stages.
4. **Accept headers longer than one word,** as network and accelerator packets often need.
5. **Prove the handshake rules formally,** including that data never change while the receiver is paused and that no byte is lost.
6. **Check slow and fast corners and test on an FPGA.**
