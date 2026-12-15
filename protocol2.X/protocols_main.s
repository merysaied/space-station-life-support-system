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
C_B      EQU 0        ; STATUS.C
Z_B      EQU 2        ; STATUS.Z
GO_B     EQU 2        ; ADCON0.GO
T0IF_B   EQU 2        ; INTCON.T0IF
INTF_B   EQU 1        ; INTCON.INTF
INTE_B   EQU 4        ; INTCON.INTE
GIE_B    EQU 7        ; INTCON.GIE
OERR_B   EQU 1        ; RCSTA.OERR
CREN_B   EQU 4        ; RCSTA.CREN
TXIF_B   EQU 4        ; PIR1.TXIF
RCIF_B   EQU 5        ; PIR1.RCIF

; ---------- FLAGS bits ----------
; bit0 = button, bit1 = alarm, bit2 = manual fan
; bit3-4 = state (00 Normal, 01 Warning, 10 Emergency)

; ---------- thresholds (temporary, ADC 0..255) ----------
O2_WARN   EQU 180     ; O2 below this -> Warning
O2_EMG    EQU 100     ; O2 below this -> Emergency
CO2_WARN  EQU 80      ; CO2 at/above this -> Warning
CO2_EMG   EQU 160     ; CO2 at/above this -> Emergency
HYS       EQU 10      ; hysteresis margin
FAN_NORM  EQU 60      ; fan in Normal
FAN_WARN  EQU 160     ; fan in Warning

; ---------- variables ----------
PSECT udata_shr
W_TEMP:       DS 1    ; ISR: saved W
STATUS_TEMP:  DS 1    ; ISR: saved STATUS
FSR_TEMP:     DS 1    ; NEW: ISR: saved FSR

PSECT udata_bank0
SEQ:          DS 1    ; packet counter
O2:           DS 1    ; oxygen level (AN0)
CO2:          DS 1    ; carbon dioxide level (AN1)
FAN:          DS 1    ; fan speed (PWM)
FLAGS:        DS 1    ; see FLAGS bits above
RX_BYTE:      DS 1    ; byte taken from the ring buffer
RX_STATE:     DS 1
RX_CMD:       DS 1
RX_VAL:       DS 1
CMD_READY:    DS 1
SEND_FLAG:    DS 1
ADC_DLY:      DS 1
BTN_EVENT:    DS 1    ; 1 = button pressed (set by ISR)
LOCK:         DS 1    ; debounce lockout counter (ticks)
STATE:        DS 1    ; 0 Normal, 1 Warning, 2 Emergency
TH:           DS 1    ; temporary threshold
FAN_AUTO:     DS 1    ; fan value chosen by the state
FAN_MAN:      DS 1    ; fan value from the PC (manual)
TX_BYTE:      DS 1    ; soft UART: byte being sent
TX_CNT:       DS 1    ; soft UART: bits left
TX_DLY:       DS 1    ; soft UART: bit delay counter
RX_HEAD:      DS 1    ; NEW: ring buffer write index (ISR writes)
RX_TAIL:      DS 1    ; NEW: ring buffer read index (main writes)
RXI_TMP:      DS 1    ; NEW: ISR temp: received byte
RXI_NEXT:     DS 1    ; NEW: ISR temp: next head index
RXBUF:        DS 16   ; NEW: ring buffer (16 bytes)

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
    MOVLW 00000011B        ; FLAGS bit0 = button, bit1 = alarm
    IORWF FLAGS,F
    BSF   PORTD,0          ; red LED on (latched)

CheckCmd:
    ; execute command from PC
    BTFSS CMD_READY,0
    GOTO  CheckSend
    CLRF  CMD_READY
    MOVF  RX_CMD,W
    XORLW 0x02             ; 0x02 = reset alarm
    BTFSC STATUS,Z_B
    GOTO  DoReset
    MOVF  RX_CMD,W
    XORLW 0x03             ; NEW: 0x03 = back to automatic fan
    BTFSC STATUS,Z_B
    GOTO  DoAuto
    MOVF  RX_CMD,W
    XORLW 0x01             ; 0x01 = manual fan
    BTFSS STATUS,Z_B
    GOTO  CheckSend
    MOVF  RX_VAL,W
    MOVWF FAN_MAN
    BSF   FLAGS,2          ; manual mode on
    GOTO  CheckSend
DoAuto:                    ; NEW
    BCF   FLAGS,2          ; manual mode off
    GOTO  CheckSend
DoReset:                   ; CHANGED: clear only button + alarm
    BCF   FLAGS,0          ; button latch off
    BCF   FLAGS,1          ; alarm off (Control sets the LED on the next tick)

CheckSend:
    BTFSS SEND_FLAG,0
    GOTO  Loop
    CLRF  SEND_FLAG
    CALL  ReadADC
    CALL  Control          ; decide state, LEDs and fan
    CALL  SendPacket
    MOVLW 0x41             ; TEMP TEST: send 'A' on RD7
    CALL  SoftTX           ; (will be replaced by the LCD screen later)
    GOTO  Loop

; ---------- Control logic ----------
Control:
    BTFSC FLAGS,0          ; button latch -> Emergency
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
    SUBWF O2,W             ; W = O2 - TH, C=0 means O2 < TH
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
    SUBWF CO2,W            ; C=1 means CO2 >= TH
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
    MOVLW 10000100B        ; green LED (RD2), RD7 stays 1 (soft UART idle)
    MOVWF PORTD
    BCF   FLAGS,1          ; alarm off
    BCF   FLAGS,3          ; NEW: state bits = 00
    BCF   FLAGS,4
    GOTO  Apply

SetWarn:
    MOVLW 1
    MOVWF STATE
    MOVLW FAN_WARN
    MOVWF FAN_AUTO
    MOVLW 10000010B        ; yellow LED (RD1), RD7 stays 1
    MOVWF PORTD
    BCF   FLAGS,1          ; alarm off
    BSF   FLAGS,3          ; NEW: state bits = 01
    BCF   FLAGS,4
    GOTO  Apply

SetEmg:
    MOVLW 2
    MOVWF STATE
    MOVLW 255              ; fan 100%
    MOVWF FAN_AUTO
    MOVLW 10000001B        ; red LED (RD0), RD7 stays 1
    MOVWF PORTD
    BSF   FLAGS,1          ; alarm on
    BCF   FLAGS,3          ; NEW: state bits = 10
    BSF   FLAGS,4

Apply:                     ; choose auto or manual fan, write PWM
    MOVF  FAN_AUTO,W
    MOVWF FAN
    BTFSS FLAGS,2          ; manual mode?
    GOTO  WriteFan
    MOVF  STATE,W
    XORLW 2
    BTFSC STATUS,Z_B       ; Emergency overrides manual
    GOTO  WriteFan
    MOVF  FAN_MAN,W
    MOVWF FAN
WriteFan:
    MOVF  FAN,W
    MOVWF CCPR1L
    RETURN

; ---------- ISR (UART receive + button + Timer0) ----------
ISR:
    MOVWF W_TEMP           ; save W
    SWAPF STATUS,W
    MOVWF STATUS_TEMP      ; save STATUS
    MOVF  FSR,W
    MOVWF FSR_TEMP         ; NEW: save FSR (the ring buffer uses it)
    BANKSEL BTN_EVENT

    ; --- NEW: byte received from the PC -> ring buffer
    BTFSS PIR1,RCIF_B
    GOTO  ISR_Btn
    MOVF  RCREG,W          ; reading RCREG clears RCIF
    MOVWF RXI_TMP
    BTFSS RCSTA,OERR_B     ; overrun error?
    GOTO  RxPut
    BCF   RCSTA,CREN_B     ; clear OERR by toggling CREN
    BSF   RCSTA,CREN_B
RxPut:
    INCF  RX_HEAD,W        ; W = head + 1
    ANDLW 00001111B        ; wrap at 16
    MOVWF RXI_NEXT
    XORWF RX_TAIL,W        ; next == tail means buffer full
    BTFSC STATUS,Z_B
    GOTO  ISR_Btn          ; full: drop this byte
    MOVLW RXBUF
    ADDWF RX_HEAD,W
    MOVWF FSR              ; FSR = &RXBUF[head]
    MOVF  RXI_TMP,W
    MOVWF INDF             ; store the byte
    MOVF  RXI_NEXT,W
    MOVWF RX_HEAD          ; move head forward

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
    MOVF  FSR_TEMP,W       ; NEW: restore FSR
    MOVWF FSR
    SWAPF STATUS_TEMP,W
    MOVWF STATUS
    SWAPF W_TEMP,F
    SWAPF W_TEMP,W
    RETFIE

; ---------- ADC ----------
ReadADC:
    MOVLW 01000001B        ; Fosc/8, AN0
    MOVWF ADCON0
    CALL  AcqConv
    MOVWF O2
    MOVLW 01001001B        ; Fosc/8, AN1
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
    MOVF  SEQ,W            ; CHK = SEQ ^ O2 ^ CO2 ^ FAN ^ FLAGS
    XORWF O2,W
    XORWF CO2,W
    XORWF FAN,W
    XORWF FLAGS,W
    CALL  SendByte
    INCF  SEQ,F
    RETURN

; ---------- Software UART (RD7, 9600 baud, 8N1) ----------
BitDelay:                  ; one bit = 104 cycles at 4 MHz
    MOVLW 30               ; CALL(2)+MOVLW(1)+MOVWF(1)+loop(89)+RETURN(2) = 95
    MOVWF TX_DLY
BitWait:
    DECFSZ TX_DLY,F
    GOTO  BitWait
    RETURN

SoftTX:                    ; byte in W
    MOVWF TX_BYTE
    MOVLW 9                ; start bit + 8 data bits
    MOVWF TX_CNT
    BCF   STATUS,C_B       ; first bit to send = start bit (0)
DisInt:
    BCF   INTCON,GIE_B     ; no interrupts while sending (timing)
    BTFSC INTCON,GIE_B     ; make sure GIE is really cleared
    GOTO  DisInt
TxLoop:
    BTFSS STATUS,C_B       ; send the bit held in carry
    BCF   PORTD,7
    BTFSC STATUS,C_B
    BSF   PORTD,7
    CALL  BitDelay         ; 95 cycles
    NOP                    ; with the other instructions = 104 cycles per bit
    RRF   TX_BYTE,F        ; next bit goes into carry
    DECFSZ TX_CNT,F
    GOTO  TxLoop
    BSF   PORTD,7          ; stop bit = 1
    CALL  BitDelay
    BSF   INTCON,GIE_B     ; interrupts back on
    RETURN

; ---------- Receive: 5 bytes, taken from the ring buffer ----------
ParseRX:                   ; CHANGED: reads the ring buffer, not RCREG
    MOVF  RX_HEAD,W
    XORWF RX_TAIL,W
    BTFSC STATUS,Z_B       ; head == tail means empty
    RETURN
    MOVLW RXBUF
    ADDWF RX_TAIL,W
    MOVWF FSR              ; FSR = &RXBUF[tail]
    MOVF  INDF,W
    MOVWF RX_BYTE
    INCF  RX_TAIL,W
    ANDLW 00001111B        ; wrap at 16
    MOVWF RX_TAIL          ; move tail forward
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
    BSF   PORTD,7          ; soft UART TX idle level = 1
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
    CLRF  RX_HEAD          ; NEW
    CLRF  RX_TAIL          ; NEW

    BANKSEL TRISA
    MOVLW 00000011B        ; RA0, RA1 = inputs
    MOVWF TRISA
    MOVLW 00000001B        ; RB0 = input (button)
    MOVWF TRISB
    MOVLW 11111011B        ; RC2 = output (PWM), RC6/RC7 = UART
    MOVWF TRISC
    CLRF  TRISD            ; PORTD = outputs (RD7 = soft UART TX)

    MOVLW 00001101B        ; left justified, AN0 + AN1 analog
    MOVWF ADCON1

    MOVLW 25               ; 9600 baud
    MOVWF SPBRG
    MOVLW 00100100B        ; TXEN=1, BRGH=1
    MOVWF TXSTA

    MOVLW 00100000B        ; NEW: PIE1.RCIE = 1 (UART receive interrupt)
    MOVWF PIE1

    MOVLW 255
    MOVWF PR2

    MOVLW 00000111B        ; RBPU=0 (pull-up), INTEDG=0 (falling), Timer0 1:256
    MOVWF OPTION_REG

    BANKSEL RCSTA
    MOVLW 10010000B        ; SPEN=1, CREN=1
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
    MOVLW 11110000B        ; CHANGED: GIE=1, PEIE=1, T0IE=1, INTE=1
    MOVWF INTCON
    RETURN

    END resetVec