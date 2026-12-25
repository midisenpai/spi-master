`timescale 1ns/1ps

///////////////////////////////////////////////////////////////////////////////
// spi_master_tb
//
//   1. One frame: its latency and the times of chip select, to the clock cycle
//   2. Transactions of 1 to 5 random frames with every mix of gaps at the input and stalls at the
//      output: each frame arrives once in both directions, with its tlast, and chip select
//      frames what tlast says
//   3. Nothing is lost while the output is not read, and the clock waits
//   4. Reset inside of a frame: the bus goes to rest at once, and it works after that
//
// spi_monitor checks all times on the bus, axis_monitor the protocol at the output. The
// parameters are the generics of the netlist. +seed=<n> for other random numbers.
///////////////////////////////////////////////////////////////////////////////
module spi_master_tb #(
  parameter int CLOCK_POLARITY = 0,
  parameter int CLOCK_PHASE    = 1,
  parameter int MSB_FIRST      = 1,
  parameter int FRAME_BITS     = 16,
  parameter int CLK_DIV        = 8,
  parameter int CS_SETUP       = 35,
  parameter int CS_HOLD        = 5,
  parameter int CS_IDLE        = 35,
  parameter int SAMPLE_DELAY   = 0,
  parameter int MISO_DELAY_NS  = 40
);

  localparam real CLK_NS  = 10.0;
  localparam int  BYTES   = (FRAME_BITS + 7) / 8;
  localparam int  LATENCY = CS_SETUP + (2 * FRAME_BITS - (CLOCK_PHASE != 0 ? 1 : 2)) * CLK_DIV + SAMPLE_DELAY + 3;

  typedef logic [FRAME_BITS-1:0] frame_t;

  logic clk    = 1'b0;
  logic rstn   = 1'b0;
  int   errors = 0;
  int   checks = 0;
  int   seed   = 1;
  int   unused;

  always #(CLK_NS / 2.0) clk = ~clk;

  wire  miso;
  logic sclk, mosi, cs_n, busy;
  logic [FRAME_BITS-1:0] rx_data;

  axis_if #(.TDATA_BYTES(BYTES)) tx_if (.aclk(clk), .aresetn(rstn));
  axis_if #(.TDATA_BYTES(BYTES)) rx_if (.aclk(clk), .aresetn(rstn));

  axis_master_bfm #(.BFM_NAME("tx"))     tx     (tx_if);
  axis_slave_bfm  #(.BFM_NAME("rx"))     rx     (rx_if);
  axis_monitor    #(.BFM_NAME("rx_mon")) rx_mon (rx_if);

  spi_slave_bfm #(.clk_polarity(CLOCK_POLARITY), .clk_phase(CLOCK_PHASE), .frame_bits(FRAME_BITS), .msb_first(MSB_FIRST))
    slave (.sclk(sclk), .mosi(mosi), .miso(miso), .ss(cs_n));

  spi_monitor #(
    .clk_polarity(CLOCK_POLARITY), .clk_phase(CLOCK_PHASE),
    .T_SS_SCLK(CS_SETUP * CLK_NS), .T_SCLK_SS(CS_HOLD * CLK_NS), .T_SS_HIGH(CS_IDLE * CLK_NS),
    .T_HALF(CLK_DIV * CLK_NS), .T_PERIOD(2 * CLK_DIV * CLK_NS),
    .T_MOSI_SETUP(CLK_DIV * CLK_NS), .T_MOSI_HOLD(CLK_DIV * CLK_NS)
  ) monitor (.sclk(sclk), .mosi(mosi), .ss(cs_n));

  // Under Verilator this is a netlist with its generics baked in. A mixed language simulator gets
  // the VHDL source and has to be told
`ifdef VERILATOR
  spi_master dut (
`else
  spi_master #(
    .CLOCK_POLARITY_G (CLOCK_POLARITY),
    .CLOCK_PHASE_G    (CLOCK_PHASE),
    .MSB_FIRST_G      (MSB_FIRST),
    .FRAME_BITS_G     (FRAME_BITS),
    .CLK_DIV_G        (CLK_DIV),
    .CS_SETUP_G       (CS_SETUP),
    .CS_HOLD_G        (CS_HOLD),
    .CS_IDLE_G        (CS_IDLE),
    .SAMPLE_DELAY_G   (SAMPLE_DELAY)
  ) dut (
`endif
    .clk_i         (clk),
    .rstn_i        (rstn),
    .sclk_o        (sclk),
    .cs_n_o        (cs_n),
    .mosi_o        (mosi),
    .miso_i        (miso),
    .s_axis_tdata  (tx_if.tdata[FRAME_BITS-1:0]),
    .s_axis_tvalid (tx_if.tvalid),
    .s_axis_tready (tx_if.tready),
    .s_axis_tlast  (tx_if.tlast),
    .m_axis_tdata  (rx_data),
    .m_axis_tvalid (rx_if.tvalid),
    .m_axis_tready (rx_if.tready),
    .m_axis_tlast  (rx_if.tlast),
    .busy_o        (busy)
  );

  assign rx_if.tdata = (8 * BYTES)'(rx_data);
  assign rx_if.tkeep = '1;
  assign rx_if.tstrb = '1;
  assign rx_if.tid   = '0;
  assign rx_if.tdest = '0;
  assign rx_if.tuser = '0;

  frame_t sent    [$];
  frame_t answers [$];
  logic   lasts   [$];
  int     lengths [$];

  task automatic check(input bit ok, input string message);
    checks++;
    if (!ok) begin
      errors++;
      if (errors < 20) $display("%t: ERROR - %s", $time, message);
    end
  endtask // check

  task automatic queue_up(input int frames);
    frame_t out, answer;
    for (int i = 0; i < frames; i++) begin
      out    = frame_t'({$urandom, $urandom});
      answer = frame_t'({$urandom, $urandom});
      slave.put_miso_frame(answer);
      tx.write(.tdata((8 * BYTES)'(out)), .tstrb('1), .tkeep('1), .tlast(i == frames - 1));
      sent.push_back(out);
      answers.push_back(answer);
      lasts.push_back(i == frames - 1);
    end
    lengths.push_back(frames);
  endtask // queue_up

  task automatic drain();
    logic [8*BYTES-1:0] data;
    logic [BYTES-1:0]   strb, keep;
    logic               last, id, dest, user;
    frame_t             got, want;
    int                 length, frames;
    while (answers.size() > 0) begin
      rx.read(data, strb, keep, last, id, dest, user);
      want = answers.pop_front();
      check(frame_t'(data) === want, $sformatf("received %h instead of %h", frame_t'(data), want));
      check(last === lasts.pop_front(), "wrong tlast");
      slave.get_mosi_frame(got);
      want = sent.pop_front();
      check(got === want, $sformatf("sent %h instead of %h", got, want));
    end
    while (lengths.size() > 0) begin
      slave.get_length(length);
      frames = lengths.pop_front();
      check(length == frames, $sformatf("a transaction of %0d frames instead of %0d", length, frames));
    end
  endtask // drain

  task automatic near(input real got, input int cycles, input string what);
    check(got > cycles * CLK_NS - 0.1 && got < cycles * CLK_NS + 0.1, $sformatf("%s: %0.3f ns, not %0d cycles", what, got, cycles));
  endtask // near

  int start_at  = 0;
  int finish_at = 0;
  int cycle     = 0;
  always @(posedge clk) begin
    cycle++;
    if (tx_if.tvalid && tx_if.tready) start_at  = cycle;
    if (rx_if.tvalid && rx_if.tready) finish_at = cycle;
    if (rstn && !cs_n && !busy) begin
      errors++;
      $display("%t: ERROR - chip select without busy", $time);
    end
  end

  int before_frames;

  initial begin
    if ($value$plusargs("seed=%d", seed)) $display("seed %0d", seed);
    unused = $urandom(seed);
    tx.verbose       = 1'b0;
    rx.verbose       = 1'b0;
    slave.verbose    = 1'b0;
    slave.miso_delay = MISO_DELAY_NS;
    repeat (5) @(negedge clk);
    check(cs_n === 1'b1 && sclk === (CLOCK_POLARITY != 0), "not at rest in reset");
    rstn = 1'b1;

    // 1. Times
    queue_up(1);
    drain();
    check(finish_at - start_at == LATENCY, $sformatf("latency %0d instead of %0d", finish_at - start_at, LATENCY));
    near(monitor.min_ss_sclk, CS_SETUP, "chip select to clock");
    near(monitor.min_sclk_ss, CS_HOLD, "clock to chip select");
    near(monitor.min_half, CLK_DIV, "half a period");
    queue_up(1);
    queue_up(1);
    drain();
    near(monitor.min_ss_high, CS_IDLE + 1, "chip select high");
    wait (!busy);
    near($realtime - monitor.ss_rose, CS_IDLE, "end of busy");

    // 2. Random transactions
    for (int gap = 0; gap <= 90; gap += 45) begin
      for (int stall = 0; stall <= 90; stall += 45) begin
        tx.set_gap(gap);
        rx.set_stall(stall);
        for (int t = 0; t < 25; t++) queue_up($urandom_range(5, 1));
        drain();
      end
    end
    tx.set_gap(0);
    rx.set_stall(0);

    // 3. Not read
    rx.stall_hold(1'b1);
    before_frames = slave.frames;
    queue_up(3);
    #((LATENCY + 4 * FRAME_BITS * CLK_DIV + 50) * CLK_NS);
    check(slave.frames == before_frames + 1, $sformatf("%0d frames without being read", slave.frames - before_frames));
    check(cs_n === 1'b0 && sclk === (CLOCK_POLARITY != 0), "does not wait at rest");
    rx.stall_hold(1'b0);
    drain();

    // 4. Reset inside of a frame
    monitor.enable = 1'b0;
    tx.write(.tdata('1), .tstrb('1), .tkeep('1), .tlast(1'b1));
    @(negedge cs_n);
    repeat (CS_SETUP + CLK_DIV * FRAME_BITS) @(negedge clk);
    rstn = 1'b0;
    @(negedge clk);
    check(cs_n === 1'b1 && sclk === (CLOCK_POLARITY != 0), "not at rest right after a reset");
    repeat (5) @(negedge clk);
    check(!rx_if.tvalid && !tx_if.tready, "not quiet in reset");
    rstn = 1'b1;
    repeat (3 * CS_IDLE + 10) @(negedge clk);
    check(!rx_if.tvalid, "half a frame came out");
    unused = slave.spi_lengths.try_get(before_frames);
    monitor.enable = 1'b1;
    for (int t = 0; t < 20; t++) queue_up($urandom_range(3, 1));
    drain();

    check(monitor.errors == 0, $sformatf("%0d violations of the times on the bus", monitor.errors));
    check(rx_mon.errors == 0, "protocol violations at the output");
    check(slave.aborted <= 1, "frames were cut off");

    $display("suite spi_master: %0d checks, %0d errors", checks, errors);
    if (errors != 0) begin
      $display("TEST FAILED");
      $fatal(1, "errors");
    end
    $display("TEST PASSED");
    $finish;
  end

  initial begin
    #20ms;
    $display("TEST FAILED");
    $fatal(1, "TIMEOUT");
  end

endmodule // spi_master_tb
