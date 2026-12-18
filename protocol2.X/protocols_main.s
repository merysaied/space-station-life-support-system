; ============================================================================
; Space Station Life Support System (AEGIS / ECLSS)
; Updated for: PIC16F877 @ 20 MHz (HS Crystal)
; ============================================================================
PROCESSOR 16F877
#include <xc.inc>

CONFIG FOSC = HS          ; 20 MHz High-Speed crystal (CRITICAL: changed from XT)
CONFIG WDTE = OFF
CONFIG PWRTE = ON
CONFIG BOREN = OFF
CONFIG LVP = OFF
CONFIG CPD = OFF
CONFIG WRT = ALL          ; Note: if assembler warns on PIC16F877, change to OFF
CONFIG CP = OFF

; Crystal: 20 MHz (Tcy = 0.2 us per instruction, 5x faster than 4 MHz)
;
; Pin map
;   RA0  O2 potentiometer (AN0)
;   RB0  emergency button (INT, falling edge, internal pull-up)
;   RB1  mute / unlock button (polled, internal pull-up)
;   RC2  fan PWM (CCP1), LED + 220 ohm
;   RC3  I2C SCL (LCD)
;   RC4  I2C SDA (LCD)
;   RC6  UART TX, RC7 UART RX (PC link)
;   RD0  red LED
;   RD3  buzzer (active)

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

; ---------- FLAGS bits ----------
; bit0 = button, bit1 = alarm, bit2 = manual fan
; bit3-4 = state (00 Normal, 01 Warning, 10 Emergency)
; bit5 = buzzer muted

; ---------- thresholds (temporary, ADC 0..255) ----------
O2_WARN   EQU 180
O2_EMG    EQU 100
HYS       EQU 10
FAN_NORM  EQU 60
FAN_WARN  EQU 160

; ---------- LCD (PCF8574 backpack, address 0x27, write = 0x4E) ----------
LCD_ADDR  EQU 0x4E

; ---------- variables ----------
PSECT udata_shr
W_TEMP:       DS 1
STATUS_TEMP:  DS 1
FSR_TEMP:     DS 1

PSECT udata_bank0
SEQ:          DS 1
O2:           DS 1
CO2:          DS 1          ; no CO2 sensor any more, always sent as 0
FAN:          DS 1
FLAGS:        DS 1
RX_BYTE:      DS 1
RX_STATE:     DS 1
RX_CMD:       DS 1
RX_VAL:       DS 1
CMD_READY:    DS 1
SEND_FLAG:    DS 1
TICK_DIV:     DS 1          ; 20 MHz Timer0 divider (5 * 13.1 ms = ~65.5 ms)
ADC_DLY:      DS 1
BTN_EVENT:    DS 1
LOCK:         DS 1
STATE:        DS 1
TH:           DS 1
FAN_AUTO:     DS 1
FAN_MAN:      DS 1
RX_HEAD:      DS 1
RX_TAIL:      DS 1
RXI_TMP:      DS 1
RXI_NEXT:     DS 1
RXBUF:        DS 16
NUM:          DS 1
DIGIT:        DS 1
DISP_CNT:     DS 1
BTN2_ST:      DS 1
I2C_TMP:      DS 1
LCD_DATA:     DS 1
LCD_CTL:      DS 1
LCD_TMP:      DS 1
SP_CNT:       DS 1
DLY1:         DS 1
DLY2:         DS 1
DLY3:         DS 1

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
    CALL  LCD_Init
    MOVLW 14
    MOVWF DISP_CNT          ; first screen update on the first tick
Loop:
    CALL  ParseRX

    ; emergency button event (set by ISR) -> alarm
    BTFSS BTN_EVENT,0
    GOTO  CheckCmd
    CLRF  BTN_EVENT
    MOVLW 00000011B
    IORWF FLAGS,F
    BCF   FLAGS,5           ; new emergency: buzzer allowed again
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
    CALL  CheckBtn2
    CALL  ReadADC
    CALL  Control
    CALL  SendPacket
    INCF  DISP_CNT,F
    MOVLW 15
    SUBWF DISP_CNT,W
    BTFSS STATUS,C_B
    GOTO  Loop
    CLRF  DISP_CNT
    CALL  ShowStatus
    GOTO  Loop

; ---------- RB1: mute buzzer + unlock the button latch ----------
; Called once per tick (~65.5 ms). A press counts after two low samples in a row.
; BTN2_ST: 0 = released, 1 = low seen once, 2 = press handled (wait for release)
CheckBtn2:
    BTFSC PORTB,1
    GOTO  Btn2Rel
    MOVF  BTN2_ST,W
    XORLW 2
    BTFSC STATUS,Z_B
    RETURN
    INCF  BTN2_ST,F
    MOVF  BTN2_ST,W
    XORLW 2
    BTFSS STATUS,Z_B
    RETURN
    BCF   FLAGS,0           ; unlock the emergency button latch
    BSF   FLAGS,5           ; mute the buzzer
    RETURN

Btn2Rel:
    CLRF  BTN2_ST
    RETURN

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

    ; --- Normal: LED off, buzzer off
    CLRF  STATE
    MOVLW FAN_NORM
    MOVWF FAN_AUTO
    BCF   PORTD,0
    BCF   PORTD,3
    BCF   FLAGS,1
    BCF   FLAGS,3
    BCF   FLAGS,4
    BCF   FLAGS,5
    GOTO  Apply

SetWarn:
    ; Warning: red LED blinks (toggled every tick), buzzer off
    MOVLW 1
    MOVWF STATE
    MOVLW FAN_WARN
    MOVWF FAN_AUTO
    BCF   PORTD,3
    MOVLW 00000001B
    XORWF PORTD,F
    BCF   FLAGS,1
    BSF   FLAGS,3
    BCF   FLAGS,4
    BCF   FLAGS,5
    GOTO  Apply

SetEmg:
    ; Emergency: red LED on, buzzer on unless muted
    MOVLW 2
    MOVWF STATE
    MOVLW 255
    MOVWF FAN_AUTO
    BSF   PORTD,0
    BSF   FLAGS,1
    BCF   FLAGS,3
    BSF   FLAGS,4
    BTFSC FLAGS,5
    GOTO  EmgMuted
    BSF   PORTD,3
    GOTO  Apply

EmgMuted:
    BCF   PORTD,3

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
    MOVWF CCPR1L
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
    ; 20 MHz: Timer0 overflows every ~13.1 ms. Divide by 5 -> ~65.5 ms tick
    INCF  TICK_DIV,F
    MOVLW 5
    SUBWF TICK_DIV,W
    BTFSS STATUS,C_B
    GOTO  ISR_End
    CLRF  TICK_DIV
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

; ---------- ADC (O2 on AN0 only) ----------
; 20 MHz: ADCS1:ADCS0 = 10 (Fosc/32) -> Tad = 1.6 us (meets minimum spec)
ReadADC:
    MOVLW 10000001B
    MOVWF ADCON0
    CALL  AcqConv
    MOVWF O2
    RETURN

AcqConv:
    MOVLW 35                ; ~21 us acquisition time at 20 MHz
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

; ---------- Transmit (hardware UART) ----------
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
    MOVF  CO2,W
    CALL  SendByte
    MOVF  FAN,W
    CALL  SendByte
    MOVF  FLAGS,W
    CALL  SendByte
    MOVF  SEQ,W
    XORWF O2,W
    XORWF CO2,W
    XORWF FAN,W
    XORWF FLAGS,W
    CALL  SendByte
    INCF  SEQ,F
    RETURN

; ---------- Delays (20 MHz, 5000 instructions = 1 ms) ----------
Delay1ms:
    MOVLW 5
    MOVWF DLY3
Dly1Outer:
    MOVLW 249
    MOVWF DLY1
Dly1Lp:
    NOP
    DECFSZ DLY1,F
    GOTO  Dly1Lp
    DECFSZ DLY3,F
    GOTO  Dly1Outer
    RETURN

DelayMs:                    ; W = milliseconds
    MOVWF DLY2

DlyMsLp:
    CALL  Delay1ms
    DECFSZ DLY2,F
    GOTO  DlyMsLp
    RETURN

; ---------- I2C master (MSSP, 100 kHz) ----------
; wait until the I2C module is idle
I2C_Idle:
    BANKSEL SSPCON2

I2C_IdleLp:
    MOVF  SSPCON2,W
    ANDLW 00011111B         ; SEN, RSEN, PEN, RCEN, ACKEN
    BTFSS STATUS,Z_B
    GOTO  I2C_IdleLp
    BTFSC SSPSTAT,2         ; R/W: transmit in progress
    GOTO  I2C_IdleLp
    BANKSEL PORTA
    RETURN

I2C_Start:
    CALL  I2C_Idle
    BANKSEL SSPCON2
    BSF   SSPCON2,0         ; SEN
    BANKSEL PORTA
    GOTO  I2C_Idle

I2C_Stop:
    CALL  I2C_Idle
    BANKSEL SSPCON2
    BSF   SSPCON2,2         ; PEN
    BANKSEL PORTA
    GOTO  I2C_Idle

I2C_Write:                  ; W = byte
    MOVWF I2C_TMP
    CALL  I2C_Idle
    MOVF  I2C_TMP,W
    MOVWF SSPBUF
    GOTO  I2C_Idle

; ---------- LCD (HD44780 through PCF8574, 4-bit mode) ----------
; PCF8574 bits: P0 = RS, P1 = RW, P2 = E, P3 = backlight, P4..P7 = D4..D7
LCD_Nib:                    ; W = nibble in bits 7..4, one nibble only (init)
    IORLW 0x08              ; backlight on
    MOVWF LCD_TMP
    CALL  I2C_Start
    MOVLW LCD_ADDR
    CALL  I2C_Write
    MOVF  LCD_TMP,W
    IORLW 0x04              ; E = 1
    CALL  I2C_Write
    MOVF  LCD_TMP,W         ; E = 0
    CALL  I2C_Write
    CALL  I2C_Stop
    RETURN

LCD_Chr:                    ; W = character (RS = 1)
    MOVWF LCD_DATA
    MOVLW 0x09
    GOTO  LCD_Out

LCD_Cmd:                    ; W = command (RS = 0)
    MOVWF LCD_DATA
    MOVLW 0x08

LCD_Out:
    MOVWF LCD_CTL           ; RS + backlight
    CALL  I2C_Start
    MOVLW LCD_ADDR
    CALL  I2C_Write
    ; high nibble
    MOVLW 0xF0
    ANDWF LCD_DATA,W
    IORWF LCD_CTL,W
    MOVWF LCD_TMP
    IORLW 0x04              ; E = 1
    CALL  I2C_Write
    MOVF  LCD_TMP,W         ; E = 0
    CALL  I2C_Write
    ; low nibble
    SWAPF LCD_DATA,W
    ANDLW 0xF0
    IORWF LCD_CTL,W
    MOVWF LCD_TMP
    IORLW 0x04              ; E = 1
    CALL  I2C_Write
    MOVF  LCD_TMP,W         ; E = 0
    CALL  I2C_Write
    CALL  I2C_Stop
    RETURN

LCD_Spaces:                 ; W = how many spaces to print
    MOVWF SP_CNT

SpLoop:
    MOVLW 0x20
    CALL  LCD_Chr
    DECFSZ SP_CNT,F
    GOTO  SpLoop
    RETURN

LCD_Init:
    MOVLW 100
    CALL  DelayMs           ; LCD power-up time
    MOVLW 0x30
    CALL  LCD_Nib
    MOVLW 5
    CALL  DelayMs
    MOVLW 0x30
    CALL  LCD_Nib
    MOVLW 1
    CALL  DelayMs
    MOVLW 0x30
    CALL  LCD_Nib
    MOVLW 1
    CALL  DelayMs
    MOVLW 0x20              ; switch to 4-bit mode
    CALL  LCD_Nib
    MOVLW 1
    CALL  DelayMs
    MOVLW 0x28              ; 4-bit, 2 lines, 5x8 font
    CALL  LCD_Cmd
    MOVLW 0x0C              ; display on, cursor off
    CALL  LCD_Cmd
    MOVLW 0x06              ; cursor moves right
    CALL  LCD_Cmd
    MOVLW 0x01              ; clear display
    CALL  LCD_Cmd
    MOVLW 2
    CALL  DelayMs
    RETURN

; ---------- Display, refreshed about once a second ----------
; Row 1:  O2:120 FAN:160
; Row 2:  Normal / Warning / EMERGENCY, then MUTE when the buzzer is muted
ShowStatus:
    MOVLW 0x80              ; row 1, column 0
    CALL  LCD_Cmd
    MOVLW 0x4F              ; O
    CALL  LCD_Chr
    MOVLW 0x32              ; 2
    CALL  LCD_Chr
    MOVLW 0x3A              ; :
    CALL  LCD_Chr
    MOVF  O2,W
    CALL  PrintNum
    MOVLW 0x20
    CALL  LCD_Chr
    MOVLW 0x46              ; F
    CALL  LCD_Chr
    MOVLW 0x41              ; A
    CALL  LCD_Chr
    MOVLW 0x4E              ; N
    CALL  LCD_Chr
    MOVLW 0x3A              ; :
    CALL  LCD_Chr
    MOVF  FAN,W
    CALL  PrintNum
    MOVLW 2
    CALL  LCD_Spaces

    MOVLW 0xC0              ; row 2, column 0
    CALL  LCD_Cmd
    MOVF  STATE,F
    BTFSC STATUS,Z_B
    GOTO  ShowNormal
    DECF  STATE,W
    BTFSC STATUS,Z_B
    GOTO  ShowWarn

ShowEmg:
    MOVLW 0x45              ; E
    CALL  LCD_Chr
    MOVLW 0x4D              ; M
    CALL  LCD_Chr
    MOVLW 0x45              ; E
    CALL  LCD_Chr
    MOVLW 0x52              ; R
    CALL  LCD_Chr
    MOVLW 0x47              ; G
    CALL  LCD_Chr
    MOVLW 0x45              ; E
    CALL  LCD_Chr
    MOVLW 0x4E              ; N
    CALL  LCD_Chr
    MOVLW 0x43              ; C
    CALL  LCD_Chr
    MOVLW 0x59              ; Y
    CALL  LCD_Chr
    MOVLW 1
    CALL  LCD_Spaces
    GOTO  ShowMute

ShowWarn:
    MOVLW 0x57              ; W
    CALL  LCD_Chr
    MOVLW 0x61              ; a
    CALL  LCD_Chr
    MOVLW 0x72              ; r
    CALL  LCD_Chr
    MOVLW 0x6E              ; n
    CALL  LCD_Chr
    MOVLW 0x69              ; i
    CALL  LCD_Chr
    MOVLW 0x6E              ; n
    CALL  LCD_Chr
    MOVLW 0x67              ; g
    CALL  LCD_Chr
    MOVLW 3
    CALL  LCD_Spaces
    GOTO  ShowMute

ShowNormal:
    MOVLW 0x4E              ; N
    CALL  LCD_Chr
    MOVLW 0x6F              ; o
    CALL  LCD_Chr
    MOVLW 0x72              ; r
    CALL  LCD_Chr
    MOVLW 0x6D              ; m
    CALL  LCD_Chr
    MOVLW 0x61              ; a
    CALL  LCD_Chr
    MOVLW 0x6C              ; l
    CALL  LCD_Chr
    MOVLW 4
    CALL  LCD_Spaces

ShowMute:
    BTFSS FLAGS,5
    GOTO  ShowNoMute
    MOVLW 0x4D              ; M
    CALL  LCD_Chr
    MOVLW 0x55              ; U
    CALL  LCD_Chr
    MOVLW 0x54              ; T
    CALL  LCD_Chr
    MOVLW 0x45              ; E
    CALL  LCD_Chr
    GOTO  ShowEnd

ShowNoMute:
    MOVLW 4
    CALL  LCD_Spaces

ShowEnd:
    MOVLW 2
    CALL  LCD_Spaces
    RETURN

; ---------- PrintNum, W = 0..255, writes 3 ASCII digits to the LCD ----------
PrintNum:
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
    CALL  LCD_Chr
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
    CALL  LCD_Chr
    MOVF  NUM,W
    ADDLW 0x30
    CALL  LCD_Chr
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
    CLRF  CO2
    CLRF  FAN
    CLRF  FLAGS
    CLRF  RX_STATE
    CLRF  CMD_READY
    CLRF  SEND_FLAG
    CLRF  TICK_DIV
    CLRF  BTN_EVENT
    CLRF  LOCK
    CLRF  STATE
    CLRF  TH
    CLRF  FAN_AUTO
    CLRF  FAN_MAN
    CLRF  RX_HEAD
    CLRF  RX_TAIL
    CLRF  DISP_CNT
    CLRF  BTN2_ST

    BANKSEL TRISA
    MOVLW 00000011B         ; RA0 = O2 input, RA1 unused (left as input)
    MOVWF TRISA
    MOVLW 00000011B         ; RB0 emergency button, RB1 mute button
    MOVWF TRISB
    MOVLW 11111011B         ; RC2 PWM out; RC3/RC4 I2C, RC6/RC7 UART as inputs
    MOVWF TRISC
    CLRF  TRISD             ; RD0 LED, RD3 buzzer, rest unused outputs

    MOVLW 00001110B         ; only AN0 analog, left justified result
    MOVWF ADCON1

    MOVLW 129               ; 9600 baud at 20 MHz (BRGH = 1): 20e6/(16*9600)-1 = 129.2
    MOVWF SPBRG
    MOVLW 00100100B
    MOVWF TXSTA

    MOVLW 00100000B
    MOVWF PIE1

    MOVLW 255
    MOVWF PR2

    MOVLW 00000111B         ; pull-ups on, falling edge on RB0, Timer0 1:256
    MOVWF OPTION_REG

    ; I2C master, 100 kHz at 20 MHz: SSPADD = 20000000 / (4 * 100000) - 1 = 49
    MOVLW 10000000B         ; SMP = 1 (standard speed), CKE = 0
    MOVWF SSPSTAT
    MOVLW 49
    MOVWF SSPADD
    CLRF  SSPCON2

    BANKSEL RCSTA
    MOVLW 10010000B
    MOVWF RCSTA

    MOVLW 10000001B         ; Fosc/32, AN0, ADON = 1
    MOVWF ADCON0

    MOVLW 00101000B         ; SSPEN = 1, I2C master mode
    MOVWF SSPCON

    CLRF  CCPR1L
    MOVLW 00001100B
    MOVWF CCP1CON
    MOVLW 00000100B
    MOVWF T2CON

    CLRF  TMR0
    BCF   INTCON,T0IF_B
    BCF   INTCON,INTF_B
    MOVLW 11110000B
    MOVWF INTCON
    RETURN

    END resetVec
