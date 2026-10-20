// minimal SV interface + module smoke test for ModelSim
interface smoke_if;
    logic       clk;
    logic [7:0] data;
    logic       valid;
endinterface

module smoke_dut(smoke_if bus);
    always @(posedge bus.clk) if (bus.valid) bus.data <= bus.data + 8'd1;
endmodule

module tb_smoke;
    smoke_if bus();
    smoke_dut dut(bus);
    initial begin
        bus.clk = 1'b0;
        forever #5 bus.clk = ~bus.clk;
    end
    initial begin
        bus.valid = 1'b0; bus.data = 8'd0;
        @(negedge bus.clk); @(negedge bus.clk);
        bus.valid = 1'b1; bus.data = 8'd10;
        @(negedge bus.clk);
        bus.valid = 1'b0;
        @(negedge bus.clk);
        if (bus.data === 8'd11) $display("SMOKE: PASS (data=%0d)", bus.data);
        else                    $display("SMOKE: FAIL (data=%0d exp=11)", bus.data);
        $finish;
    end
endmodule
