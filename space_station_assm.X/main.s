PROCESSOR 16F877
#include <xc.inc>

; =====================================================================
;  Crystal on the breadboard: 4 or 20 (MHz)  <-- change only this line
; =====================================================================
#define XTAL_MHZ 20

; =====================================================================
;  LCD backpack: 1 = real HW-61 board (0x27), 0 = PICSimLab (0x20)
; =====================================================================
#define LCD_REAL 1

#if XTAL_MHZ == 20
CONFIG FOSC = HS
#else
CONFIG FOSC = XT
#endif
CONFIG WDTE = OFF
CONFIG PWRTE = ON
; If this line gives an error on your chip, use:  CONFIG BODEN = ON
CONFIG BOREN = ON
CONFIG LVP = OFF
CONFIG CPD = OFF
CONFIG WRT = OFF
CONFIG CP = OFF

; ---------- values that depend on the crystal ----------
#if XTAL_MHZ == 20
SPBRG_VAL  EQU 129          ; 9600 baud, BRGH=1
I2C_BRG    EQU 49           ; I2C 100 kHz
ADC_CLK    EQU 10000001B    ; ADC clock Fosc/32, channel AN0, ADC on
ACQ_LOOPS  EQU 35           ; ADC acquisition delay
T0_DIV     EQU 5            ; Timer0 overflow divider -> same ~65 ms tick
MS_REPS    EQU 5            ; 1 ms delay repeats
#else
SPBRG_VAL  EQU 25
I2C_BRG    EQU 9
ADC_CLK    EQU 01000001B    ; ADC clock Fosc/8, channel AN0, ADC on
ACQ_LOOPS  EQU 7
T0_DIV     EQU 1
MS_REPS    EQU 1
#endif

; ---------- bit numbers ----------
C_B      EQU 0
Z_B      EQU 2
GO_B     EQU 2
T0IF_B   EQU 2
INTF_B   EQU 1
INTE_B   EQU 4
OERR_B   EQU 1
CREN_B   EQU 4
TXIF_B   EQU 4
RCIF_B   EQU 5
SEN_B    EQU 0              ; SSPCON2: start condition
PEN_B    EQU 2              ; SSPCON2: stop condition
RW_B     EQU 2              ; SSPSTAT: transmit in progress

; ---------- FLAGS bits ----------
; bit0 = button (RB0) latch, bit1 = alarm, bit2 = manual fan
; bit3-4 = state (00 Normal, 01 Warning, 10 Emergency)
; bit5 = buzzer muted (RB1)

; ---------- pins ----------
; RA0 = O2 potentiometer      RB0 = alarm button (INT)
; RB1 = silence/unlock button RC2 = PWM LED (+220 ohm)
; RD0 = red LED               RD3 = buzzer
; RC3 = SCL, RC4 = SDA (I2C LCD)   RC6/RC7 = UART to PC

; ---------- LCD (PCF8574T backpack) ----------
; PICSimLab PCF8574 (A0-A2 not connected) = 0x20 -> write byte 0x40
; real HW-61 backpack (A0-A2 high)        = 0x27 -> write byte 0x4E
; (PCF8574A backpack would be 0x3F -> write byte 0x7E)
#if LCD_REAL
PCF_WRITE EQU 0x4E
#else
PCF_WRITE EQU 0x40
#endif
; PCF8574 bits: P7..P4 = D7..D4, P3 = backlight, P2 = E, P1 = RW, P0 = RS

; ---------- thresholds (temporary, ADC 0..255) ----------
O2_WARN   EQU 180
O2_EMG    EQU 100
HYS       EQU 10
FAN_NORM  EQU 60
FAN_WARN  EQU 160
DISP_TICKS EQU 5            ; LCD refresh every 5 ticks (~0.3 s)

; ---------- variables ----------
PSECT udata_shr
W_TEMP:       DS 1
STATUS_TEMP:  DS 1
FSR_TEMP:     DS 1
I2C_TMP:      DS 1
LCD_BYTE:     DS 1
LCD_RS:       DS 1
LCD_TMP:      DS 1
I2C_TO:       DS 1
I2C_ERR:      DS 1

PSECT udata_bank0
SEQ:          DS 1
O2:           DS 1
FAN:          DS 1
FLAGS:        DS 1
RX_BYTE:      DS 1
RX_STATE:     DS 1
RX_CMD:       DS 1
RX_VAL:       DS 1
CMD_READY:    DS 1
SEND_FLAG:    DS 1
ADC_DLY:      DS 1
BTN_EVENT:    DS 1
LOCK:         DS 1
STATE:        DS 1
TH:           DS 1
FAN_AUTO:     DS 1
FAN_MAN:      DS 1
T0_CNT:       DS 1
RX_HEAD:      DS 1
RX_TAIL:      DS 1
RXI_TMP:      DS 1
RXI_NEXT:     DS 1
RXBUF:        DS 16
NUM:          DS 1
DIGIT:        DS 1
DISP_CNT:     DS 1
DLY_L:        DS 1
DLY_R:        DS 1
DLY_MS:       DS 1

; ---------- vectors ----------
PSECT resetVec,class=CODE,delta=2
resetVec:
    PAGESEL Main
    GOTO    Main

PSECT intentry,class=CODE,delta=2
    PAGESEL ISR
    GOTO    ISR

PSECT code,class=CODE,delta=2

; ---------- Main ----------
Main:
    CALL  Init
Loop:
    CALL  ParseRX

    ; button event (set by ISR) -> alarm
    BTFSS BTN_EVENT,0
    GOTO  CheckCmd
    CLRF  BTN_EVENT
    MOVLW 00000011B
    IORWF FLAGS,F
    BSF   PORTD,0

CheckCmd:
    ; execute command from PC
    BTFSS CMD_READY,0
    GOTO  CheckSend
    CLRF  CMD_READY
    MOVF  RX_CMD,W
    XORLW 0x02
    BTFSC STATUS,Z_B
    GOTO  DoReset
    MOVF  RX_CMD,W
    XORLW 0x03
    BTFSC STATUS,Z_B
    GOTO  DoAuto
    MOVF  RX_CMD,W
    XORLW 0x01
    BTFSS STATUS,Z_B
    GOTO  CheckSend
    MOVF  RX_VAL,W
    MOVWF FAN_MAN
    BSF   FLAGS,2
    GOTO  CheckSend

DoAuto:
    BCF   FLAGS,2
    GOTO  CheckSend

DoReset:
    BCF   FLAGS,0
    BCF   FLAGS,1

CheckSend:
    BTFSS SEND_FLAG,0
    GOTO  Loop
    CLRF  SEND_FLAG

    ; second button RB1 (active low): mute buzzer + unlock the alarm latch
    BTFSC PORTB,1
    GOTO  NoBtn2
    BSF   FLAGS,5
    BCF   FLAGS,0
    BCF   FLAGS,1
NoBtn2:
    CALL  ReadADC
    CALL  Control
    CALL  SendPacket
    INCF  DISP_CNT,F
    MOVLW DISP_TICKS
    SUBWF DISP_CNT,W
    BTFSS STATUS,C_B
    GOTO  Loop
    CLRF  DISP_CNT
    CALL  ShowStatus
    GOTO  Loop

; ---------- Control logic (O2 only) ----------
Control:
    BTFSC FLAGS,0
    GOTO  SetEmg

    ; --- O2 emergency: O2 < O2_EMG (+HYS if already in Emergency)
    MOVLW O2_EMG
    MOVWF TH
    MOVF  STATE,W
    XORLW 2
    BTFSS STATUS,Z_B
    GOTO  EmgO2
    MOVLW HYS
    ADDWF TH,F

EmgO2:
    MOVF  TH,W
    SUBWF O2,W
    BTFSS STATUS,C_B
    GOTO  SetEmg

    ; --- O2 warning: O2 < O2_WARN (+HYS if not Normal)
    MOVLW O2_WARN
    MOVWF TH
    MOVF  STATE,F
    BTFSC STATUS,Z_B
    GOTO  WarnO2
    MOVLW HYS
    ADDWF TH,F

WarnO2:
    MOVF  TH,W
    SUBWF O2,W
    BTFSS STATUS,C_B
    GOTO  SetWarn

    ; --- Normal
    CLRF  STATE
    MOVLW FAN_NORM
    MOVWF FAN_AUTO
    CLRF  PORTD                 ; red LED off, buzzer off
    BCF   FLAGS,1
    BCF   FLAGS,3
    BCF   FLAGS,4
    BCF   FLAGS,5               ; mute ends when we leave Emergency
    GOTO  Apply

SetWarn:
    MOVLW 1
    MOVWF STATE
    MOVLW FAN_WARN
    MOVWF FAN_AUTO
    CLRF  PORTD                 ; red LED off, buzzer off
    BCF   FLAGS,1
    BSF   FLAGS,3
    BCF   FLAGS,4
    BCF   FLAGS,5
    GOTO  Apply

SetEmg:
    MOVLW 2
    MOVWF STATE
    MOVLW 255
    MOVWF FAN_AUTO
    MOVLW 00000001B             ; red LED (RD0)
    BTFSS FLAGS,5               ; muted?
    IORLW 00001000B             ; no -> buzzer on (RD3)
    MOVWF PORTD
    BSF   FLAGS,1
    BCF   FLAGS,3
    BSF   FLAGS,4

Apply:
    MOVF  FAN_AUTO,W
    MOVWF FAN
    BTFSS FLAGS,2
    GOTO  WriteFan
    MOVF  STATE,W
    XORLW 2
    BTFSC STATUS,Z_B
    GOTO  WriteFan
    MOVF  FAN_MAN,W
    MOVWF FAN

WriteFan:
    MOVF  FAN,W
    MOVWF CCPR1L                ; PWM duty on RC2 (LED)
    RETURN

; ---------- ISR (UART receive + button + Timer0) ----------
ISR:
    MOVWF W_TEMP
    SWAPF STATUS,W
    MOVWF STATUS_TEMP
    MOVF  FSR,W
    MOVWF FSR_TEMP
    BANKSEL BTN_EVENT

    ; --- byte received from the PC -> ring buffer
    BTFSS PIR1,RCIF_B
    GOTO  ISR_Btn
    MOVF  RCREG,W
    MOVWF RXI_TMP
    BTFSS RCSTA,OERR_B
    GOTO  RxPut
    BCF   RCSTA,CREN_B
    BSF   RCSTA,CREN_B

RxPut:
    INCF  RX_HEAD,W
    ANDLW 00001111B
    MOVWF RXI_NEXT
    XORWF RX_TAIL,W
    BTFSC STATUS,Z_B
    GOTO  ISR_Btn
    MOVLW RXBUF
    ADDWF RX_HEAD,W
    MOVWF FSR
    MOVF  RXI_TMP,W
    MOVWF INDF
    MOVF  RXI_NEXT,W
    MOVWF RX_HEAD

ISR_Btn:
    BTFSS INTCON,INTE_B
    GOTO  ISR_T0
    BTFSS INTCON,INTF_B
    GOTO  ISR_T0
    BCF   INTCON,INTF_B
    BCF   INTCON,INTE_B
    MOVLW 3
    MOVWF LOCK
    MOVLW 1
    MOVWF BTN_EVENT

ISR_T0:
    BTFSS INTCON,T0IF_B
    GOTO  ISR_End
    BCF   INTCON,T0IF_B
    DECFSZ T0_CNT,F             ; divide Timer0 overflow (needed for 20 MHz)
    GOTO  ISR_End
    MOVLW T0_DIV
    MOVWF T0_CNT
    BSF   SEND_FLAG,0
    MOVF  LOCK,F
    BTFSC STATUS,Z_B
    GOTO  ISR_End
    DECFSZ LOCK,F
    GOTO  ISR_End
    BCF   INTCON,INTF_B
    BSF   INTCON,INTE_B

ISR_End:
    MOVF  FSR_TEMP,W
    MOVWF FSR
    SWAPF STATUS_TEMP,W
    MOVWF STATUS
    SWAPF W_TEMP,F
    SWAPF W_TEMP,W
    RETFIE

; ---------- ADC (only AN0 = O2) ----------
ReadADC:
    MOVLW ADC_CLK
    MOVWF ADCON0
    CALL  AcqConv
    MOVWF O2
    RETURN

AcqConv:
    MOVLW ACQ_LOOPS
    MOVWF ADC_DLY

AcqWait:
    DECFSZ ADC_DLY,F
    GOTO  AcqWait
    BSF   ADCON0,GO_B

WaitADC:
    BTFSC ADCON0,GO_B
    GOTO  WaitADC
    MOVF  ADRESH,W
    RETURN

; ---------- Transmit (hardware UART to the PC) ----------
SendByte:
    BTFSS PIR1,TXIF_B
    GOTO  SendByte
    MOVWF TXREG
    RETURN

SendPacket:
    MOVLW 0xAA
    CALL  SendByte
    MOVLW 0x55
    CALL  SendByte
    MOVF  SEQ,W
    CALL  SendByte
    MOVF  O2,W
    CALL  SendByte
    MOVF  FAN,W
    CALL  SendByte
    MOVF  FLAGS,W
    CALL  SendByte
    MOVF  SEQ,W
    XORWF O2,W
    XORWF FAN,W
    XORWF FLAGS,W
    CALL  SendByte
    INCF  SEQ,F
    RETURN

; ---------- Delays ----------
; Delay1ms: about 1 ms (4 MHz or 20 MHz, see MS_REPS)
Delay1ms:
    MOVLW MS_REPS
    MOVWF DLY_R

D1a:
    MOVLW 250
    MOVWF DLY_L

D1b:
    NOP
    DECFSZ DLY_L,F
    GOTO  D1b
    DECFSZ DLY_R,F
    GOTO  D1a
    RETURN

; DelayMs: W = number of milliseconds
DelayMs:
    MOVWF DLY_MS

DMs1:
    CALL  Delay1ms
    DECFSZ DLY_MS,F
    GOTO  DMs1
    RETURN

; ---------- Hardware I2C (MSSP, master) ----------
; every routine returns with bank 0 selected

; wait until the MSSP is idle, returns with bank 1 selected
I2cIdle:
    CLRF  I2C_TO
    BANKSEL SSPCON2

I2cIdleW:
    MOVF  SSPCON2,W
    ANDLW 00011111B
    BTFSS STATUS,Z_B
    GOTO  I2cIdleT
    BTFSS SSPSTAT,RW_B
    RETURN

I2cIdleT:
    DECFSZ I2C_TO,F
    GOTO  I2cIdleW
    BSF   I2C_ERR,0             ; bus stuck: give up on the LCD, keep running
    RETURN

I2cStart:
    CALL  I2cIdle
    BSF   SSPCON2,SEN_B
    BANKSEL PORTA
    RETURN

I2cStop:
    CALL  I2cIdle
    BSF   SSPCON2,PEN_B
    BANKSEL PORTA
    RETURN

; W = byte to send
I2cWrite:
    MOVWF I2C_TMP
    CALL  I2cIdle
    BANKSEL SSPBUF
    MOVF  I2C_TMP,W
    MOVWF SSPBUF
    RETURN

; ---------- LCD 16x2 through PCF8574T (address set by PCF_WRITE) ----------
; LcdNibble: W = high nibble only (used during initialisation)
LcdNibble:
    BTFSC I2C_ERR,0
    RETURN
    ANDLW 0xF0
    IORLW 00001000B             ; backlight on
    MOVWF LCD_TMP
    CALL  I2cStart
    MOVLW PCF_WRITE
    CALL  I2cWrite
    MOVF  LCD_TMP,W
    IORLW 00000100B             ; E = 1
    CALL  I2cWrite
    MOVF  LCD_TMP,W             ; E = 0
    CALL  I2cWrite
    CALL  I2cStop
    RETURN

; LcdCmd: W = command byte
LcdCmd:
    MOVWF LCD_BYTE
    CLRF  LCD_RS
    GOTO  LcdSend

; LcdChar: W = character
LcdChar:
    MOVWF LCD_BYTE
    MOVLW 00000001B
    MOVWF LCD_RS

LcdSend:
    BTFSC I2C_ERR,0
    RETURN
    CALL  I2cStart
    MOVLW PCF_WRITE
    CALL  I2cWrite

    ; high nibble
    MOVLW 0xF0
    ANDWF LCD_BYTE,W
    IORWF LCD_RS,W
    IORLW 00001000B
    MOVWF LCD_TMP
    IORLW 00000100B
    CALL  I2cWrite
    MOVF  LCD_TMP,W
    CALL  I2cWrite

    ; low nibble
    SWAPF LCD_BYTE,W
    ANDLW 0xF0
    IORWF LCD_RS,W
    IORLW 00001000B
    MOVWF LCD_TMP
    IORLW 00000100B
    CALL  I2cWrite
    MOVF  LCD_TMP,W
    CALL  I2cWrite

    CALL  I2cStop
    RETURN

LcdInit:
    MOVLW 50
    CALL  DelayMs               ; LCD power-up time
    MOVLW 0x30
    CALL  LcdNibble
    MOVLW 5
    CALL  DelayMs
    MOVLW 0x30
    CALL  LcdNibble
    MOVLW 1
    CALL  DelayMs
    MOVLW 0x30
    CALL  LcdNibble
    MOVLW 1
    CALL  DelayMs
    MOVLW 0x20                  ; switch to 4-bit mode
    CALL  LcdNibble
    MOVLW 1
    CALL  DelayMs
    MOVLW 0x28                  ; 4-bit, 2 lines, 5x8
    CALL  LcdCmd
    MOVLW 0x0C                  ; display on, cursor off
    CALL  LcdCmd
    MOVLW 0x06                  ; cursor moves right
    CALL  LcdCmd
    MOVLW 0x01                  ; clear
    CALL  LcdCmd
    MOVLW 2
    CALL  DelayMs
    RETURN

; ---------- Display ----------
; Line 1:  O2:120 FAN:160
; Line 2:  Normal    MUTE
ShowStatus:
    MOVLW 0x80                  ; line 1, column 0
    CALL  LcdCmd
    MOVLW 0x4F                  ; O
    CALL  LcdChar
    MOVLW 0x32                  ; 2
    CALL  LcdChar
    MOVLW 0x3A                  ; :
    CALL  LcdChar
    MOVF  O2,W
    CALL  LcdPrintNum
    MOVLW 0x20
    CALL  LcdChar
    MOVLW 0x46                  ; F
    CALL  LcdChar
    MOVLW 0x41                  ; A
    CALL  LcdChar
    MOVLW 0x4E                  ; N
    CALL  LcdChar
    MOVLW 0x3A                  ; :
    CALL  LcdChar
    MOVF  FAN,W
    CALL  LcdPrintNum

    MOVLW 0xC0                  ; line 2, column 0
    CALL  LcdCmd
    MOVF  STATE,F
    BTFSC STATUS,Z_B
    GOTO  ShowNormal
    DECF  STATE,W
    BTFSC STATUS,Z_B
    GOTO  ShowWarn

ShowEmg:
    MOVLW 0x45                  ; E
    CALL  LcdChar
    MOVLW 0x4D                  ; M
    CALL  LcdChar
    MOVLW 0x45                  ; E
    CALL  LcdChar
    MOVLW 0x52                  ; R
    CALL  LcdChar
    MOVLW 0x47                  ; G
    CALL  LcdChar
    MOVLW 0x45                  ; E
    CALL  LcdChar
    MOVLW 0x4E                  ; N
    CALL  LcdChar
    MOVLW 0x43                  ; C
    CALL  LcdChar
    MOVLW 0x59                  ; Y
    CALL  LcdChar
    GOTO  ShowEnd

ShowWarn:
    MOVLW 0x57                  ; W
    CALL  LcdChar
    MOVLW 0x61                  ; a
    CALL  LcdChar
    MOVLW 0x72                  ; r
    CALL  LcdChar
    MOVLW 0x6E                  ; n
    CALL  LcdChar
    MOVLW 0x69                  ; i
    CALL  LcdChar
    MOVLW 0x6E                  ; n
    CALL  LcdChar
    MOVLW 0x67                  ; g
    CALL  LcdChar
    MOVLW 0x20
    CALL  LcdChar
    MOVLW 0x20
    CALL  LcdChar
    GOTO  ShowEnd

ShowNormal:
    MOVLW 0x4E                  ; N
    CALL  LcdChar
    MOVLW 0x6F                  ; o
    CALL  LcdChar
    MOVLW 0x72                  ; r
    CALL  LcdChar
    MOVLW 0x6D                  ; m
    CALL  LcdChar
    MOVLW 0x61                  ; a
    CALL  LcdChar
    MOVLW 0x6C                  ; l
    CALL  LcdChar
    MOVLW 0x20
    CALL  LcdChar
    MOVLW 0x20
    CALL  LcdChar
    MOVLW 0x20
    CALL  LcdChar

ShowEnd:
    MOVLW 0x20
    CALL  LcdChar
    BTFSS FLAGS,5
    GOTO  ShowNoMute
    MOVLW 0x4D                  ; M
    CALL  LcdChar
    MOVLW 0x55                  ; U
    CALL  LcdChar
    MOVLW 0x54                  ; T
    CALL  LcdChar
    MOVLW 0x45                  ; E
    CALL  LcdChar
    RETURN

ShowNoMute:
    MOVLW 0x20
    CALL  LcdChar
    MOVLW 0x20
    CALL  LcdChar
    MOVLW 0x20
    CALL  LcdChar
    MOVLW 0x20
    CALL  LcdChar
    RETURN

; ---------- LcdPrintNum, W = 0..255, writes 3 ASCII digits ----------
LcdPrintNum:
    MOVWF NUM
    CLRF  DIGIT

Hund:
    MOVLW 100
    SUBWF NUM,W
    BTFSS STATUS,C_B
    GOTO  HundDone
    MOVWF NUM
    INCF  DIGIT,F
    GOTO  Hund

HundDone:
    MOVF  DIGIT,W
    ADDLW 0x30
    CALL  LcdChar
    CLRF  DIGIT

Tens:
    MOVLW 10
    SUBWF NUM,W
    BTFSS STATUS,C_B
    GOTO  TensDone
    MOVWF NUM
    INCF  DIGIT,F
    GOTO  Tens

TensDone:
    MOVF  DIGIT,W
    ADDLW 0x30
    CALL  LcdChar
    MOVF  NUM,W
    ADDLW 0x30
    CALL  LcdChar
    RETURN

; ---------- Receive: 5 bytes, taken from the ring buffer ----------
ParseRX:
    MOVF  RX_HEAD,W
    XORWF RX_TAIL,W
    BTFSC STATUS,Z_B
    RETURN
    MOVLW RXBUF
    ADDWF RX_TAIL,W
    MOVWF FSR
    MOVF  INDF,W
    MOVWF RX_BYTE
    INCF  RX_TAIL,W
    ANDLW 00001111B
    MOVWF RX_TAIL
    MOVF  RX_STATE,W
    XORLW 0
    BTFSC STATUS,Z_B
    GOTO  St0
    MOVF  RX_STATE,W
    XORLW 1
    BTFSC STATUS,Z_B
    GOTO  St1
    MOVF  RX_STATE,W
    XORLW 2
    BTFSC STATUS,Z_B
    GOTO  St2
    MOVF  RX_STATE,W
    XORLW 3
    BTFSC STATUS,Z_B
    GOTO  St3
    GOTO  St4

St0:
    MOVF  RX_BYTE,W
    XORLW 0xAA
    BTFSS STATUS,Z_B
    RETURN
    MOVLW 1
    MOVWF RX_STATE
    RETURN

St1:
    MOVF  RX_BYTE,W
    XORLW 0x55
    BTFSS STATUS,Z_B
    GOTO  RxReset
    MOVLW 2
    MOVWF RX_STATE
    RETURN

St2:
    MOVF  RX_BYTE,W
    MOVWF RX_CMD
    MOVLW 3
    MOVWF RX_STATE
    RETURN

St3:
    MOVF  RX_BYTE,W
    MOVWF RX_VAL
    MOVLW 4
    MOVWF RX_STATE
    RETURN

St4:
    MOVF  RX_CMD,W
    XORWF RX_VAL,W
    XORWF RX_BYTE,W
    BTFSS STATUS,Z_B
    GOTO  RxReset
    MOVLW 1
    MOVWF CMD_READY

RxReset:
    CLRF  RX_STATE
    RETURN

; ---------- Init ----------
Init:
    BANKSEL PORTA
    CLRF  PORTA
    CLRF  PORTB
    CLRF  PORTC
    CLRF  PORTD
    CLRF  SEQ
    CLRF  O2
    CLRF  FAN
    CLRF  FLAGS
    CLRF  RX_STATE
    CLRF  CMD_READY
    CLRF  SEND_FLAG
    CLRF  BTN_EVENT
    CLRF  LOCK
    CLRF  STATE
    CLRF  TH
    CLRF  FAN_AUTO
    CLRF  FAN_MAN
    CLRF  RX_HEAD
    CLRF  RX_TAIL
    CLRF  DISP_CNT
    CLRF  I2C_ERR
    MOVLW T0_DIV
    MOVWF T0_CNT

    BANKSEL TRISA
    MOVLW 00000001B             ; RA0 = O2 pot (input), rest output
    MOVWF TRISA
    MOVLW 00000011B             ; RB0 = alarm button, RB1 = silence button
    MOVWF TRISB
    MOVLW 11111011B             ; RC2 = PWM LED out; RC3/RC4 = I2C, RC6/RC7 = UART
    MOVWF TRISC
    CLRF  TRISD                 ; RD0 red LED, RD3 buzzer

    MOVLW 00001110B             ; only AN0 analog, Vref = VDD
    MOVWF ADCON1

    MOVLW SPBRG_VAL
    MOVWF SPBRG
    MOVLW 00100100B
    MOVWF TXSTA

    MOVLW 00100000B
    MOVWF PIE1

    MOVLW 255
    MOVWF PR2

    MOVLW 00000111B             ; pull-ups on, INT falling edge, Timer0 1:256
    MOVWF OPTION_REG

    MOVLW I2C_BRG               ; I2C master, 100 kHz
    MOVWF SSPADD
    MOVLW 10000000B             ; SMP = 1 (standard speed)
    MOVWF SSPSTAT
    CLRF  SSPCON2

    BANKSEL RCSTA
    MOVLW 10010000B
    MOVWF RCSTA

    MOVLW 00101000B             ; SSPEN = 1, I2C master mode
    MOVWF SSPCON

    MOVLW ADC_CLK
    MOVWF ADCON0

    CLRF  CCPR1L
    MOVLW 00001100B
    MOVWF CCP1CON
    MOVLW 00000100B
    MOVWF T2CON

    CALL  LcdInit               ; interrupts are still off here

    CLRF  TMR0
    BCF   INTCON,T0IF_B
    BCF   INTCON,INTF_B
    MOVLW 11110000B
    MOVWF INTCON
    RETURN

    END resetVec