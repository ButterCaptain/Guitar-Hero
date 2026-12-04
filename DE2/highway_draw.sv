//  highway_draw.sv  --  the Guitar Hero highway renderer


import highway_pkg::*;

module highway_draw (
    // ---- clock and reset ---
    input  logic clk50, // 50 MHz board clock
    input  logic rst, // synchronous, active high

    // ---- the note chart ---
    // Driven from outside by note_feeder. Two bits per cell:
    //   CELL_EMPTY    nothing here
    //   CELL_NOTE     a note to hit -- a tap, or the head of a hold. Rectangle.
    //   CELL_HOLD     tail body trailing behind a hold head. Thin line.
    //   CELL_HOLD_END the release marker at the end of a tail. Draws as NOTHING.
    // slots[lane][0]           = right at the hit line (closest to you)
    // slots[lane][N_SLOTS-1]   = far end of the highway (the horizon)
    input  logic [N_LANES-1:0][N_SLOTS-1:0][1:0] slots,
    input logic [N_LANES-1:0] frets,  // "the user should be holding this fret"



    // EFFECTS
    // From note_feeder's effects reader, through guitar_top.
    input  logic        effect_fire,     // one-clock pulse: an effect is due
    input  logic [31:0] effect_word,     // its effects.hex word

    // ---- VGA out --
    output logic       hsync,
    output logic       vsync,
    output logic       frame_tick, // one pulse per frame, drives the game
    output logic       vga_clk, // 25 MHz pixel clock -> VGA_CLK pin
    output logic       blank_n,// active low -> VGA_BLANK_N pin

    output logic [COLOR_BITS-1:0] vga_r,
    output logic [COLOR_BITS-1:0] vga_g,
    output logic [COLOR_BITS-1:0] vga_b,
    // ---- hold line output ---
    output logic [N_LANES-1:0] hold_line
);

    localparam int TAIL_SHIFT = 2;
    localparam int TAIL_DIM_SHIFT = 1;

    localparam logic [9:0] TOP_ROW = 10'(TOP_Y); // first row of the highway
    localparam logic [9:0] BOT_ROW = 10'(BOT_Y); // last row = the hit line

    // Glow Stuff
    // How many scanlines tall the white glow is at the hit line
    localparam int GLOW_HEIGHT = 64;

    //  vga_sync owns the pixel clock and the sync pulses. All we want from it
    //  is the beam position (x, y) and `visible`, which is low during the
    //  blanking intervals (the off-screen margins the monitor needs).


    logic [9:0] x, y; // beam position. x = 0..639, y = 0..479 on screen
    logic       visible; // 1 while the beam is in the visible 640x480 area

    vga_sync sync_unit (
        .clk50      (clk50),
        .rst        (rst),
        .hsync      (hsync),
        .vsync      (vsync),
        .x          (x),
        .y          (y),
        .visible    (visible),
        .frame_tick (frame_tick),
        .vga_clk    (vga_clk),
        .blank_n    (blank_n)
    );


    logic [9:0] last_x;
    logic       new_line;

    logic [7:0] flashTimer;

    logic [7:0] inboundFlashTimer;

    logic [7:0] redShimmerValue;
    logic [3:0] redShimmerFlucuation;

    logic flash_on;
    assign flash_on = (flashTimer != 0);

    logic inbflash_on;
    assign inbflash_on = (inboundFlashTimer != 0);

    logic redShimmer_on;
    assign redShimmer_on = (redShimmerValue != 0);

    logic [4:0] laneMask;

    always_ff @(posedge clk50) begin
        last_x <= x;
    end

    always_ff @(posedge clk50) begin
        if(rst)
            flashTimer <= '0;
        else if(effect_fire && !effect_word[22] && effect_word[15] == '1) // flash
            flashTimer <= 8'd8;
        else if (frame_tick && flashTimer != 0) begin
            flashTimer <= flashTimer - 1'b1;
        end

        

             if(rst)
            inboundFlashTimer <= '0;
        else if(effect_fire && !effect_word[22] && effect_word[16] == 1) begin // flash lanes
            inboundFlashTimer <= 8'd8;
            laneMask <= effect_word[21:17];
        end
        else if (frame_tick && inboundFlashTimer != 0)
            inboundFlashTimer <= inboundFlashTimer - 1'b1;


            if(rst) begin
            redShimmerValue <= '0;
            redShimmerFlucuation <= '0;
            end
        else if(effect_fire && effect_word[22] == 1) // red shimmer
            redShimmerValue <= effect_word[21:15];
        else if (frame_tick && redShimmerValue != 0) begin
            redShimmerFlucuation <= redShimmerFlucuation + 5; 
        end

            
    end

    always_comb begin
        new_line = (x == 10'd0) && (last_x != 10'd0);
    end



    logic signed [19:0] edge_acc [0:5];   // the six running totals, in Q8

    always_ff @(posedge clk50) begin
        if (rst) begin
            for (int i = 0; i < 6; i++) edge_acc[i] <= '0;
        end
        else if (new_line) begin
            if (y == TOP_ROW) begin
                // First row of the highway: LOAD the starting positions.
                for (int i = 0; i < 6; i++) begin
                    edge_acc[i] <= signed'(EDGE_TOP_Q8[i]);
                end
            end
            else if (y > TOP_ROW && y <= BOT_ROW) begin
                // Every row after that: ADD the slope. This is the whole trick.
                for (int i = 0; i < 6; i++) begin
                    edge_acc[i] <= edge_acc[i] + signed'(EDGE_STEP_Q8[i]);
                end
            end
            // Outside the highway we leave the accumulators alone; nothing
            // reads them there.
        end
    end

    // Back from Q8 to real screen pixels: drop the 8 fractional bits.
    // Bits [17:8] are the integer part, which is all a 640-wide screen needs.
    logic [9:0] edge_x [0:5];

    always_comb begin
        for (int i = 0; i < 6; i++) begin
            edge_x[i] = edge_acc[i][17:8];
        end
    end

  
    //  WHICH LANE IS THIS PIXEL IN, AND IS IT ON A WHITE LINE?
    //
    //  edge_x[0]   edge_x[1]   edge_x[2]   edge_x[3]   edge_x[4]  edge_x[5]
    //      |  lane 0  |  lane 1  |  lane 2  |  lane 3  |  lane 4  |


    logic       row_in_range; // is this scanline inside the highway at all?
    logic       in_highway; // is this pixel inside the painted trapezoid?
    logic [2:0] lane_idx; // 0..4, which lane. Junk unless in_highway.
    logic       on_outline; // is this pixel part of the white wireframe?
    
    localparam int SHIM_CENTER = 16; // bar center: this many px outside the highway edge

    logic on_shimmer;
    logic [7:0] shimHalf; // how far the bar reaches each side of its center
    assign shimHalf = (redShimmerValue >> 1) + redShimmerFlucuation[3:2];

    always_comb begin
        // --- vertical test: are we between the far edge and the hit line? ---
        row_in_range = (y >= TOP_ROW) && (y <= BOT_ROW);

        // --- horizontal test: which of the five lanes, if any? --------------
        // Defaults first, so every path assigns something (no accidental
        // latches, and no X's in simulation).
        in_highway = 1'b0;
        lane_idx   = 3'd0;


        // draw the bounds
        if (row_in_range) begin
            if      (x >= edge_x[0] && x < edge_x[1]) begin in_highway = 1'b1; lane_idx = 3'd0; end
            else if (x >= edge_x[1] && x < edge_x[2]) begin in_highway = 1'b1; lane_idx = 3'd1; end
            else if (x >= edge_x[2] && x < edge_x[3]) begin in_highway = 1'b1; lane_idx = 3'd2; end
            else if (x >= edge_x[3] && x < edge_x[4]) begin in_highway = 1'b1; lane_idx = 3'd3; end
            else if (x >= edge_x[4] && x < edge_x[5]) begin in_highway = 1'b1; lane_idx = 3'd4; end
        end

        on_shimmer = 1'b0;
if (row_in_range && redShimmer_on) begin
    // left bar
    if (x + SHIM_CENTER + shimHalf >= edge_x[0] &&
        x + SHIM_CENTER <= edge_x[0] + shimHalf &&
        x < edge_x[0])
        on_shimmer = 1'b1;

    // right bar
    if (x + shimHalf >= edge_x[5] + SHIM_CENTER &&
        x <= edge_x[5] + SHIM_CENTER + shimHalf &&
        x > edge_x[5])
        on_shimmer = 1'b1;
end   



        // --- the white wireframe -------
        on_outline = 1'b0;

        if (row_in_range) begin
            for (int i = 0; i < 6; i++) begin
                if (x == edge_x[i]) on_outline = 1'b1;
            end
        end

        // The two horizontal lines that close the shape top and bottom.
        if ((y == TOP_ROW || y == BOT_ROW) && x >= edge_x[0] && x <= edge_x[5]) begin
            on_outline = 1'b1;
        end
    end

    logic [LUT_BITS-1:0]  slot_data; // raw LUT word for this row
    logic                 slot_valid;// top bit: row is inside the highway
    logic [SLOT_BITS-1:0] depth_slot; // lower bits: how far away this row is
    logic                 slot_span; // this row also covers depth_slot + 1

    always_comb begin
        // y[8:0] because SLOT_LUT has 480 entries and only needs 9 index bits.
        // The guard keeps us from reading off the end during blanking.
        slot_data  = (y < 10'(SCREEN_H)) ? SLOT_LUT[y[8:0]] : '0;

        slot_span  = slot_data[SLOT_BITS+1];      // span sits above valid
        slot_valid = slot_data[SLOT_BITS];        // the flag sits above the slot
        depth_slot = slot_data[SLOT_BITS-1:0];
    end

    //  WHAT IS IN THIS CELL, AND WHAT DOES THE PLAYER OWE US?
    //
    //  THE FOUR CELL CODES, AND THE PICTURE THEY MAKE
    //
    //      CELL_NOTE      a note to hit -- tap or hold head. Full-width
    //                     rectangle, full brightness.
    //      CELL_HOLD      tail body. Thin dim line down the middle of the lane.
    //      CELL_HOLD_END  release marker. DRAWS AS NOTHING. It is not a note,
    //                     it is just where the tail stops.
    //      CELL_EMPTY     nothing.
    //
    //  A held note therefore looks like this coming down the highway -- the
    //  rectangle in front, a thin line trailing behind it, and nothing at all
    //  where the chart's second note sits:
    //
    //          horizon
    //            .              <- CELL_HOLD_END, invisible
    //            |              <- CELL_HOLD, thin line
    //            |
    //            |
    //          [===]            <- CELL_NOTE, the rectangle you strum
    //          hit line
    //
    always_comb begin
        for (int L = 0; L < N_LANES; L++) begin
            hold_line[L] = (slots[L][0] == CELL_HOLD);
        end
    end


    //  THE THIN RIBBON FOR TAILS
    logic [9:0] lane_l; // left edge of the lane this pixel is in
    logic [9:0] lane_r;// right edge
    logic [9:0] lane_w; // width in pixels (shrinks toward the horizon)
    logic [9:0] lane_mid; // centre
    logic [9:0] band_half; // half the ribbon's width
    logic       in_tail_band; // is this pixel inside the ribbon?

    always_comb begin
        lane_l   = edge_x[lane_idx];
        lane_r   = edge_x[lane_idx + 3'd1]; // lane_idx maxes at 4, so index 5
        lane_w   = lane_r - lane_l;
        lane_mid = lane_l + (lane_w >> 1);// >> 1 is divide by 2

        // change this back for the narrower width of note tails
        band_half = lane_w >> TAIL_SHIFT;
        //band_half = (lane_w >> 3) + (lane_w >> 4);   // 3/8 of the lane total


        // Up at the horizon a lane is only ~19 px wide, and 19 >> 3 = 2... but
        // if you crank TAIL_SHIFT up it can hit 0 and the tail vanishes. Floor
        // it at one pixel so a tail is always visible.
        if (band_half == 10'd0) band_half = 10'd1;

        in_tail_band = (x + band_half >= lane_mid) && (x <= lane_mid + band_half);
    end


    //  PAINT THE PIXEL
    //  The layers are drawn in this order:
    //      1. black background
    //      2. notes and tails
    //      3. the white wireframe on top of everything

    logic [COLOR_BITS-1:0] draw_r, draw_g, draw_b;
    logic [1:0] note_cell;   // what is in this pixel's cell of the chart
    logic [1:0] cell_a;      // the row's own slot
    logic [1:0] cell_b;      // slot+1, only when the row spans a skipped slot

    // Glow Stuff
    logic [9:0] glow_dist; 
    logic [COLOR_BITS:0] r_add, g_add, b_add;

    always_comb begin
        // ---- layer 1: background -----
        draw_r = '0;
        draw_g = '0;
        draw_b = '0;

        if (flash_on) begin
            draw_r = flashTimer << 4;
            draw_g = flashTimer << 4;
            draw_b = flashTimer << 4;

            if(in_highway) begin
                draw_r = flashTimer << 2;
                draw_g = flashTimer << 2;
                draw_b = flashTimer << 2;
            end
        end

        if (inbflash_on) begin
        
            //here
    

            if(in_highway && laneMask[lane_idx]) begin
                draw_r = inboundFlashTimer << 4;
                draw_g = inboundFlashTimer << 4;
                draw_b = inboundFlashTimer << 4;
            end
        end

        
        glow_dist = 10'd0;
        r_add     = '0;
        g_add     = '0;
        b_add     = '0;

        // ---- look up this pixel's cell -------------------------------------
        // "which lane"  x  "how far away"  ->  one cell of the chart.
        // On a spanning row we read two cells and keep the more important one:
        // NOTE beats HOLD beats nothing (HOLD_END draws as nothing anyway).
        // slot_span is never set on slot 127, so depth_slot + 1 cannot wrap.
        note_cell = CELL_EMPTY;
        cell_a    = CELL_EMPTY;
        cell_b    = CELL_EMPTY;
        if (in_highway && slot_valid) begin
            cell_a = slots[lane_idx][depth_slot];
            if (slot_span) cell_b = slots[lane_idx][depth_slot + 1'b1];

            if      (cell_a == CELL_NOTE || cell_b == CELL_NOTE) note_cell = CELL_NOTE;
            else if (cell_a == CELL_HOLD || cell_b == CELL_HOLD) note_cell = CELL_HOLD;
        end

        // ---- layer 2: notes and tails --------------------------------------
        //
        //    CELL_NOTE      full lane width, full brightness   (the rectangle)
        //    CELL_HOLD      thin ribbon, dimmed                (the tail)
        //    CELL_HOLD_END  nothing at all                     (release marker)
        //    CELL_EMPTY     nothing at all
        //
        // CELL_HOLD_END and CELL_EMPTY both fall through to the background set
        // above, so they need no branch of their own.
        if (note_cell == CELL_NOTE) begin
            draw_r = LANE_R[lane_idx];
            draw_g = LANE_G[lane_idx];
            draw_b = LANE_B[lane_idx];
        end
        else if (note_cell == CELL_HOLD && in_tail_band) begin
            draw_r = LANE_R[lane_idx] >> TAIL_DIM_SHIFT;
            draw_g = LANE_G[lane_idx] >> TAIL_DIM_SHIFT;
            draw_b = LANE_B[lane_idx] >> TAIL_DIM_SHIFT;
        end

        // Button Pressing Glow 
        // Is it in the highway, is the fret pressed, and is it in the glow area?
        if(in_highway && frets[lane_idx] && (y >= (BOT_ROW - 10'(GLOW_HEIGHT))) && (y <= BOT_ROW)) begin

            glow_dist = y - (BOT_ROW - 10'(GLOW_HEIGHT));

            r_add = {1'b0, draw_r} + 9'(glow_dist << 2);
            g_add = {1'b0, draw_g} + 9'(glow_dist << 2);
            b_add = {1'b0, draw_b} + 9'(glow_dist << 2);

       
            draw_r = r_add[COLOR_BITS] ? '1 : r_add[COLOR_BITS-1:0];
            draw_g = g_add[COLOR_BITS] ? '1 : g_add[COLOR_BITS-1:0];
            draw_b = b_add[COLOR_BITS] ? '1 : b_add[COLOR_BITS-1:0];
        end

        if (on_shimmer) begin
            draw_r = {1'b1, redShimmerFlucuation, 3'b000};   // 128..252, the same for every pixel this frame
            draw_g = '0;
            draw_b = '0;
        end

        // ---- layer 3: the wireframe, last so it is always on top -----------
        if (on_outline) begin
            draw_r = '1;        // all ones = full white, whatever COLOR_BITS is
            draw_g = '1;
            draw_b = '1;
        end
    end


    always_comb begin
        vga_r = visible ? draw_r : '0;
        vga_g = visible ? draw_g : '0;
        vga_b = visible ? draw_b : '0;
    end

endmodule
