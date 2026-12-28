// 包一個 Intel 的 sld_virtual_jtag，讓電腦可以經過 USB-Blaster 和 FPGA 裡的邏輯通訊。
// 手寫的外殼，不是 IP Catalog 產生的；模擬時換成 sim/models/jtag_vjtag.v。
module jtag_vjtag (
    output wire       tck,
    output wire       tdi,
    input  wire       tdo,
    output wire [1:0] ir,
    output wire       cdr,
    output wire       sdr,
    output wire       udr
);

    sld_virtual_jtag #(
        .sld_auto_instance_index ("NO"),
        .sld_instance_index      (0),
        .sld_ir_width            (2)
    ) u_sld (
        .tck               (tck),
        .tdi               (tdi),
        .tdo               (tdo),
        .ir_in             (ir),
        .ir_out            (ir),
        .virtual_state_cdr (cdr),
        .virtual_state_sdr (sdr),
        .virtual_state_udr (udr)
    );

endmodule
