
//  i2s_out.sv -- sends samples to the WM8731 audio chip, one bit at a time.



module i2s_out (
    input  logic        clk_aud, // 12 MHz
    input  logic        rst,   // async, any clock domain

    input  logic        rate_44k, // 1 = 44.118 kHz, 0 = 48 kHz (slow-changing)
    input  logic [31:0] sample, // {left, right}, from the 50 MHz side
    output logic        req_toggle, // flips once per sample period

    output logic        dac_lrck,
    output logic        dac_dat
);

    // ---- reset and rate, brought into this clock domain --
    logic [1:0] rst_sync;
    logic       rst_a;
    always_ff @(negedge clk_aud or posedge rst) begin
        if (rst) rst_sync <= 2'b11;
        else     rst_sync <= {rst_sync[0], 1'b0};
    end
    assign rst_a = rst_sync[1];

    logic [1:0] rate_sync;
    always_ff @(negedge clk_aud) rate_sync <= {rate_sync[0], rate_44k};

    // ---- frame counter --
    logic [8:0] last, half;
    assign last = rate_sync[1] ? 9'd271 : 9'd249;
    assign half = rate_sync[1] ? 9'd136 : 9'd125;

    logic [8:0]  cnt, cnt_n;
  
    assign cnt_n = (cnt >= last) ? 9'd0 : cnt + 9'd1;

    logic [31:0] shreg;

    always_ff @(negedge clk_aud) begin
        if (rst_a) begin
            cnt        <= '0;
            shreg      <= '0;
            req_toggle <= 1'b0;
            dac_lrck   <= 1'b0;
            dac_dat    <= 1'b0;
        end
        else begin
            cnt <= cnt_n;

            if (cnt_n == 9'd0) begin
                shreg      <= sample;
                req_toggle <= ~req_toggle;
            end

            dac_lrck <= (cnt_n >= half);

            if (cnt_n >= 9'd1 && cnt_n <= 9'd16)
                dac_dat <= shreg[9'd32 - cnt_n];             // L[15] .. L[0]
            else if (cnt_n >= half + 9'd1 && cnt_n <= half + 9'd16)
                dac_dat <= shreg[9'd16 + half - cnt_n];      // R[15] .. R[0]
            else
                dac_dat <= 1'b0;
        end
    end

endmodule
