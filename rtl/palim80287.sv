// SPDX-License-Identifier: GPL-3.0-or-later
// palim80287: research top for an 80287-style coprocessor. The palim8087
// numeric memory slice is reused unchanged behind an 80287 processor-extension
// front end (NPS1#/NPS2#, CMD0/CMD1, NPRD#/NPWR#, PEREQ/PEACK#, BUSY#, ERROR#).
// Simulation profile only. Not a complete 80287: see
// docs/palim80287-design-20261218.md for the open interface questions.
`timescale 1ns/1ps
module palim80287 #(
    parameter int unsigned BUSY_TAIL=5,
    parameter bit EXPERIMENTAL_F2XM1=1'b0,
    parameter bit EXPERIMENTAL_FPTAN=1'b0,
    parameter bit EXPERIMENTAL_LOGARITHM=1'b0,
    parameter bit EXPERIMENTAL_FPATAN_TINY=1'b0,
    parameter bit EXPERIMENTAL_FBSTP_FRACTIONAL=1'b0,
    parameter bit EXPERIMENTAL_FPATAN_PC64_GAP33=1'b0,
    parameter bit EXPERIMENTAL_FPATAN_SUB33=1'b0,
    parameter bit EXPERIMENTAL_FPATAN_PC64_TABLE=1'b0,
    parameter bit EXPERIMENTAL_FPATAN_PC64_GAP31=1'b0,
    parameter bit EXPERIMENTAL_FPATAN_PC64_GENERAL=1'b0,
    parameter bit EXPERIMENTAL_FPATAN_PC64_FIRST_ROTATION=1'b0,
    parameter bit EXPERIMENTAL_FPATAN_PC64_D14=1'b0,
    parameter bit EXPERIMENTAL_FPATAN_PC64_VECTORING=1'b0,
    parameter bit EXPERIMENTAL_FPATAN_NO_ROTATION=1'b0,
    parameter bit EXPERIMENTAL_FPATAN_ZERO_Y=1'b0,
    parameter bit EXPERIMENTAL_FPATAN_SIGNED=1'b0,
    parameter bit EXPERIMENTAL_FPATAN_RAW_SPECIAL=1'b0,
    parameter bit EXPERIMENTAL_ROUND_C1=1'b0
) (
    // Service clock and enable of the numeric slice. The chip CLK/CKM pair
    // sets only the original internal cadence, which is not modelled; CKM is
    // accepted so that a machine core can wire the pin.
    input wire clk,step_enable,
    input wire reset,ckm,
    input wire nps1_n,nps2,cmd0,cmd1,nprd_n,npwr_n,peack_n,
    input wire [15:0] data_in,
    output wire [15:0] data_out,
    output wire data_oe,
    output wire pereq,busy_n,error_n,
    // Diagnostics, no 80287 pins.
    output wire protected_mode,protocol_fault,memory_faulted,
    output wire [2:0] stack_top,
    output wire [15:0] tag_word,control_word,status_word,
    output wire [19:0] instruction_address,operand_address,
    output wire [10:0] instruction_opcode,
    output wire [15:0] pm_instruction_offset,pm_instruction_selector,pm_operand_offset,pm_operand_selector
);
    wire request_valid,request_ready;
    wire [7:0] request_opcode,request_modrm;
    wire [19:0] request_instruction_address,request_operand_address;
    wire memory_valid,memory_ready,memory_write,memory_error;
    wire [19:0] memory_address;
    wire [7:0] memory_write_data,memory_read_data;
    wire response_valid,slice_busy,interrupt_pending;
    wire [1:0] response_code;
    palim80287_front #(.BUSY_TAIL(BUSY_TAIL)) front(
        .clk(clk),.reset(reset),
        .nps1_n(nps1_n),.nps2(nps2),.cmd0(cmd0),.cmd1(cmd1),.nprd_n(nprd_n),.npwr_n(npwr_n),.peack_n(peack_n),
        .data_in(data_in),.data_out(data_out),.data_oe(data_oe),.pereq(pereq),.busy_n(busy_n),.error_n(error_n),
        .slice_request_valid(request_valid),.slice_request_ready(request_ready),
        .slice_opcode(request_opcode),.slice_modrm(request_modrm),
        .slice_instruction_address(request_instruction_address),.slice_operand_address(request_operand_address),
        .slice_memory_valid(memory_valid),.slice_memory_ready(memory_ready),.slice_memory_write(memory_write),
        .slice_memory_address(memory_address),.slice_memory_write_data(memory_write_data),
        .slice_memory_read_data(memory_read_data),.slice_memory_error(memory_error),
        .slice_response_valid(response_valid),.slice_response_code(response_code),
        .slice_busy(slice_busy),.slice_interrupt_pending(interrupt_pending),.slice_status_word(status_word),
        .slice_pointer_instruction(instruction_address),.slice_pointer_operand(operand_address),
        .protected_mode(protected_mode),.protocol_fault(protocol_fault),
        .pm_instruction_offset(pm_instruction_offset),.pm_instruction_selector(pm_instruction_selector),
        .pm_operand_offset(pm_operand_offset),.pm_operand_selector(pm_operand_selector));
    wire unused_header_validated,unused_header_rejected,unused_session,unused_last_word,unused_next_read,unused_next_last;
    wire unused_next_write,unused_after_next_read,unused_after_next_write,unused_response_numeric,unused_saturated;
    wire unused_interrupt_pin,unused_inspect_ready,unused_inspect_valid,unused_inspect_error;
    wire [15:0] unused_next_write_data,unused_after_next_write_data,unused_response_word,unused_response_mask;
    wire [15:0] unused_status_mask,unused_inspect_data;
    wire [5:0] unused_response_exceptions;
    wire [7:0] unused_response_cycles;
    wire [2:0] unused_pointer_mask;
    palim8087_numeric_memory_slice #(
        .EXPERIMENTAL_F2XM1(EXPERIMENTAL_F2XM1),
        .EXPERIMENTAL_FPTAN(EXPERIMENTAL_FPTAN),
        .EXPERIMENTAL_LOGARITHM(EXPERIMENTAL_LOGARITHM),
        .EXPERIMENTAL_FPATAN_TINY(EXPERIMENTAL_FPATAN_TINY),
        .EXPERIMENTAL_FPATAN_PC64_GAP33(EXPERIMENTAL_FPATAN_PC64_GAP33),
        .EXPERIMENTAL_FPATAN_SUB33(EXPERIMENTAL_FPATAN_SUB33),
        .EXPERIMENTAL_FPATAN_PC64_TABLE(EXPERIMENTAL_FPATAN_PC64_TABLE),
        .EXPERIMENTAL_FPATAN_PC64_GAP31(EXPERIMENTAL_FPATAN_PC64_GAP31),
        .EXPERIMENTAL_FPATAN_PC64_GENERAL(EXPERIMENTAL_FPATAN_PC64_GENERAL),
        .EXPERIMENTAL_FPATAN_PC64_FIRST_ROTATION(EXPERIMENTAL_FPATAN_PC64_FIRST_ROTATION),
        .EXPERIMENTAL_FPATAN_PC64_D14(EXPERIMENTAL_FPATAN_PC64_D14),
        .EXPERIMENTAL_FPATAN_PC64_VECTORING(EXPERIMENTAL_FPATAN_PC64_VECTORING),
        .EXPERIMENTAL_FPATAN_NO_ROTATION(EXPERIMENTAL_FPATAN_NO_ROTATION),
        .EXPERIMENTAL_FPATAN_ZERO_Y(EXPERIMENTAL_FPATAN_ZERO_Y),
        .EXPERIMENTAL_FPATAN_SIGNED(EXPERIMENTAL_FPATAN_SIGNED),
        .EXPERIMENTAL_FPATAN_RAW_SPECIAL(EXPERIMENTAL_FPATAN_RAW_SPECIAL),
        .EXPERIMENTAL_ROUND_C1(EXPERIMENTAL_ROUND_C1),
        .EXPERIMENTAL_FBSTP_FRACTIONAL(EXPERIMENTAL_FBSTP_FRACTIONAL)) core(
        .clk(clk),.initialize(reset),.step_enable(step_enable),
        .request_valid(request_valid),.request_ready(request_ready),
        .request_opcode(request_opcode),.request_modrm(request_modrm),.request_data(80'd0),
        // RESET also defines the pointer diagnostics; the chip's power-up
        // pointer contents are not specified by the data sheets.
        .pointer_power_initialize(reset),.request_pointer_valid(1'b1),
        .request_instruction_address(request_instruction_address),.request_operand_address(request_operand_address),
        .instruction_address(instruction_address),.operand_address(operand_address),
        .instruction_opcode(instruction_opcode),.pointer_defined_mask(unused_pointer_mask),
        .memory_valid(memory_valid),.memory_ready(memory_ready),.memory_write(memory_write),.memory_address(memory_address),
        .memory_write_data(memory_write_data),.memory_read_data(memory_read_data),.memory_error(memory_error),
        .memory_preview_valid(1'b0),.memory_preview_data(16'd0),
        .memory_header_validated(unused_header_validated),.memory_header_rejected(unused_header_rejected),
        .memory_faulted(memory_faulted),.memory_session(unused_session),.memory_last_word(unused_last_word),
        .memory_next_read(unused_next_read),.memory_next_last(unused_next_last),.memory_next_write(unused_next_write),
        .memory_next_write_data(unused_next_write_data),.memory_after_next_read(unused_after_next_read),
        .memory_after_next_write(unused_after_next_write),.memory_after_next_write_data(unused_after_next_write_data),
        // The 80286 has no WAIT pin towards the coprocessor; ERROR# replaces INT.
        .cpu_waiting(1'b0),
        .response_valid(response_valid),.response_ready(1'b1),.response_code(response_code),
        .response_numeric(unused_response_numeric),.response_word(unused_response_word),
        .response_defined_mask(unused_response_mask),.response_exceptions(unused_response_exceptions),
        .response_cycles(unused_response_cycles),.response_cycles_saturated(unused_saturated),
        .stack_top(stack_top),.tag_word(tag_word),.control_word(control_word),.status_word(status_word),
        .status_defined_mask(unused_status_mask),
        .busy(slice_busy),.interrupt_pin(unused_interrupt_pin),.interrupt_pending(interrupt_pending),
        .inspect_valid(1'b0),.inspect_ready(unused_inspect_ready),.inspect_slot(3'd0),.inspect_limb(3'd0),
        .inspect_response_valid(unused_inspect_valid),.inspect_response_ready(1'b1),
        .inspect_response_data(unused_inspect_data),.inspect_response_error(unused_inspect_error));
    wire unused_top=^{ckm,unused_header_validated,unused_header_rejected,unused_session,unused_last_word,unused_next_read,
        unused_next_last,unused_next_write,unused_after_next_read,unused_after_next_write,unused_response_numeric,unused_saturated,
        unused_interrupt_pin,unused_inspect_ready,unused_inspect_valid,unused_inspect_error,unused_next_write_data,
        unused_after_next_write_data,unused_response_word,unused_response_mask,unused_status_mask,unused_inspect_data,
        unused_response_exceptions,unused_response_cycles,unused_pointer_mask};
endmodule
