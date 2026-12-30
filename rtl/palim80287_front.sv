// SPDX-License-Identifier: GPL-3.0-or-later
// 80287 processor-extension front end for the palim8087 numeric memory slice.
// Digital profile: all pins are sampled on the service clock, with no
// asynchronous synchronizers and no original electrical or cycle timing.
// What the 80286 writes to 00F8h and 00FCh, and in which order, follows the
// ESC bus sequence of a real 80286 recorded by the palim286 CPU core from
// SingleStepTests 80286 captures (no 80287 attached); see
// docs/palim80287-stage2-20261218.md. The FNSTSW AX transfer and the 00F8h
// status read remain project assumptions.
`timescale 1ns/1ps
module palim80287_front #(
    // BUSY# stays asserted for this many service cycles after the work ends,
    // so that ERROR# leads BUSY# inactive (Intel 210920-008 TILBH, p. 3-136).
    parameter int unsigned BUSY_TAIL=5
) (
    input wire clk,
    input wire reset,
    // Processor-extension pins, active levels as on the chip.
    input wire nps1_n,nps2,cmd0,cmd1,nprd_n,npwr_n,peack_n,
    input wire [15:0] data_in,
    output wire [15:0] data_out,
    output wire data_oe,
    output reg pereq,
    output wire busy_n,error_n,
    // Numeric memory slice command side.
    output wire slice_request_valid,
    input wire slice_request_ready,
    output wire [7:0] slice_opcode,slice_modrm,
    output wire [19:0] slice_instruction_address,slice_operand_address,
    // Numeric memory slice atomic byte backend.
    input wire slice_memory_valid,
    output wire slice_memory_ready,
    input wire slice_memory_write,
    input wire [19:0] slice_memory_address,
    input wire [7:0] slice_memory_write_data,
    output wire [7:0] slice_memory_read_data,
    output wire slice_memory_error,
    input wire slice_response_valid,
    input wire [1:0] slice_response_code,
    input wire slice_busy,slice_interrupt_pending,
    input wire [15:0] slice_status_word,
    input wire [19:0] slice_pointer_instruction,slice_pointer_operand,
    // Diagnostics, no 80287 pin.
    output reg protected_mode,
    output reg protocol_fault,
    output wire [15:0] pm_instruction_offset,pm_instruction_selector,pm_operand_offset,pm_operand_selector
);
    localparam [1:0] PORT_COMMAND=2'd0,PORT_DATA=2'd1,PORT_POINTER=2'd2;
    // ---------------------------------------------------------------- pins
    wire selected=!nps1_n && nps2;
    reg npwr_q,nprd_q,peack_q;
    reg [1:0] write_port;
    reg [15:0] write_word;
    reg write_selected;
    always @(posedge clk)begin
        if(reset)begin npwr_q<=1;nprd_q<=1;peack_q<=1;write_port<=0;write_word<=0;write_selected<=0;end
        else begin
            npwr_q<=npwr_n;nprd_q<=nprd_n;peack_q<=peack_n;
            // Command lines and data are valid for the whole strobe (210920-008
            // TAVWL/TDVWH, p. 3-135); keep the last value seen while it is low.
            if(!npwr_n)begin write_port<={cmd1,cmd0};write_word<=data_in;write_selected<=selected;end
        end
    end
    reg [1:0] read_port;
    reg read_selected;
    always @(posedge clk)begin
        if(reset)begin read_port<=0;read_selected<=0;end
        else if(!nprd_n)begin read_port<={cmd1,cmd0};read_selected<=selected;end
    end
    wire write_event=npwr_n && !npwr_q && write_selected;
    wire read_event=nprd_n && !nprd_q && read_selected;
    wire peack_fall=!peack_n && peack_q;
    // ------------------------------------------------------- command words
    reg [15:0] pointer_word [0:3];
    reg [2:0] pointer_count;
    // A command collects its address words before it is forwarded.
    reg collecting,collect_forward,collect_done;
    reg [7:0] collect_opcode,collect_modrm;
    reg command_full,command_memory;
    reg [7:0] command_opcode,command_modrm;
    reg [15:0] command_ip,command_cs,command_offset,command_selector;
    reg status_ax_valid;
    reg [15:0] status_ax;
    wire [15:0] command_word=write_word;
    // The command word is {ModRM, opcode}: the ESC opcode byte (D8h-DFh) in
    // bits 7..0 and the ModRM byte in bits 15..8 (captured 80286 sequence).
    wire [7:0] arriving_opcode={5'b11011,command_word[2:0]};
    wire [7:0] arriving_modrm=command_word[15:8];
    wire arriving_setpm=arriving_opcode==8'hdb && arriving_modrm==8'he4;
    wire arriving_eni_disi=arriving_opcode==8'hdb && (arriving_modrm==8'he0 || arriving_modrm==8'he1);
    wire arriving_stsw_ax=arriving_opcode==8'hdf && arriving_modrm==8'he0;
    wire command_event=write_event && write_port==PORT_COMMAND;
    wire forward_event=command_event && !arriving_setpm && !arriving_eni_disi && !arriving_stsw_ax;
    // After the command come the IP of its first prefix and CS, and for a
    // memory operand the operand offset and segment value, all to 00FCh.
    wire pointer_event=write_event && write_port==PORT_POINTER;
    wire [2:0] pointer_total=collect_modrm[7:6]==2'b11 ? 3'd2 : 3'd4;
    // Real-address mode keeps the 8087 20-bit image: selector*16+offset.
    function automatic [19:0] linear(input [15:0] selector,input [15:0] offset);
        linear={selector,4'd0}+{4'd0,offset};
    endfunction
    // --------------------------------------------- protected-mode pointers
    // In protected mode the slice receives a unique tag instead of linear
    // addresses. Its unchanged S-97 pointer bank then reports which command it
    // recorded; the selector/offset pair of that command is published here.
    reg [15:0] pm_ip,pm_cs,pm_offset,pm_selector;
    reg [15:0] flight_ip,flight_cs,flight_offset,flight_selector;
    reg [19:0] flight_tag,next_tag;
    reg flight_pm;
    assign pm_instruction_offset=pm_ip;assign pm_instruction_selector=pm_cs;
    assign pm_operand_offset=pm_offset;assign pm_operand_selector=pm_selector;
    // Tags never equal the slice's present pointers, so equality can only
    // come from the slice recording the command that carries the tag.
    wire [19:0] tag_step=next_tag+20'd1;
    wire [19:0] tag_skip=tag_step==20'd0 ? 20'd1 : tag_step;
    wire tag_taken=next_tag==slice_pointer_instruction || next_tag==slice_pointer_operand || next_tag==20'd0;
    // The comparison of the clock before, for the present next_tag. It is
    // ready long before a command is complete, so no command waits for it. A
    // pointer written in between cannot hold next_tag: in protected mode the
    // slice records older tags or zero (restore, FNINIT).
    reg tag_ready;
    // ------------------------------------------------- command forwarding
    reg in_flight;
    reg [19:0] flight_base;
    reg flight_restore,flight_store_context;
    // In protected mode a command waits while its tag would collide.
    assign slice_request_valid=command_full && !(protected_mode && !tag_ready);
    assign slice_opcode=command_opcode;
    assign slice_modrm=command_modrm;
    assign slice_instruction_address=protected_mode ? next_tag : linear(command_cs,command_ip);
    assign slice_operand_address=protected_mode ? next_tag : linear(command_selector,command_offset);
    wire forwarded=slice_request_valid && slice_request_ready;
    wire forwarding_init=forwarded && command_opcode==8'hdb && command_modrm==8'he3;
    wire context_command=(command_opcode==8'hd9 || command_opcode==8'hdd) && command_modrm[7:6]!=2'b11 &&
        (command_modrm[5:3]==3'd4 || command_modrm[5:3]==3'd6);
    // -------------------------------------------------- operand word channel
    reg read_buffer_valid,write_buffer_full,write_low_valid,peack_seen;
    reg [15:0] read_buffer,write_buffer;
    reg [19:0] read_buffer_offset,write_buffer_offset;
    reg [7:0] write_low;
    reg [63:0] restore_image;
    wire [19:0] byte_offset=slice_memory_address-flight_base;
    wire [19:0] word_offset={byte_offset[19:1],1'b0};
    wire substitute=protected_mode && flight_store_context && byte_offset>=20'd6 && byte_offset<20'd14;
    wire capture=protected_mode && flight_restore && byte_offset>=20'd6 && byte_offset<20'd14;
    wire [63:0] pm_image={pm_selector,pm_offset,pm_cs,pm_ip};
    wire [5:0] image_shift={byte_offset[2:0]-3'd6,3'd0};
    wire [7:0] stored_byte=substitute ? 8'(pm_image >> image_shift) : slice_memory_write_data;
    wire read_hit=read_buffer_valid && read_buffer_offset==word_offset;
    wire [7:0] read_byte=byte_offset[0] ? read_buffer[15:8] : read_buffer[7:0];
    wire read_request=slice_memory_valid && !slice_memory_write;
    wire write_request=slice_memory_valid && slice_memory_write;
    wire write_accept=byte_offset[0] ? write_low_valid && !write_buffer_full : !write_low_valid;
    assign slice_memory_ready=in_flight && (read_request ? read_hit : write_request && write_accept);
    // A protected-mode restore hands the unchanged slice a zero pointer image:
    // the selector/offset fields are kept here and would fail its 8087 checks.
    assign slice_memory_read_data=capture ? 8'd0 : read_byte;
    assign slice_memory_error=1'b0;
    wire want_word=in_flight && read_request && !read_buffer_valid;
    // ----------------------------------------------------------- data out
    wire data_port=read_port==PORT_DATA;
    wire [1:0] live_port={cmd1,cmd0};
    assign data_oe=selected && !nprd_n;
    assign data_out=live_port==PORT_DATA ? (status_ax_valid ? status_ax : write_buffer) : slice_status_word;
    // ---------------------------------------------------------- BUSY/ERROR
    reg [7:0] busy_tail;
    // A store word still waiting in the buffer keeps BUSY# active: data channel
    // requests occur only while BUSY# is active (Intel 210760-002 p. 6-6), and a
    // WAIT after a store must find the value in memory (210920-008 p. 3-127).
    wire working=(collecting && collect_forward) || collect_done || command_full || in_flight || write_buffer_full || (slice_busy && !slice_interrupt_pending);
    assign busy_n=!(working || busy_tail!=0);
    assign error_n=!slice_interrupt_pending;
    integer i;
    always @(posedge clk)begin
        if(reset)begin
            protected_mode<=0;protocol_fault<=0;pointer_count<=0;command_full<=0;command_memory<=0;
            collecting<=0;collect_forward<=0;collect_done<=0;collect_opcode<=0;collect_modrm<=0;
            command_opcode<=0;command_modrm<=0;command_ip<=0;command_cs<=0;command_offset<=0;command_selector<=0;
            status_ax_valid<=0;status_ax<=0;pm_ip<=0;pm_cs<=0;pm_offset<=0;pm_selector<=0;
            flight_ip<=0;flight_cs<=0;flight_offset<=0;flight_selector<=0;flight_tag<=0;flight_pm<=0;next_tag<=20'd1;tag_ready<=0;
            in_flight<=0;flight_base<=0;flight_restore<=0;flight_store_context<=0;
            read_buffer_valid<=0;write_buffer_full<=0;write_low_valid<=0;peack_seen<=0;
            read_buffer<=0;write_buffer<=0;read_buffer_offset<=0;write_buffer_offset<=0;write_low<=0;restore_image<=0;
            busy_tail<=0;pereq<=0;
            for(i=0;i<4;i=i+1)pointer_word[i]<=0;
        end else begin
            busy_tail<=working ? 8'(BUSY_TAIL) : busy_tail!=0 ? busy_tail-8'd1 : 8'd0;
            if(tag_taken && !forwarded)next_tag<=tag_skip;
            tag_ready<=!tag_taken && !(forwarded && protected_mode);
            if(pointer_event)begin
                if(!collecting)protocol_fault<=1;
                else begin
                    pointer_word[pointer_count[1:0]]<=write_word;pointer_count<=pointer_count+3'd1;
                    if(pointer_count+3'd1==pointer_total)begin collecting<=0;collect_done<=collect_forward;end
                end
            end
            if(write_event && write_port==2'd3)protocol_fault<=1;
            if(command_event)begin
                if(collecting || collect_done)protocol_fault<=1;
                collecting<=1;pointer_count<=0;collect_forward<=forward_event;
                collect_opcode<=arriving_opcode;collect_modrm<=arriving_modrm;
                if(arriving_setpm)protected_mode<=1;
                if(arriving_stsw_ax)begin status_ax<=slice_status_word;status_ax_valid<=1;end
            end
            if(forwarded)begin
                command_full<=0;in_flight<=1;flight_base<=protected_mode ? next_tag : linear(command_selector,command_offset);
                flight_restore<=context_command && command_modrm[5:3]==3'd4;
                flight_store_context<=context_command && command_modrm[5:3]==3'd6;
                flight_pm<=protected_mode;flight_tag<=next_tag;
                if(protected_mode)next_tag<=tag_skip;
                flight_ip<=command_ip;flight_cs<=command_cs;flight_offset<=command_offset;flight_selector<=command_selector;
            end
            // After the forwarding above, so that a command completed in the
            // cycle the previous one is forwarded is kept.
            if(collect_done)begin
                collect_done<=0;
                if(command_full && !forwarded)protocol_fault<=1;
                command_full<=1;command_opcode<=collect_opcode;command_modrm<=collect_modrm;
                command_memory<=collect_modrm[7:6]!=2'b11;
                command_ip<=pointer_word[0];command_cs<=pointer_word[1];
                if(collect_modrm[7:6]!=2'b11)begin command_offset<=pointer_word[2];command_selector<=pointer_word[3];end
            end
            if(forwarding_init)begin
                // FNINIT cancels a running transfer inside the slice.
                read_buffer_valid<=0;write_buffer_full<=0;write_low_valid<=0;peack_seen<=0;
            end
            if(slice_response_valid && in_flight && !forwarded)begin
                in_flight<=0;
                if(flight_restore && flight_pm && slice_response_code==2'd0)begin
                    pm_ip<=restore_image[15:0];pm_cs<=restore_image[31:16];
                    pm_offset<=restore_image[47:32];pm_selector<=restore_image[63:48];
                end
            end
            // Publish the protected-mode pointers when the slice records them.
            if(flight_pm && slice_pointer_instruction==flight_tag)begin pm_ip<=flight_ip;pm_cs<=flight_cs;end
            if(flight_pm && slice_pointer_operand==flight_tag)begin pm_offset<=flight_offset;pm_selector<=flight_selector;end
            // Byte backend.
            if(slice_memory_valid && slice_memory_ready)begin
                if(slice_memory_write)begin
                    if(!byte_offset[0])begin write_low<=stored_byte;write_low_valid<=1;end
                    else begin
                        write_buffer<={stored_byte,write_low};write_buffer_full<=1;write_low_valid<=0;
                        write_buffer_offset<=word_offset;
                    end
                end else begin
                    if(capture)restore_image[image_shift +: 8]<=read_byte;
                    if(byte_offset[0])read_buffer_valid<=0;
                end
            end
            if(in_flight && read_request && read_buffer_valid && !read_hit)protocol_fault<=1;
            // Operand words through 00FAh, serviced by the CPU on PEREQ.
            if(peack_fall && pereq)peack_seen<=1;
            if(write_event && write_port==PORT_DATA)begin
                peack_seen<=0;
                if(want_word)begin read_buffer<=write_word;read_buffer_valid<=1;read_buffer_offset<=word_offset;end
                else protocol_fault<=1;
            end
            if(read_event && data_port)begin
                peack_seen<=0;
                if(status_ax_valid)status_ax_valid<=0;
                else if(write_buffer_full)write_buffer_full<=0;
                else protocol_fault<=1;
            end
            // PEREQ drops at PEACK# for every word (210920-008 p. 3-120 requires it
            // for the last one); it rises again only when the next word can move.
            pereq<=(want_word || write_buffer_full) && !status_ax_valid &&
                !(peack_seen || (peack_fall && pereq)) && !(write_event && write_port==PORT_DATA) && !(read_event && data_port);
        end
    end
    // Bits 7..3 of the command word repeat 11011b of the ESC opcode; ignored.
    wire unused_front=^{command_memory,write_buffer_offset,data_port,command_word[7:3]};
endmodule
