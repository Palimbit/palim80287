// SPDX-License-Identifier: GPL-3.0-or-later
// Bus-level 80286 stand-in for palim80287. It plays a script: memory words,
// ESC instructions sent through I/O ports 00F8h/00FAh/00FCh, operand words
// moved on PEREQ/PEACK# through 00FAh, and checks of memory, status and pins.
// The ESC writes follow the 80286 sequence captured without an 80287 (palim286
// spec/bus.md): {ModRM, opcode} to 00F8h, then IP and CS and, for a memory
// operand, offset and segment value to 00FCh. Operand transfers, FNSTSW AX
// and the status read of 00F8h are project assumptions
// (docs/palim80287-stage2-20261218.md).
`timescale 1ns/1ps
module palim80287_tb;
    reg clk=0,reset=1;
    always #10 clk=!clk;
    reg nps1_n=1,nps2=0,cmd0=0,cmd1=0,nprd_n=1,npwr_n=1,peack_n=1;
    reg [15:0] bus_out=0;
    wire [15:0] data_out;
    wire data_oe,pereq,busy_n,error_n,protected_mode,protocol_fault,memory_faulted;
    wire [2:0] stack_top;
    wire [15:0] tag_word,control_word,status_word;
    wire [19:0] instruction_address,operand_address;
    wire [10:0] instruction_opcode;
    wire [15:0] pm_ip,pm_cs,pm_off,pm_sel;
    palim80287 #(
        .EXPERIMENTAL_F2XM1(1'b1),.EXPERIMENTAL_FPTAN(1'b1),.EXPERIMENTAL_LOGARITHM(1'b1),
        .EXPERIMENTAL_FPATAN_TINY(1'b1),.EXPERIMENTAL_FPATAN_PC64_GENERAL(1'b1),.EXPERIMENTAL_FPATAN_PC64_VECTORING(1'b1),
        .EXPERIMENTAL_FPATAN_NO_ROTATION(1'b1),.EXPERIMENTAL_FPATAN_ZERO_Y(1'b1),.EXPERIMENTAL_FPATAN_SIGNED(1'b1),
        .EXPERIMENTAL_FPATAN_RAW_SPECIAL(1'b1),.EXPERIMENTAL_FPATAN_SUB33(1'b1),.EXPERIMENTAL_FPATAN_PC64_GAP33(1'b1),
        .EXPERIMENTAL_FBSTP_FRACTIONAL(1'b1),.EXPERIMENTAL_ROUND_C1(1'b1)) dut(
        .clk(clk),.step_enable(1'b1),.reset(reset),.ckm(1'b1),
        .nps1_n(nps1_n),.nps2(nps2),.cmd0(cmd0),.cmd1(cmd1),.nprd_n(nprd_n),.npwr_n(npwr_n),.peack_n(peack_n),
        .data_in(bus_out),.data_out(data_out),.data_oe(data_oe),.pereq(pereq),.busy_n(busy_n),.error_n(error_n),
        .protected_mode(protected_mode),.protocol_fault(protocol_fault),.memory_faulted(memory_faulted),
        .stack_top(stack_top),.tag_word(tag_word),.control_word(control_word),.status_word(status_word),
        .instruction_address(instruction_address),.operand_address(operand_address),.instruction_opcode(instruction_opcode),
        .pm_instruction_offset(pm_ip),.pm_instruction_selector(pm_cs),.pm_operand_offset(pm_off),.pm_operand_selector(pm_sel));
    reg [7:0] memory [0:(1<<20)-1];
    integer checks=0,transfers=0,busy_seen=0;
    // Processor extension data channel of the stand-in CPU.
    reg channel_on=0,channel_store=0;
    reg [19:0] channel_pointer=0;
    // Service latency before PEACK# (a busy 80286 bus) and an optional limit
    // on the words of the next memory operand (exception 9: the 80286 stops
    // the channel after a segment overrun, 210498-005 section 9.6.3).
    integer service_delay=0,channel_limit=-1,pending_limit=-1;
    task automatic fail(input [8*96-1:0] text);
        begin $display("FATAL %0s at %0t",text,$time);$fatal(1);end
    endtask
    task automatic tick;begin @(posedge clk);#1;end endtask
    task automatic io_write(input [1:0] port,input [15:0] word);
        begin
            {cmd1,cmd0}=port;nps1_n=0;nps2=1;bus_out=word;tick;
            npwr_n=0;repeat(4)tick;npwr_n=1;tick;
            nps1_n=1;nps2=0;repeat(2)tick;
        end
    endtask
    task automatic io_read(input [1:0] port,output [15:0] word);
        begin
            {cmd1,cmd0}=port;nps1_n=0;nps2=1;tick;
            nprd_n=0;repeat(3)tick;
            if(!data_oe)fail("data bus not driven on NPRD#");
            word=data_out;tick;nprd_n=1;tick;
            nps1_n=1;nps2=0;repeat(2)tick;
        end
    endtask
    // One operand word per PEREQ, PEACK# first (210920-008 TKLCL, p. 3-135).
    task automatic service;
        reg [15:0] word;
        begin
            if(channel_on && pereq && channel_limit!=0)begin
                repeat(service_delay)tick;
                if(channel_limit>0)channel_limit=channel_limit-1;
                peack_n=0;repeat(2)tick;
                // 210920-008 TKLML (p. 3-136) bounds this for the last word; the
                // front end drops PEREQ at every PEACK#, well inside 100 ns.
                if(pereq)fail("PEREQ still active two cycles after PEACK#");
                if(channel_store)begin
                    io_read(2'd1,word);
                    memory[channel_pointer]=word[7:0];memory[channel_pointer+20'd1]=word[15:8];
                end else io_write(2'd1,{memory[channel_pointer+20'd1],memory[channel_pointer]});
                peack_n=1;channel_pointer=channel_pointer+20'd2;transfers=transfers+1;repeat(2)tick;
            end else tick;
        end
    endtask
    task automatic quiesce;
        integer stable,limit;
        begin
            stable=0;limit=0;
            while(stable<16)begin
                if(channel_limit==0)fail("quiesce with the data channel stopped");
                service;limit=limit+1;
                if(limit>2000000)fail("coprocessor never became idle");
                stable=(busy_n && !pereq) ? stable+1 : 0;
            end
        end
    endtask
    function automatic store_form(input [7:0] esc,input [2:0] group);
        case(esc)
            8'hd9:store_form=group==2 || group==3 || group==6 || group==7;
            8'hdb:store_form=group==2 || group==3 || group==7;
            8'hdd:store_form=group==2 || group==3 || group==6 || group==7;
            8'hdf:store_form=group==2 || group==3 || group==6 || group==7;
            default:store_form=0;
        endcase
    endfunction
    task automatic escape(input [7:0] esc,input [7:0] modrm,input [15:0] cs,input [15:0] ip,
            input [15:0] sel,input [15:0] off,input integer wait_busy);
        begin
            if(wait_busy)quiesce;
            if(modrm[7:6]!=2'b11)begin
                channel_on=1;channel_store=store_form(esc,modrm[5:3]);channel_pointer={sel,4'd0}+{4'd0,off};
                channel_limit=pending_limit;pending_limit=-1;
            end
            io_write(2'd0,{modrm,esc});
            io_write(2'd2,ip);io_write(2'd2,cs);
            if(modrm[7:6]!=2'b11)begin io_write(2'd2,off);io_write(2'd2,sel);end
        end
    endtask
    // ERROR# must lead the end of BUSY# (210920-008 TILBH, p. 3-136).
    reg busy_q=1;
    integer error_low=0;
    always @(posedge clk)begin
        busy_q<=busy_n;
        error_low<=error_n ? 0 : error_low+1;
        if(!busy_n)busy_seen<=busy_seen+1;
        if(!reset && busy_n && !busy_q && !error_n && error_low<4)begin
            $display("FATAL BUSY# released %0d cycles after ERROR#",error_low);$fatal(1);
        end
        // 210760-002 p. 6-6: data channel requests occur only while BUSY# is
        // active; WAIT after a store relies on it (210920-008 p. 3-127).
        if(!reset && pereq && busy_n)begin $display("FATAL PEREQ while BUSY# is inactive");$fatal(1);end
        if(!reset && protocol_fault)begin $display("FATAL front-end protocol fault");$fatal(1);end
        if(!reset && memory_faulted)begin $display("FATAL slice memory fault");$fatal(1);end
    end
    integer fd,code,line;
    reg [8*8-1:0] op;
    reg [31:0] a,b,c,d,e,f,g;
    reg [15:0] word;
    reg [8*256-1:0] script,comment;
    initial begin
        if(!$value$plusargs("script=%s",script))fail("no script");
        fd=$fopen(script,"r");if(fd==0)fail("script not found");
        repeat(8)tick;reset=0;repeat(4)tick;
        line=0;
        while(!$feof(fd))begin
            code=$fscanf(fd,"%s",op);
            if(code!=1)begin end
            else begin
                line=line+1;
                case(op)
                    "#":begin code=$fgets(comment,fd);$display("STEP%0s",comment[8*255-1:0]);line=line-1;end
                    "R":begin reset=1;channel_on=0;repeat(8)tick;reset=0;repeat(4)tick;end
                    "M":begin code=$fscanf(fd,"%h %h",a,b);memory[a[19:0]]=b[7:0];memory[a[19:0]+20'd1]=b[15:8];end
                    "E":begin
                        code=$fscanf(fd,"%h %h %h %h %h %h %d",a,b,c,d,e,f,g);
                        escape(a[7:0],b[7:0],c[15:0],d[15:0],e[15:0],f[15:0],g);
                    end
                    "W":quiesce;
                    "T":begin code=$fscanf(fd,"%d",a);repeat(a)service;end
                    "D":begin code=$fscanf(fd,"%d",a);service_delay=a;end
                    "L":begin code=$fscanf(fd,"%d",a);pending_limit=a;end
                    // The exception 9 handler has run: the stopped channel is abandoned.
                    "K":begin channel_on=0;channel_limit=-1;end
                    "C":begin
                        code=$fscanf(fd,"%h %h",a,b);word={memory[a[19:0]+20'd1],memory[a[19:0]]};
                        if(word!==b[15:0])begin $display("FATAL line %0d memory %05h = %04h, expected %04h",line,a,word,b[15:0]);$fatal(1);end
                        checks=checks+1;
                    end
                    "S":begin
                        code=$fscanf(fd,"%h %h",a,b);io_read(2'd0,word);
                        if((word&b[15:0])!==(a[15:0]&b[15:0]))begin $display("FATAL line %0d status port %04h, expected %04h mask %04h",line,word,a[15:0],b[15:0]);$fatal(1);end
                        checks=checks+1;
                    end
                    "A":begin
                        // FNSTSW AX: command, then one 00FAh read without PEREQ.
                        code=$fscanf(fd,"%h %h",a,b);
                        io_write(2'd0,16'he0df);io_write(2'd2,16'h0);io_write(2'd2,16'h0);
                        if(pereq)fail("PEREQ raised for FNSTSW AX");
                        io_read(2'd1,word);
                        if((word&b[15:0])!==(a[15:0]&b[15:0]))begin $display("FATAL line %0d FNSTSW AX %04h, expected %04h mask %04h",line,word,a[15:0],b[15:0]);$fatal(1);end
                        $display("INFO line %0d FNSTSW AX = %04h",line,word);
                        checks=checks+1;
                    end
                    "P":begin
                        code=$fscanf(fd,"%s %h",op,a);
                        word=op=="e" ? {15'd0,error_n} : op=="b" ? {15'd0,busy_n} : op=="m" ? {15'd0,protected_mode} :
                            op=="r" ? {15'd0,pereq} : 16'hffff;
                        if(word!==a[15:0])begin $display("FATAL line %0d pin %0s = %0d, expected %0d",line,op,word,a);$fatal(1);end
                        checks=checks+1;
                    end
                    default:fail("unknown script operation");
                endcase
            end
        end
        quiesce;
        $display("PASS palim80287: %0d checks, %0d operand words, %0d busy cycles",checks,transfers,busy_seen);
        $finish;
    end
endmodule
