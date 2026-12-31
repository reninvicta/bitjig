// bitjig bring-up gateware. Everything is off after configuration.
// SPI slave (mode 0, up to 10 MHz): byte 0 = {write, addr[6:0]}
//   write: cmd, hi, lo        read: cmd, dummy, hi, lo
// Watchdog: if no complete SPI frame arrives for 2 s, port power and all outputs switch off.
`default_nettype none
module bringup #(parameter MS=100000, parameter HR_BURSTS=20'h80000, parameter WD_MS=2000)(
  input wire CLK25,
  input wire MCU_SCK, MCU_nCS, MCU_D0, MCU_D2, MCU_D3, MCU_AUX, inout wire MCU_D1, output wire MCU_IRQ,
  output wire A_EN, A_SW, A_nRESET, B_EN, B_SW, B_nRESET, input wire A_nFAULT, B_nFAULT,
  inout wire A_SCL, A_SDA, B_SCL, B_SDA,
  output wire [7:0] A_DIR, B_DIR, inout wire [7:0] A_IO, B_IO,
  inout wire [55:0] X,
  output wire CLK_OUT0, CLK_OUT1, TRIG_OUT, output wire [3:0] PWR_TRIG, input wire TRIG_IN,
  input wire ULPI_CLK, ULPI_DIR, ULPI_NXT, output wire ULPI_STP, ULPI_nRST, inout wire [7:0] ULPI_D,
  output wire HR_CK_P, HR_CK_N, HR_nCS, HR_nRST, inout wire HR_RWDS, inout wire [7:0] HR_DQ,
  output wire FL_nCS, FL_IO0, input wire FL_IO1, output wire FL_IO2, FL_IO3);

  wire clk, locked;
`ifdef SIM
  reg c=0; always #5 c=~c; assign clk=c; assign locked=1;
`else
  pll100 pll(.clkin(CLK25),.clkout0(clk),.locked(locked));
`endif
  reg [7:0] rc=0; wire rst=!rc[7]; always @(posedge clk or negedge locked) if(!locked) rc<=0; else if(rst) rc<=rc+1;

  // 25 MHz reference timebase straight from the crystal oscillator
  reg [14:0] d25=0; reg [15:0] up_ms=0; localparam D25=MS/4;
  always @(posedge CLK25) if(d25==D25-1) begin d25<=0; up_ms<=up_ms+1; end else d25<=d25+1;
  reg [15:0] up0,up1,up2; always @(posedge clk) begin up0<=up_ms; up1<=up0; if(up0==up1) up2<=up1; end

  // SPI slave
  reg [2:0] sck,ncs; reg [1:0] mo; always @(posedge clk) begin sck<={sck[1:0],MCU_SCK}; ncs<={ncs[1:0],MCU_nCS}; mo<={mo[0],MCU_D0}; end
  wire up=sck[2:1]==2'b01, dn=sck[2:1]==2'b10; reg [5:0] bc; reg [22:0] sh; reg [6:0] ad; reg wr; reg [15:0] so; reg we,re,fr; reg [15:0] wd; wire [15:0] rd;
  always @(posedge clk) begin we<=0; re<=0; fr<=0;
    if(rst||ncs[1]) begin bc<=0; so<=0; end
    else begin
      if(up) begin sh<={sh[21:0],mo[1]}; if(bc!=63) bc<=bc+1; if(bc==0) wr<=mo[1]; if(bc==7) begin ad<={sh[5:0],mo[1]}; re<=!wr; end
        if(bc==23&&wr) begin wd<={sh[14:0],mo[1]}; we<=1; fr<=1; end if(bc==31&&!wr) fr<=1; end
      if(dn) begin if(bc==16&&!wr) so<=rd; else so<={so[14:0],1'b0}; end
    end end
  assign MCU_D1 = MCU_nCS ? 1'bz : so[15];

  // registers
  reg [15:0] scratch,pout,pdir,xdrv,wdg; reg [5:0] pw; reg [3:0] i2c; reg [8:0] aux; reg irq,unrst; reg [2:0] fl; reg [7:0] lat; reg hgo; reg tripped;
  reg [16:0] msc; wire ms=msc==MS-1; always @(posedge clk) msc<=(rst||ms)?0:msc+1;
  always @(posedge clk) begin hgo<=0;
    if(rst) begin scratch<=0; lat<=11; tripped<=0; end
    if(fr) wdg<=0; else if(ms&&wdg<WD_MS) wdg<=wdg+1;
    if(rst||wdg>=WD_MS) begin if(!rst&&(|pw|||pdir|||aux||xdrv[15])) tripped<=1; pw<=0; pdir<=0; pout<=0; xdrv<=0; aux<=0; i2c<=0; irq<=0; unrst<=0; fl<=3'b100; if(rst) wdg<=0; end
    else if(we) case(ad)
      7'h02: scratch<=wd; 7'h05: unrst<=wd[0]; 7'h06: pw<=wd[5:0]; 7'h07: tripped<=0; 7'h08: i2c<=wd[3:0]; 7'h09: pdir<=wd; 7'h0A: pout<=wd;
      7'h0C: xdrv<=wd; 7'h0D: aux<=wd[8:0]; 7'h0E: irq<=wd[0]; 7'h20: hgo<=1; 7'h21: lat<=wd[7:0]; 7'h28: fl<=wd[2:0]; endcase end
  assign {B_nRESET,A_nRESET,B_SW,B_EN,A_SW,A_EN}=pw; assign MCU_IRQ=irq; assign ULPI_nRST=unrst;
  assign A_SCL=i2c[0]?1'b0:1'bz; assign A_SDA=i2c[1]?1'b0:1'bz; assign B_SCL=i2c[2]?1'b0:1'bz; assign B_SDA=i2c[3]?1'b0:1'bz;

  // port pins: the level shifter turns round before the FPGA drives, and after it lets go
  reg [15:0] dp0,dp1; reg [2:0] dt; always @(posedge clk) if(rst) begin dp0<=0; dp1<=0; dt<=0; end else begin dp0<=pdir; if(dp0==dp1) dt<=0; else begin dt<=dt+1; if(&dt) dp1<=dp0; end end
  wire [15:0] poe=dp0&dp1, pd=dp0|dp1; assign {B_DIR,A_DIR}=pd; reg [15:0] pin0,pin; wire [15:0] pio={B_IO,A_IO}; always @(posedge clk) begin pin0<=pio; pin<=pin0; end
  genvar g; generate for(g=0;g<8;g=g+1) begin:p assign A_IO[g]=poe[g]?pout[g]:1'bz; assign B_IO[g]=poe[8+g]?pout[8+g]:1'bz; end
  // expansion pins: drive at most one, read all. xdrv = {enable, 8'b0, value, index[5:0]}
  for(g=0;g<56;g=g+1) begin:x assign X[g]=(xdrv[15]&&xdrv[5:0]==g)?xdrv[6]:1'bz; end endgenerate
  reg [55:0] xi0,xi; always @(posedge clk) begin xi0<=X; xi<=xi0; end
  // aux connector: aux = {clk enable, 0, 0, trig_out, pwr_trig, ...}
  reg [6:0] cd; always @(posedge clk) cd<=(cd==99)?0:cd+1; reg ck1; always @(posedge clk) if(cd==0||cd==50) ck1<=(cd==0);
  assign CLK_OUT0=aux[8]?ck1:aux[0]; assign CLK_OUT1=aux[8]?~ck1:aux[1]; assign TRIG_OUT=aux[2]; assign PWR_TRIG=aux[7:4];
  // configuration flash, bit-banged: fl = {ncs, clk, mosi}
  assign FL_nCS=fl[2]; assign FL_IO0=fl[0]; assign FL_IO2=1; assign FL_IO3=1;
`ifndef SIM
  USRMCLK um(.USRMCLKI(fl[1]),.USRMCLKTS(1'b0));
`endif

  // ULPI: clock frequency in kHz and the PHY's vendor and product IDs
  reg [23:0] uc=0; always @(posedge ULPI_CLK) uc<=uc+1; wire [23:0] ug=uc^(uc>>1); reg [23:0] u0,u1,ul; wire [23:0] ub; reg [15:0] ukhz; reg [23:0] ubq,ud;
  generate for(g=0;g<24;g=g+1) begin:gb assign ub[g]=^(u1>>g); end endgenerate
  reg [23:0] ugr=0; always @(posedge ULPI_CLK) ugr<=ug;
  always @(posedge clk) begin u0<=ugr; u1<=u0; ubq<=ub; ud<=ubq-ul; if(ms) begin ul<=ubq; ukhz<=(|ud[23:16])?16'hFFFF:ud[15:0]; end end
  wire [31:0] uid; wire uok; ulpi_id ui(.clk(ULPI_CLK),.run(unrst),.dir(ULPI_DIR),.nxt(ULPI_NXT),.stp(ULPI_STP),.d(ULPI_D),.id(uid),.ok(uok));

  // HyperRAM
  wire hdone,hbusy; wire [15:0] hid,hcr; wire [22:0] herr; hyper #(.BURSTS(HR_BURSTS)) hr(.clk(clk),.rst(rst),.go(hgo),.lat(lat),.busy(hbusy),.done(hdone),.id(hid),.cr(hcr),.err(herr),
    .CKP(HR_CK_P),.CKN(HR_CK_N),.nCS(HR_nCS),.nRST(HR_nRST),.RWDS(HR_RWDS),.DQ(HR_DQ));

  reg [1:0] af,bf,ti; reg [2:0] m0,m1; reg [3:0] is0,is1; reg fm; always @(posedge clk) begin af<={af[0],A_nFAULT}; bf<={bf[0],B_nFAULT}; ti<={ti[0],TRIG_IN}; m0<={MCU_AUX,MCU_D3,MCU_D2}; m1<=m0; is0<={B_SDA,B_SCL,A_SDA,A_SCL}; is1<=is0; fm<=FL_IO1; end
  reg [15:0] r; assign rd=r;
  always @(posedge clk) case(ad)
    7'h00: r<=16'hB17A; 7'h01: r<=16'h0001; 7'h02: r<=scratch; 7'h03: r<=ukhz; 7'h04: r<=up2; 7'h05: r<=unrst; 7'h06: r<=pw;
    7'h07: r<={8'b0,uok,hbusy,hdone,tripped,ti[1],locked,bf[1],af[1]}; 7'h08: r<=is1; 7'h09: r<=pdir; 7'h0A: r<=pout; 7'h0B: r<=pin; 7'h0C: r<=xdrv; 7'h0D: r<=aux; 7'h0E: r<={12'b0,m1,irq};
    7'h10: r<=xi[15:0]; 7'h11: r<=xi[31:16]; 7'h12: r<=xi[47:32]; 7'h13: r<=xi[55:48];
    7'h20: r<={hbusy,hdone}; 7'h21: r<=lat; 7'h22: r<=(|herr[22:16])?16'hFFFF:herr[15:0]; 7'h23: r<=hid; 7'h24: r<=hcr; 7'h25: r<=uid[15:0]; 7'h26: r<=uid[31:16]; 7'h28: r<=fm; default: r<=16'hDEAD; endcase
endmodule

module ulpi_id(input wire clk,run,dir,nxt,output reg stp,inout wire [7:0] d,output reg [31:0] id,output reg ok);
  // reads registers 0..3 (vendor low, vendor high, product low, product high)
  reg [1:0] rs=0; reg [15:0] w=0; reg [2:0] s=0; reg [1:0] a=0; reg [7:0] o=0; reg oe=0, dq=0; reg [9:0] to=0; assign d=(oe&&!dir)?o:8'bz;
  always @(posedge clk) begin rs<={rs[0],run}; dq<=dir; stp<=0;
    if(!rs[1]) begin w<=0; s<=0; a<=0; ok<=0; oe<=0; o<=0; id<=0; end
    else if(w!=16'h3FF) begin w<=w+1; oe<=1; o<=0; end   // the PHY needs time after reset
    else begin to<=to+1; case(s)
      0: if(!dir&&!dq&&!ok) begin o<={6'b110000,a}; oe<=1; s<=1; to<=0; end
      1: if(dir) s<=0; else if(nxt) begin o<=0; s<=2; end else if(&to) s<=0;
      2: begin o<=0; if(dir&&!nxt) s<=3; else if(dir) s<=4; else if(&to) s<=0; end   // turnaround
      3: begin id<={d,id[31:8]}; s<=4; if(a==3) ok<=1; a<=a+1; end
      4: if(!dir) s<=0;
      default: s<=0; endcase end end
endmodule

module hyper #(parameter BURSTS=20'h80000)(input wire clk,rst,go,input wire [7:0] lat,output reg busy,done,output reg [15:0] id,cr,output reg [22:0] err,
  output reg CKP,CKN,nCS,nRST,inout wire RWDS,inout wire [7:0] DQ);
  // 25 MHz clock from a 100 MHz fabric clock: data changes 10 ns before each clock edge
  localparam W=8; reg [7:0] dqo; reg dqoe,rwoe; assign DQ=dqoe?dqo:8'bz; assign RWDS=rwoe?1'b0:1'bz;
  reg [7:0] di0,di; reg ri0,ri,ri1,seen; always @(posedge clk) begin di0<=DQ; di<=di0; ri0<=RWDS; ri<=ri0; ri1<=ri; end
  reg [2:0] st; reg [15:0] t; reg [2:0] op; reg [19:0] b; reg [47:0] ca; reg [1:0] ph; reg [6:0] e; reg [4:0] n; reg [7:0] hi; reg took;
  localparam IDLE=0,RST=1,GAP=2,RUN=3,END=4;
  function [15:0] pat(input [22:0] a); pat={a[7:0]^a[15:8],a[7:0]}^{9'h155,a[22:16]}^16'h3C00; endfunction
  wire wrt=op==1||op==3; wire regw=op==1; wire [22:0] ad={b,3'b0}; wire [22:0] wa=ad+n[4:1]; reg [15:0] pw; always @(posedge clk) pw<=pat(wa); reg bad; reg cmp;
  wire [6:0] first = regw?6:(6+{lat[5:0],1'b0}); // half clocks before write data
  always @(posedge clk) begin
    if(rst) begin st<=IDLE; busy<=0; done<=0; nCS<=1; nRST<=0; CKP<=0; CKN<=1; dqoe<=0; rwoe<=0; id<=0; cr<=0; err<=0; end
    else begin cmp<=0; if(cmp&&bad&&!(&err)) err<=err+1;
     case(st)
      IDLE: if(go) begin st<=RST; busy<=1; done<=0; err<=0; t<=0; nRST<=0; id<=0; cr<=0; end
      RST: begin t<=t+1; if(t==100) nRST<=1; if(t==20000) begin st<=GAP; t<=0; op<=0; b<=0; end end
      GAP: begin nCS<=1; CKP<=0; CKN<=1; dqoe<=0; rwoe<=0; t<=t+1; if(t==10) begin st<=RUN; ph<=0; e<=0; n<=0; took<=0; seen<=0; t<=0;
          case(op) 0: ca<=48'hE00000000000; 1: ca<=48'h600001000000; 2: ca<=48'hE00001000000; 3: ca<={3'b001,9'b0,b,13'b0,3'b0}; default: ca<={3'b101,9'b0,b,13'b0,3'b0}; endcase end end
      RUN: begin ph<=ph+1; nCS<=0; t<=t+1;
        // ph[0]==0: change data; ph[0]==1: clock edge
        if(!ph[0]) begin
          if(e<6) begin dqoe<=1; dqo<=ca[47:40]; ca<={ca[39:0],8'b0}; end
          else if(wrt&&e>=first) begin dqoe<=1; dqo<=regw?(e[0]?8'h1F:8'h8F):(n[0]?pw[7:0]:pw[15:8]); n<=n+1; end
          else dqoe<=0;
          if(wrt&&!regw&&e>=8) rwoe<=1;
          if(wrt&&e==first+(regw?2:2*W)) begin st<=END; dqoe<=0; end end
        else if(!(wrt&&st!=RUN)) begin CKP<=~CKP; CKN<=CKP; if(e!=127) e<=e+1; end
        // read: take data one sample after each strobe edge
        if(!wrt&&e>8) begin took<=(ri!=ri1)&&(seen||ri); if(ri&&!ri1) seen<=1;   // the first byte comes with a rising strobe
          if(took) begin n<=n+1; if(!n[0]) hi<=di; else begin if(op==0) id<={hi,di}; else if(op==2) cr<={hi,di}; else begin bad<=({hi,di}!=pw); cmp<=1; end end
            if(n==((op==4)?2*W-1:1)) st<=END; end
          if(t==380) begin st<=END; if(op==4) err<=(err>23'h7FFFF0)?23'h7FFFFF:err+1; end end end
      END: begin nCS<=1; CKP<=0; CKN<=1; dqoe<=0; rwoe<=0; t<=0; st<=GAP;
        if(op<3) op<=op+1; else if(b==BURSTS-1) begin b<=0; if(op==3) op<=4; else begin st<=IDLE; busy<=0; done<=1; end end else b<=b+1; end
      default: st<=IDLE; endcase end end
endmodule
