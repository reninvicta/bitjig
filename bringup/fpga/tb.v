`timescale 1ns/1ps
module hram(input CK,CKN,nCS,nRST,inout RWDS,inout [7:0] DQ);  // behavioural HyperRAM, 6 or 7 clock fixed double latency
  parameter FAULT=0; reg [15:0] mem[0:4095]; reg [15:0] cr=16'h8F2F; reg [47:0] ca; integer e,ds; reg [22:0] a; reg [7:0] h; reg oe,ro,rv; reg [7:0] q; wire [3:0] L=(cr[7:4]==1)?6:(cr[7:4]==2)?7:5;
  assign #5 DQ=oe?q:8'bz; assign #5 RWDS=ro?rv:1'bz; initial begin oe=0;ro=0;rv=0;e=0; end
  always @(negedge nRST) cr<=16'h8F2F;
  always @(negedge nCS) begin e=0; ro<=1; rv<=1; oe<=0; end always @(posedge nCS) begin oe<=0; ro<=0; end
  integer first; reg [15:0] w;
  always @(CK) if(!nCS&&nRST&&($time>0)) begin
    if(e<6) begin ca={ca[39:0],DQ}; end e=e+1;
    if(e==6) begin a={ca[35:16],ca[2:0]}; first=(ca[46]&&!ca[47])?6:(4+4*L); if(ca[47]) rv<=0; else ro<=0; end
    else if(e>6&&ca[47]) begin if(e>first) begin oe<=1; ds=e-first-1; w=ca[46]?(ca[24]?cr:16'h0C86):mem[a[11:0]]; if(FAULT&&a[11:0]==100) w=w^4; q<=ds[0]?w[7:0]:w[15:8]; rv<=~ds[0]; if(ds[0]) a=a+1; end end
    else if(e>first&&!ca[47]) begin ds=e-first-1; if(!ds[0]) h=DQ; else begin if(!ca[46]&&RWDS!==0) $display("RWDS mask not low"); if(ca[46]) cr={h,DQ}; else mem[a[11:0]]={h,DQ}; a=a+1; end end end
endmodule
module phy(output reg clk,output reg dir,output reg nxt,input stp,nrst,inout [7:0] d); reg [7:0] q; reg [7:0] r[0:3]; assign d=dir?q:8'bz; reg [1:0] a; integer s=0;
  initial begin clk=0;dir=1;nxt=0; r[0]=8'h24;r[1]=8'h04;r[2]=8'h07;r[3]=8'h00; end always #8.333 clk=~clk;
  always @(posedge clk) #2 if(!nrst) begin dir<=1; nxt<=0; s=0; q<=0; end else case(s) 0: begin dir<=0; nxt<=0; if(!dir&&d[7:6]==3) begin a=d[1:0]; nxt<=1; s=1; end end 1: begin nxt<=0; s=2; end 2: begin dir<=1; s=3; end 3: begin q<=r[a]; s=4; end 4: begin dir<=0; s=0; end endcase
endmodule
module tb; parameter FAULT=0; reg c25=0; always #20 c25=~c25; reg sck=0,ncs=1,mosi=0; wire miso; wire [7:0] ad,bd; tri [7:0] ai,bi; tri1 as,ac,bs,bc; tri0 [55:0] X; wire ae,asw,ar,be,bsw,br; wire hc,hn,hs,hr; tri0 rw; wire [7:0] dq; wire uc,ud,un,us,ur; wire [7:0] u; wire irq,c0,c1,to; wire [3:0] pt; wire fc,f0,f2,f3;
  bringup #(.MS(1000),.HR_BURSTS(64),.WD_MS(400)) dut(c25,sck,ncs,mosi,1'b1,1'b0,1'b1,miso,irq,ae,asw,ar,be,bsw,br,1'b1,1'b0,ac,as,bc,bs,ad,bd,ai,bi,X,c0,c1,to,pt,1'b1,uc,ud,un,us,ur,u,hc,hn,hs,hr,rw,dq,fc,f0,1'b1,f2,f3);
  hram #(.FAULT(FAULT)) h(hc,hn,hs,hr,rw,dq); phy p(uc,ud,un,us,ur,u);
  genvar g; generate for(g=0;g<8;g=g+1) begin pulldown(ai[g]); pulldown(bi[g]); assign ai[g]=(!ad[g]&&bd[g])?dut.pout[8+g]:1'bz; end endgenerate // ribbon cable B to A
  integer fails=0; reg [15:0] v; task bit8(input [7:0] o,output [7:0] i); integer k; for(k=7;k>=0;k=k-1) begin mosi=o[k]; #50 sck=1; i[k]=miso; #50 sck=0; end endtask
  reg [7:0] x,y; task w(input [6:0] a,input [15:0] d); begin ncs=0; #100; bit8({1'b1,a},x); bit8(d[15:8],x); bit8(d[7:0],x); #50 ncs=1; #200; end endtask
  task r(input [6:0] a,output [15:0] d); begin ncs=0; #100; bit8({1'b0,a},x); bit8(0,x); bit8(0,x); bit8(0,y); d={x,y}; #50 ncs=1; #200; end endtask
  task chk(input [255:0] n,input [15:0] got,want); if(got!==want) begin fails=fails+1; $display("FAIL %0s got %h want %h",n,got,want); end else $display("ok   %0s %h",n,got); endtask
  // contention: FPGA and level shifter must never drive the same net
  always @(posedge dut.clk) if(|(dut.poe&~{bd,ad})) begin fails=fails+1; $display("FAIL contention"); end
  initial begin #5000; if(ae!==0||asw!==0||be!==0||bsw!==0||ad!==0||bd!==0||pt!==0||ur!==0) begin fails=fails+1; $display("FAIL not safe at start"); end
    r(0,v); chk("id",v,16'hB17A); w(2,16'hA5C3); r(2,v); chk("scratch",v,16'hA5C3); r(7'h55,v); chk("bad address",v,16'hDEAD); r(7,v); chk("status",v&16'h1F,16'h0D); r(14,v); chk("mcu pins",v&15,4'b1010);
    w(9,16'hFF00); w(10,16'h5A00); #1000; r(11,v); chk("B to A loop",v,16'h5A5A); w(9,16'h0000); #1000; r(11,v); chk("released",v,0);
    w(8,1); r(8,v); chk("scl low",v&15,4'b1110); w(8,0); r(8,v); chk("scl high",v&15,15);
    w(12,16'h8000|64|37); r(18,v); chk("x37",v,16'h0020); r(16,v); chk("x0-15",v,0); w(12,0);
    w(5,1); #60000; r(7'h25,v); chk("usb vendor",v,16'h0424); r(7'h26,v); chk("usb product",v,16'h0007); r(3,v); if(v<595||v>605) begin fails=fails+1; $display("FAIL ulpi clk %0d",v); end else $display("ok   ulpi clock %0d",v);
    w(7'h20,1); #100000; r(7'h20,v); chk("hr busy",v,2); while(v!=1) begin #100000 r(7'h20,v); end r(7'h23,v); chk("hr id",v,16'h0C86); r(7'h24,v); chk("hr config",v,16'h8F1F); r(7'h22,v); chk("hr errors",v,FAULT?1:0);
    w(7'h21,9); w(7'h20,1); v=2; while(v!=1) begin #100000 r(7'h20,v); end r(7'h22,v); $display("     errors with wrong latency: %0d",v); if(v==0) fails=fails+1; w(7'h21,11);
    w(6,3); if(!(ae&&asw)) fails=fails+1; w(9,16'h00FF); #3000000; r(6,v); chk("still on",v,3); #5000000; if(ae||asw||(|ad)) begin fails=fails+1; $display("FAIL watchdog"); end r(6,v); chk("watchdog off",v,0); r(7,v); chk("trip flag",(v>>4)&1,1); w(7,0); r(7,v); chk("flag cleared",(v>>4)&1,0);
    if(fails) $display("*** %0d FAILED",fails); else $display("ALL PASSED"); $finish; end
  initial #400000000 begin $display("TIMEOUT"); $finish; end
endmodule
