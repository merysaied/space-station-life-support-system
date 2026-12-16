PROCESSOR 16F877A
#include <xc.inc>

CONFIG FOSC = XT
CONFIG WDTE = OFF
CONFIG PWRTE = ON
CONFIG BOREN = OFF
CONFIG LVP = OFF
CONFIG CPD = OFF
CONFIG WRT = OFF
CONFIG CP = OFF

; ---------- bit numbers ----------
C_B      EQU 0
Z_B      EQU 2
GO_B     EQU 2
T0IF_B   EQU 2
INTF_B   EQU 1
INTE_B   EQU 4
GIE_B    EQU 7
OERR_B   EQU 1
CREN_B   EQU 4
TXIF_B   EQU 4
RCIF_B   EQU 5

; ---------- FLAGS bits ----------
; bit0 = button, bit1 = alarm, bit2 = manual fan
; bit3-4 = state (00 Normal, 01 Warning, 10 Emergency)

; ---------- thresholds (temporary, ADC 0..255) ----------
O2_WARN   EQU 180
O2_EMG    EQU 100
CO2_WARN  EQU 80
CO2_EMG   EQU 160
HYS       EQU 10
FAN_NORM  EQU 60
FAN_WARN  EQU 160

; ---------- variables ----------
PSECT udata_shr
W_TEMP:       DS 1
STATUS_TEMP:  DS 1
FSR_TEMP:     DS 1

PSECT udata_bank0
SEQ:          DS 1
O2:           DS 1
CO2:          DS 1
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
TX_BYTE:      DS 1
TX_CNT:       DS 1
TX_DLY:       DS 1
RX_HEAD:      DS 1
RX_TAIL:      DS 1
RXI_TMP:      DS 1
RXI_NEXT:     DS 1
RXBUF:        DS 16
NUM:          DS 1
DIGIT:        DS 1
DISP_CNT:     DS 1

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

; ---------- Control logic ----------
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

    ; --- CO2 emergency: CO2 >= CO2_EMG (-HYS if already in Emergency)
    MOVLW CO2_EMG
    MOVWF TH
    MOVF  STATE,W
    XORLW 2
    BTFSS STATUS,Z_B
    GOTO  EmgCO2
    MOVLW HYS
    SUBWF TH,F

EmgCO2:
    MOVF  TH,W
    SUBWF CO2,W
    BTFSC STATUS,C_B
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

    ; --- CO2 warning: CO2 >= CO2_WARN (-HYS if not Normal)
    MOVLW CO2_WARN
    MOVWF TH
    MOVF  STATE,F
    BTFSC STATUS,Z_B
    GOTO  WarnCO2
    MOVLW HYS
    SUBWF TH,F

WarnCO2:
    MOVF  TH,W
    SUBWF CO2,W
    BTFSC STATUS,C_B
    GOTO  SetWarn

    ; --- Normal
    CLRF  STATE
    MOVLW FAN_NORM
    MOVWF FAN_AUTO
    MOVLW 10000100B
    MOVWF PORTD
    BCF   FLAGS,1
    BCF   FLAGS,3
    BCF   FLAGS,4
    GOTO  Apply

SetWarn:
    MOVLW 1
    MOVWF STATE
    MOVLW FAN_WARN
    MOVWF FAN_AUTO
    MOVLW 10000010B
    MOVWF PORTD
    BCF   FLAGS,1
    BSF   FLAGS,3
    BCF   FLAGS,4
    GOTO  Apply

SetEmg:
    MOVLW 2
    MOVWF STATE
    MOVLW 255
    MOVWF FAN_AUTO
    MOVLW 10000001B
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

; ---------- ADC ----------
ReadADC:
    MOVLW 01000001B
    MOVWF ADCON0
    CALL  AcqConv
    MOVWF O2
    MOVLW 01001001B
    MOVWF ADCON0
    CALL  AcqConv
    MOVWF CO2
    RETURN

AcqConv:
    MOVLW 7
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

; ---------- Software UART (RD7, 9600 baud, 8N1) ----------
BitDelay:
    MOVLW 30
    MOVWF TX_DLY

BitWait:
    DECFSZ TX_DLY,F
    GOTO  BitWait
    RETURN

SoftTX:
    MOVWF TX_BYTE
    MOVLW 9
    MOVWF TX_CNT
    BCF   STATUS,C_B

DisInt:
    BCF   INTCON,GIE_B
    BTFSC INTCON,GIE_B
    GOTO  DisInt

TxLoop:
    BTFSS STATUS,C_B
    BCF   PORTD,7
    BTFSC STATUS,C_B
    BSF   PORTD,7
    CALL  BitDelay
    NOP
    RRF   TX_BYTE,F
    DECFSZ TX_CNT,F
    GOTO  TxLoop
    BSF   PORTD,7
    CALL  BitDelay
    BSF   INTCON,GIE_B
    RETURN

; ---------- Display, one text line every second ----------
; Format:  O2:120 CO2:045 FAN:160 Normal<CR><LF>
ShowStatus:
    MOVLW 0x4F
    CALL  SoftTX
    MOVLW 0x32
    CALL  SoftTX
    MOVLW 0x3A
    CALL  SoftTX
    MOVF  O2,W
    CALL  PrintNum
    MOVLW 0x20
    CALL  SoftTX
    MOVLW 0x43
    CALL  SoftTX
    MOVLW 0x4F
    CALL  SoftTX
    MOVLW 0x32
    CALL  SoftTX
    MOVLW 0x3A
    CALL  SoftTX
    MOVF  CO2,W
    CALL  PrintNum
    MOVLW 0x20
    CALL  SoftTX
    MOVLW 0x46
    CALL  SoftTX
    MOVLW 0x41
    CALL  SoftTX
    MOVLW 0x4E
    CALL  SoftTX
    MOVLW 0x3A
    CALL  SoftTX
    MOVF  FAN,W
    CALL  PrintNum
    MOVLW 0x20
    CALL  SoftTX
    MOVF  STATE,F
    BTFSC STATUS,Z_B
    GOTO  ShowNormal
    DECF  STATE,W
    BTFSC STATUS,Z_B
    GOTO  ShowWarn

ShowEmg:
    MOVLW 0x45
    CALL  SoftTX
    MOVLW 0x4D
    CALL  SoftTX
    MOVLW 0x45
    CALL  SoftTX
    MOVLW 0x52
    CALL  SoftTX
    MOVLW 0x47
    CALL  SoftTX
    MOVLW 0x45
    CALL  SoftTX
    MOVLW 0x4E
    CALL  SoftTX
    MOVLW 0x43
    CALL  SoftTX
    MOVLW 0x59
    CALL  SoftTX
    GOTO  ShowEnd

ShowWarn:
    MOVLW 0x57
    CALL  SoftTX
    MOVLW 0x61
    CALL  SoftTX
    MOVLW 0x72
    CALL  SoftTX
    MOVLW 0x6E
    CALL  SoftTX
    MOVLW 0x69
    CALL  SoftTX
    MOVLW 0x6E
    CALL  SoftTX
    MOVLW 0x67
    CALL  SoftTX
    GOTO  ShowEnd

ShowNormal:
    MOVLW 0x4E
    CALL  SoftTX
    MOVLW 0x6F
    CALL  SoftTX
    MOVLW 0x72
    CALL  SoftTX
    MOVLW 0x6D
    CALL  SoftTX
    MOVLW 0x61
    CALL  SoftTX
    MOVLW 0x6C
    CALL  SoftTX

ShowEnd:
    MOVLW 0x0D
    CALL  SoftTX
    MOVLW 0x0A
    CALL  SoftTX
    RETURN

; ---------- PrintNum, W = 0..255, sends 3 ASCII digits ----------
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
    CALL  SoftTX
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
    CALL  SoftTX
    MOVF  NUM,W
    ADDLW 0x30
    CALL  SoftTX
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
    BSF   PORTD,7
    CLRF  SEQ
    CLRF  O2
    CLRF  CO2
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

    BANKSEL TRISA
    MOVLW 00000011B
    MOVWF TRISA
    MOVLW 00000001B
    MOVWF TRISB
    MOVLW 11111011B
    MOVWF TRISC
    CLRF  TRISD

    MOVLW 00001101B
    MOVWF ADCON1

    MOVLW 25
    MOVWF SPBRG
    MOVLW 00100100B
    MOVWF TXSTA

    MOVLW 00100000B
    MOVWF PIE1

    MOVLW 255
    MOVWF PR2

    MOVLW 00000111B
    MOVWF OPTION_REG

    BANKSEL RCSTA
    MOVLW 10010000B
    MOVWF RCSTA

    MOVLW 01000001B
    MOVWF ADCON0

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