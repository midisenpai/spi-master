-------------------------------------------------------------------------------
-- spi_master
--
-- SPI master with AXI-Stream on both sides. A beat is a frame of FRAME_BITS_G bits, a packet is
-- a transaction: chip select stays low from the first frame up to the one with tlast.
--
--   * SCLK is made with a counter in the only clock domain, clk_i / (2 * CLK_DIV_G), and comes
--     from a flip-flop, as all outputs
--   * Each frame sent gives one received. The clock waits between two frames for the next one to
--     send, and for the last one received to be taken: nothing is lost, however long that takes
--   * chip select   CS_SETUP_G clock cycles before the first edge of SCLK, and CS_HOLD_G after the last
--                   CS_IDLE_G clock cycles high, at least, before the next transaction
--     With CLOCK_PHASE_G = 0 the first bit is out when chip select falls: CS_SETUP_G is its setup time
--   * miso_i is taken 1 + SAMPLE_DELAY_G clock cycles after the sampling edge of SCLK, and never later
--     than the slave may change it. More delay makes up for a long way out to the slave and back
--   * busy_o is high from the first frame until chip select has been high for long enough
--
-- One frame of B bits takes, from the transfer at s_axis to the one at m_axis:
-- CS_SETUP_G + (2 * B - 1) * CLK_DIV_G + SAMPLE_DELAY_G + 3 clock cycles with CLOCK_PHASE_G = 1,
-- and CLK_DIV_G fewer with 0.
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity spi_master is
  generic (
    CLOCK_POLARITY_G : natural range 0 to 1 := 0;  -- SCLK at rest
    CLOCK_PHASE_G    : natural range 0 to 1 := 0;  -- 0: sample on its first edge, 1: on its second
    MSB_FIRST_G      : natural range 0 to 1 := 1;
    FRAME_BITS_G     : positive := 8;
    CLK_DIV_G        : positive := 4;              -- Half a period of SCLK, in clock cycles
    CS_SETUP_G       : positive := 4;              -- Clock cycles, as all below
    CS_HOLD_G        : positive := 4;
    CS_IDLE_G        : positive := 4;
    SAMPLE_DELAY_G   : natural  := 0               -- Below CLK_DIV_G
  );
  port (
    -- Clocks n resets
    clk_i            : in  std_logic;
    rstn_i           : in  std_logic;  -- Synchronous, active low

    -- SPI
    sclk_o           : out std_logic;
    cs_n_o           : out std_logic;
    mosi_o           : out std_logic;
    miso_i           : in  std_logic;

    -- Frames to send
    s_axis_tdata     : in  std_logic_vector(FRAME_BITS_G - 1 downto 0);
    s_axis_tvalid    : in  std_logic;
    s_axis_tready    : out std_logic;
    s_axis_tlast     : in  std_logic;

    -- Frames received
    m_axis_tdata     : out std_logic_vector(FRAME_BITS_G - 1 downto 0);
    m_axis_tvalid    : out std_logic;
    m_axis_tready    : in  std_logic;
    m_axis_tlast     : out std_logic;

    -- Status
    busy_o           : out std_logic
  );
end entity spi_master;


architecture rtl of spi_master is

  type spi_state_t is (
    IDLE_STATE,   -- Chip select high
    SHIFT_STATE,
    NEXT_STATE,   -- Between two frames of a transaction
    HOLD_STATE,   -- Behind the last edge
    GAP_STATE     -- Chip select high, but not yet for long enough
  );

  function longest (a, b, c, d : positive) return positive is
    variable max_v : positive := a;
  begin
    if b > max_v then
      max_v := b;
    end if;
    if c > max_v then
      max_v := c;
    end if;
    if d > max_v then
      max_v := d;
    end if;
    return max_v;
  end function longest;

  function level (value : natural) return std_logic is
  begin
    if value = 0 then
      return '0';
    end if;
    return '1';
  end function level;

  constant IDLE_LEVEL_C : std_logic := level(CLOCK_POLARITY_G);
  constant TIMER_MAX_C  : positive  := longest(CLK_DIV_G, CS_SETUP_G, CS_HOLD_G, CS_IDLE_G);
  constant EDGES_C      : positive  := 2 * FRAME_BITS_G;

  signal state_r        : spi_state_t;
  signal timer_r        : natural range 0 to TIMER_MAX_C - 1;
  signal edge_r         : natural range 0 to EDGES_C - 1;
  signal last_r         : std_logic;
  signal tx_r           : std_logic_vector(FRAME_BITS_G - 1 downto 0);  -- Next bit is the highest
  signal ready_s        : std_logic;

  signal sclk_r         : std_logic := IDLE_LEVEL_C;
  signal cs_n_r         : std_logic := '1';
  signal mosi_r         : std_logic := '0';

  signal sample_r       : std_logic_vector(SAMPLE_DELAY_G downto 0);  -- On its way to miso_i
  signal final_r        : std_logic_vector(SAMPLE_DELAY_G downto 0);  -- It is the last bit of the frame
  signal miso_r         : std_logic;
  signal taken_r        : std_logic;                                  -- miso_r is a bit
  signal taken_final_r  : std_logic;
  signal rx_r           : std_logic_vector(FRAME_BITS_G - 1 downto 0);
  signal waiting_r      : std_logic;                                  -- A received frame is due, or not taken yet
  signal m_valid_r      : std_logic;

  -- In the order of transmission: the first bit at the top
  function ordered (data : std_logic_vector(FRAME_BITS_G - 1 downto 0)) return std_logic_vector is
    variable out_v : std_logic_vector(FRAME_BITS_G - 1 downto 0);
  begin
    if MSB_FIRST_G = 1 then
      return data;
    end if;
    for i in 0 to FRAME_BITS_G - 1 loop
      out_v(i) := data(FRAME_BITS_G - 1 - i);
    end loop;
    return out_v;
  end function ordered;

begin

  assert SAMPLE_DELAY_G < CLK_DIV_G
    report "spi_master: SAMPLE_DELAY_G has to be below CLK_DIV_G"
    severity failure;

  sclk_o        <= sclk_r;
  cs_n_o        <= cs_n_r;
  mosi_o        <= mosi_r;
  busy_o        <= '0' when state_r = IDLE_STATE else '1';

  ready_s       <= '1' when (state_r = IDLE_STATE or state_r = NEXT_STATE) and waiting_r = '0' else '0';
  s_axis_tready <= ready_s;

  -----------------------------------------------------------------------------
  -- Sending, and the clock
  -----------------------------------------------------------------------------
  send_p : process (clk_i)
    variable leading_v : boolean;
    variable tx_v      : std_logic_vector(FRAME_BITS_G - 1 downto 0);
  begin
    if rising_edge(clk_i) then
      sample_r(0) <= '0';
      final_r(0)  <= '0';
      if timer_r /= 0 then
        timer_r <= timer_r - 1;
      end if;

      case state_r is
        when IDLE_STATE | NEXT_STATE =>
          if s_axis_tvalid = '1' and ready_s = '1' then
            tx_v    := ordered(s_axis_tdata);
            last_r  <= s_axis_tlast;
            cs_n_r  <= '0';
            edge_r  <= 0;
            state_r <= SHIFT_STATE;
            if state_r = IDLE_STATE then
              timer_r <= CS_SETUP_G - 1;
            else
              timer_r <= CLK_DIV_G - 1;
            end if;
            -- With phase 0 the first bit has to be there before the first edge
            if CLOCK_PHASE_G = 0 then
              mosi_r <= tx_v(FRAME_BITS_G - 1);
              tx_v   := tx_v(FRAME_BITS_G - 2 downto 0) & '0';
            end if;
            tx_r <= tx_v;
          end if;

        when SHIFT_STATE =>
          if timer_r = 0 then
            sclk_r    <= not sclk_r;
            timer_r   <= CLK_DIV_G - 1;
            leading_v := edge_r mod 2 = 0;

            if leading_v = (CLOCK_PHASE_G = 0) then
              sample_r(0) <= '1';
              if edge_r >= EDGES_C - 2 then
                final_r(0) <= '1';
              end if;
            elsif edge_r /= EDGES_C - 1 then
              mosi_r <= tx_r(FRAME_BITS_G - 1);
              tx_r   <= tx_r(FRAME_BITS_G - 2 downto 0) & '0';
            end if;

            if edge_r = EDGES_C - 1 then
              if last_r = '1' then
                state_r <= HOLD_STATE;
                timer_r <= CS_HOLD_G - 1;
              else
                state_r <= NEXT_STATE;
              end if;
            else
              edge_r <= edge_r + 1;
            end if;
          end if;

        when HOLD_STATE =>
          if timer_r = 0 then
            cs_n_r  <= '1';
            state_r <= GAP_STATE;
            timer_r <= CS_IDLE_G - 1;
          end if;

        when GAP_STATE =>
          if timer_r = 0 then
            state_r <= IDLE_STATE;
          end if;
      end case;

      if rstn_i = '0' then
        state_r     <= GAP_STATE;   -- What was cut off may have ended just now
        timer_r     <= CS_IDLE_G - 1;
        edge_r      <= 0;
        last_r      <= '0';
        sclk_r      <= IDLE_LEVEL_C;
        cs_n_r      <= '1';
        mosi_r      <= '0';
        sample_r(0) <= '0';
        final_r(0)  <= '0';
      end if;
    end if;
  end process send_p;

  -----------------------------------------------------------------------------
  -- Receiving
  -----------------------------------------------------------------------------
  g_delay : if SAMPLE_DELAY_G > 0 generate
    delay_p : process (clk_i)
    begin
      if rising_edge(clk_i) then
        sample_r(SAMPLE_DELAY_G downto 1) <= sample_r(SAMPLE_DELAY_G - 1 downto 0);
        final_r(SAMPLE_DELAY_G downto 1)  <= final_r(SAMPLE_DELAY_G - 1 downto 0);
        if rstn_i = '0' then
          sample_r(SAMPLE_DELAY_G downto 1) <= (others => '0');
          final_r(SAMPLE_DELAY_G downto 1)  <= (others => '0');
        end if;
      end if;
    end process delay_p;
  end generate g_delay;

  receive_p : process (clk_i)
  begin
    if rising_edge(clk_i) then
      -- Nothing between the pin and this flip-flop
      miso_r        <= miso_i;
      taken_r       <= sample_r(SAMPLE_DELAY_G);
      taken_final_r <= final_r(SAMPLE_DELAY_G);

      if taken_r = '1' then
        rx_r <= rx_r(FRAME_BITS_G - 2 downto 0) & miso_r;
      end if;

      if m_valid_r = '1' and m_axis_tready = '1' then
        m_valid_r <= '0';
        waiting_r <= '0';
      end if;
      if taken_r = '1' and taken_final_r = '1' then
        m_valid_r <= '1';
      end if;
      if s_axis_tvalid = '1' and ready_s = '1' then
        waiting_r <= '1';
      end if;

      if rstn_i = '0' then
        taken_r       <= '0';
        taken_final_r <= '0';
        m_valid_r     <= '0';
        waiting_r     <= '0';
      end if;
    end if;
  end process receive_p;

  m_axis_tdata  <= ordered(rx_r);
  m_axis_tvalid <= m_valid_r;
  m_axis_tlast  <= last_r;

end architecture rtl;
