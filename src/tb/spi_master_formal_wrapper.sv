module spi_master_formal_wrapper;
   parameter int CLOCK_POLARITY_G = 0;
   parameter int CLOCK_PHASE_G    = 0;
   parameter int MSB_FIRST      = 1;
   parameter int RST_LEVEL      = 0;

   logic	 clk  = 0;
   logic	 rstn = 0;

   logic	 m_axis_tvalid;
   logic	 m_axis_tready;
   logic [31:0]  m_axis_tdata;
   logic	 m_axis_tlast;

   logic	 s_axis_tvalid;
   logic	 s_axis_tready;
   logic [31:0]  s_axis_tdata;
   logic	 s_axis_tlast;

   logic [31:0]  num_bytes;
   logic	 busy;

   wire		 sclk;
   wire		 mosi;
   wire		 miso;
   wire		 ss;

   logic         trig = 0;
   logic	 mosi_success_s = '0;
   logic	 miso_success_s = '0;

   // VHDL wrapper to expose parameters
   spi_master_wrapper #(
			.clock_polarity_g(CLOCK_POLARITY_G),
			.clock_phase_g(CLOCK_PHASE_G),
			.msb_first_g(MSB_FIRST),
			.rst_level_g(RST_LEVEL)
			) dut (
			       .clk_in(clk),
			       .rst_in(rstn),
			       .sclk(sclk),
			       .mosi(mosi),
			       .miso(miso),
			       .cs(ss),
			       .s_axis_tdata(s_axis_tdata),
			       .s_axis_tvalid(s_axis_tvalid),
			       .s_axis_tready(s_axis_tready),
			       .s_axis_tlast(s_axis_tlast),
			       .m_axis_tdata(m_axis_tdata),
			       .m_axis_tvalid(m_axis_tvalid),
			       .m_axis_tready(m_axis_tready),
			       .m_axis_tlast(m_axis_tlast),
			       .trigger(trig),
			       .num_bytes(num_bytes),
			       .busy(busy)
			       );

`ifdef FORMAL
   // Clock generation
   parameter int clk_rate = 400000;
   time		 period = 1s/clk_rate;

   always #(period/2) clk = ~clk;

   // Handle time=0 case when no past value is preset/past value is invalid
   



`endif
   

endmodule // spi_master_tb
