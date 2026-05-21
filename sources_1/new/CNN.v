`timescale 1ns / 1ps

module CNN(
    input         clk,
    input         rstn,
    input  [31:0] doutb,
    output reg        web,
    output reg        enb,
    output reg [31:0] dinb,
    output reg [9:0]  addr,
    output reg        done
);

localparam [9:0] INPUT_BASE  = 10'd16;
localparam [9:0] INTER_BASE  = 10'd512;
localparam [9:0] DEFAULT_OUT = 10'd272;

localparam S_WAIT        = 5'd0;
localparam S_CFG_REQ     = 5'd1;
localparam S_CFG_CAP     = 5'd2;
localparam S_OUT_REQ     = 5'd3;
localparam S_OUT_CAP     = 5'd4;
localparam S_BIAS0_REQ   = 5'd5;
localparam S_BIAS0_CAP   = 5'd6;
localparam S_BIAS1_REQ   = 5'd7;
localparam S_BIAS1_CAP   = 5'd8;
localparam S_W_REQ       = 5'd9;
localparam S_W_CAP       = 5'd10;
localparam S_CONV1_INIT  = 5'd11;
localparam S_CONV2_INIT  = 5'd12;
localparam S_READ_REQ    = 5'd13;
localparam S_READ_CAP    = 5'd14;
localparam S_CALC        = 5'd15;
localparam S_WRITE       = 5'd16;
localparam S_FIN_REQ     = 5'd17;
localparam S_FIN_WRITE   = 5'd18;
localparam S_DONE        = 5'd19;
localparam S_MAC         = 5'd20;
localparam S_QUANT       = 5'd21;
localparam S_ADDR_CALC   = 5'd22;

reg [4:0] state;
reg [9:0] wait_count;
reg layer;
reg [2:0] weight_addr;
reg [3:0] tap_idx;
reg [3:0] tap_idx_q;
reg [1:0] byte_sel_q;

reg [5:0] feature_size;
reg [5:0] in_size;
reg [5:0] out_size;
reg [15:0] total_elems;
reg [15:0] elem_idx;
reg [5:0] row;
reg [5:0] col;
reg [15:0] row_base;
reg [9:0] output_base;
reg [31:0] pack_word;
reg signed [31:0] acc;
reg signed [7:0] result_q;
reg signed [7:0] mac_pixel;
reg signed [7:0] mac_weight;
reg mac_last;
reg signed [7:0] bias0;
reg signed [7:0] bias1;

reg signed [7:0] w0 [0:8];
reg signed [7:0] w1 [0:8];
reg signed [7:0] pix [0:8];

reg [15:0] tap_offset_c;
reg [9:0] read_addr_q;
reg [1:0] read_byte_sel_q;

wire signed [31:0] bias0_q12 = {{24{bias0[7]}}, bias0} <<< 6;
wire signed [31:0] bias1_q12 = {{24{bias1[7]}}, bias1} <<< 6;

wire signed [7:0] read_pixel = get_byte(doutb, byte_sel_q);
wire signed [7:0] read_weight = layer ? w1[tap_idx_q] : w0[tap_idx_q];
wire signed [31:0] mac_next = acc + mul_q(mac_pixel, mac_weight);
wire [31:0] pack_next = put_byte(pack_word, elem_idx[1:0], result_q);
wire last_elem = (elem_idx == (total_elems - 16'd1));
wire word_done = (elem_idx[1:0] == 2'd3) || last_elem;
wire [15:0] elem_index_next = row_base + {10'd0, col} + tap_offset_c;
wire [9:0] source_base = layer ? INTER_BASE : INPUT_BASE;

integer i;

function signed [31:0] mul_q;
    input signed [7:0] a;
    input signed [7:0] b;
    begin
        mul_q = $signed({{24{a[7]}}, a}) * $signed({{24{b[7]}}, b});
    end
endfunction

function signed [7:0] get_byte;
    input [31:0] word;
    input [1:0] sel;
    begin
        case (sel)
            2'd0: get_byte = word[31:24];
            2'd1: get_byte = word[23:16];
            2'd2: get_byte = word[15:8];
            default: get_byte = word[7:0];
        endcase
    end
endfunction

function [31:0] put_byte;
    input [31:0] word;
    input [1:0] sel;
    input [7:0] value;
    begin
        case (sel)
            2'd0: put_byte = {value, word[23:0]};
            2'd1: put_byte = {word[31:24], value, word[15:0]};
            2'd2: put_byte = {word[31:16], value, word[7:0]};
            default: put_byte = {word[31:8], value};
        endcase
    end
endfunction

function signed [7:0] quantize_q12;
    input signed [31:0] value;
    reg sign_bit;
    reg [31:0] magnitude;
    reg [31:0] base;
    reg [5:0] fraction;
    reg [31:0] rounded_mag;
    reg signed [32:0] rounded_signed;
    begin
        sign_bit = value[31];
        magnitude = sign_bit ? (~value + 32'd1) : value;
        base = magnitude >> 6;
        fraction = magnitude[5:0];
        rounded_mag = base + ((fraction > 6'd32) ||
                              ((fraction == 6'd32) && (base[0] == 1'b1)));
        rounded_signed = sign_bit ? -$signed({1'b0, rounded_mag}) :
                                    $signed({1'b0, rounded_mag});

        if (rounded_signed > 33'sd127) begin
            quantize_q12 = 8'sh7f;
        end
        else if (rounded_signed < -33'sd128) begin
            quantize_q12 = -8'sd128;
        end
        else begin
            quantize_q12 = rounded_signed[7:0];
        end
    end
endfunction

always @(*) begin
    case (tap_idx)
        4'd0: tap_offset_c = 16'd0;
        4'd1: tap_offset_c = 16'd1;
        4'd2: tap_offset_c = 16'd2;
        4'd3: tap_offset_c = {10'd0, in_size};
        4'd4: tap_offset_c = {10'd0, in_size} + 16'd1;
        4'd5: tap_offset_c = {10'd0, in_size} + 16'd2;
        4'd6: tap_offset_c = {9'd0, in_size, 1'b0};
        4'd7: tap_offset_c = {9'd0, in_size, 1'b0} + 16'd1;
        default: tap_offset_c = {9'd0, in_size, 1'b0} + 16'd2;
    endcase
end

always @(*) begin
    web = 1'b0;
    enb = 1'b0;
    dinb = 32'd0;
    addr = 10'd0;

    case (state)
        S_CFG_REQ: begin
            enb = 1'b1;
            addr = 10'd12;
        end
        S_OUT_REQ: begin
            enb = 1'b1;
            addr = 10'd13;
        end
        S_BIAS0_REQ: begin
            enb = 1'b1;
            addr = 10'd14;
        end
        S_BIAS1_REQ: begin
            enb = 1'b1;
            addr = 10'd15;
        end
        S_W_REQ: begin
            enb = 1'b1;
            addr = {7'd0, weight_addr};
        end
        S_READ_REQ: begin
            enb = 1'b1;
            addr = read_addr_q;
        end
        S_WRITE: begin
            enb = 1'b1;
            web = 1'b1;
            addr = (layer ? output_base : INTER_BASE) + elem_idx[15:2];
            dinb = pack_word;
        end
        S_FIN_REQ: begin
            enb = 1'b1;
            web = 1'b1;
            addr = 10'd13;
            dinb = {21'd0, output_base, 1'b1};
        end
        default: begin
            web = 1'b0;
            enb = 1'b0;
            dinb = 32'd0;
            addr = 10'd0;
        end
    endcase
end

always @(posedge clk or negedge rstn) begin
    if (!rstn) begin
        state <= S_WAIT;
        wait_count <= 10'd0;
        done <= 1'b0;
        layer <= 1'b0;
        weight_addr <= 3'd0;
        tap_idx <= 4'd0;
        tap_idx_q <= 4'd0;
        byte_sel_q <= 2'd0;
        feature_size <= 6'd0;
        in_size <= 6'd0;
        out_size <= 6'd0;
        total_elems <= 16'd0;
        elem_idx <= 16'd0;
        row <= 6'd0;
        col <= 6'd0;
        row_base <= 16'd0;
        output_base <= DEFAULT_OUT;
        pack_word <= 32'd0;
        acc <= 32'sd0;
        result_q <= 8'sd0;
        mac_pixel <= 8'sd0;
        mac_weight <= 8'sd0;
        mac_last <= 1'b0;
        read_addr_q <= 10'd0;
        read_byte_sel_q <= 2'd0;
        bias0 <= 8'sd0;
        bias1 <= 8'sd0;
        for (i = 0; i < 9; i = i + 1) begin
            w0[i] <= 8'sd0;
            w1[i] <= 8'sd0;
            pix[i] <= 8'sd0;
        end
    end
    else begin
        case (state)
            S_WAIT: begin
                done <= 1'b0;
                if (wait_count == 10'd1000) begin
                    state <= S_CFG_REQ;
                end
                else begin
                    wait_count <= wait_count + 10'd1;
                end
            end

            S_CFG_REQ: begin
                state <= S_CFG_CAP;
            end

            S_CFG_CAP: begin
                feature_size <= doutb[6:1];
                state <= S_OUT_REQ;
            end

            S_OUT_REQ: begin
                state <= S_OUT_CAP;
            end

            S_OUT_CAP: begin
                output_base <= (doutb[10:1] == 10'd0) ? DEFAULT_OUT : doutb[10:1];
                state <= S_BIAS0_REQ;
            end

            S_BIAS0_REQ: begin
                state <= S_BIAS0_CAP;
            end

            S_BIAS0_CAP: begin
                bias0 <= doutb[7:0];
                state <= S_BIAS1_REQ;
            end

            S_BIAS1_REQ: begin
                state <= S_BIAS1_CAP;
            end

            S_BIAS1_CAP: begin
                bias1 <= doutb[7:0];
                weight_addr <= 3'd0;
                state <= S_W_REQ;
            end

            S_W_REQ: begin
                state <= S_W_CAP;
            end

            S_W_CAP: begin
                case (weight_addr)
                    3'd0: begin
                        w0[0] <= doutb[31:24];
                        w0[1] <= doutb[23:16];
                        w0[2] <= doutb[15:8];
                        w0[3] <= doutb[7:0];
                    end
                    3'd1: begin
                        w0[4] <= doutb[31:24];
                        w0[5] <= doutb[23:16];
                        w0[6] <= doutb[15:8];
                        w0[7] <= doutb[7:0];
                    end
                    3'd2: begin
                        w0[8] <= doutb[31:24];
                    end
                    3'd3: begin
                        w1[0] <= doutb[31:24];
                        w1[1] <= doutb[23:16];
                        w1[2] <= doutb[15:8];
                        w1[3] <= doutb[7:0];
                    end
                    3'd4: begin
                        w1[4] <= doutb[31:24];
                        w1[5] <= doutb[23:16];
                        w1[6] <= doutb[15:8];
                        w1[7] <= doutb[7:0];
                    end
                    default: begin
                        w1[8] <= doutb[31:24];
                    end
                endcase

                if (weight_addr == 3'd5) begin
                    state <= S_CONV1_INIT;
                end
                else begin
                    weight_addr <= weight_addr + 3'd1;
                    state <= S_W_REQ;
                end
            end

            S_CONV1_INIT: begin
                layer <= 1'b0;
                in_size <= feature_size;
                out_size <= feature_size - 6'd2;
                total_elems <= (feature_size - 6'd2) * (feature_size - 6'd2);
                elem_idx <= 16'd0;
                row <= 6'd0;
                col <= 6'd0;
                row_base <= 16'd0;
                tap_idx <= 4'd0;
                pack_word <= 32'd0;
                acc <= bias0_q12;
                result_q <= 8'sd0;
                state <= S_ADDR_CALC;
            end

            S_CONV2_INIT: begin
                layer <= 1'b1;
                in_size <= feature_size - 6'd2;
                out_size <= feature_size - 6'd4;
                total_elems <= (feature_size - 6'd4) * (feature_size - 6'd4);
                elem_idx <= 16'd0;
                row <= 6'd0;
                col <= 6'd0;
                row_base <= 16'd0;
                tap_idx <= 4'd0;
                pack_word <= 32'd0;
                acc <= bias1_q12;
                result_q <= 8'sd0;
                state <= S_ADDR_CALC;
            end

            S_ADDR_CALC: begin
                read_addr_q <= source_base + elem_index_next[15:2];
                read_byte_sel_q <= elem_index_next[1:0];
                state <= S_READ_REQ;
            end

            S_READ_REQ: begin
                tap_idx_q <= tap_idx;
                byte_sel_q <= read_byte_sel_q;
                state <= S_READ_CAP;
            end

            S_READ_CAP: begin
                pix[tap_idx_q] <= get_byte(doutb, byte_sel_q);
                mac_pixel <= read_pixel;
                mac_weight <= read_weight;
                mac_last <= (tap_idx_q == 4'd8);
                state <= S_MAC;
            end

            S_MAC: begin
                acc <= mac_next;
                if (mac_last) begin
                    state <= S_QUANT;
                end
                else begin
                    tap_idx <= tap_idx_q + 4'd1;
                    state <= S_ADDR_CALC;
                end
            end

            S_QUANT: begin
                result_q <= quantize_q12(acc);
                state <= S_CALC;
            end

            S_CALC: begin
                pack_word <= word_done ? 32'd0 : pack_next;

                if (word_done) begin
                    pack_word <= pack_next;
                    state <= S_WRITE;
                end
                else begin
                    elem_idx <= elem_idx + 16'd1;
                    tap_idx <= 4'd0;
                    acc <= layer ? bias1_q12 : bias0_q12;
                    if (col == out_size - 6'd1) begin
                        col <= 6'd0;
                        row <= row + 6'd1;
                        row_base <= row_base + {10'd0, in_size};
                    end
                    else begin
                        col <= col + 6'd1;
                    end
                    state <= S_ADDR_CALC;
                end
            end

            S_WRITE: begin
                if (last_elem) begin
                    state <= layer ? S_FIN_REQ : S_CONV2_INIT;
                end
                else begin
                    elem_idx <= elem_idx + 16'd1;
                    tap_idx <= 4'd0;
                    acc <= layer ? bias1_q12 : bias0_q12;
                    if (col == out_size - 6'd1) begin
                        col <= 6'd0;
                        row <= row + 6'd1;
                        row_base <= row_base + {10'd0, in_size};
                    end
                    else begin
                        col <= col + 6'd1;
                    end
                    state <= S_ADDR_CALC;
                end
            end

            S_FIN_REQ: begin
                state <= S_FIN_WRITE;
            end

            S_FIN_WRITE: begin
                done <= 1'b1;
                state <= S_DONE;
            end

            S_DONE: begin
                done <= 1'b1;
            end

            default: begin
                state <= S_WAIT;
            end
        endcase
    end
end

endmodule
