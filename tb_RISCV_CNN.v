`timescale 1ns / 1ps

module tb_RISCV_CNN;

reg FPGA_clk;
reg rstn;
reg [3:0] tc;
reg mode;
reg st;

wire [6:0] seven_seg;
wire [3:0] anode;

RISCV_CNN dut (
    .FPGA_clk(FPGA_clk),
    .rstn(rstn),
    .tc(tc),
    .mode(mode),
    .st(st),
    .seven_seg(seven_seg),
    .anode(anode)
);

initial begin
    FPGA_clk = 1'b0;
    forever #5 FPGA_clk = ~FPGA_clk; // 100 MHz
end

initial begin
    rstn = 1'b0;
    mode = 1'b0;
    tc = 4'd15;   // run all
    st = 1'b0;

    #200;
    rstn = 1'b1;

    #1000;
    st = 1'b1;

    // test_circuit 有 debounce，所以 st 要按久一點
    #20000000; // 20 ms
    st = 1'b0;

    #30000000; // 再跑 30 ms 等全部測完

    $stop;
end

endmodule