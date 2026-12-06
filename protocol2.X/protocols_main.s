#include <p16f877a.inc>

    __CONFIG _FOSC_XT & _WDTE_OFF & _PWRTE_ON & _BOREN_OFF & _LVP_OFF & _CPD_OFF & _WRT_OFF & _CP_OFF

    CBLOCK 0x20            ; variables in Bank 0 RAM
        W_TEMP             ; ISR: saved W
        STATUS_TEMP        ; ISR: saved STATUS
        SEQ                ; packet counter
        O2                 ; oxygen level (ADC)
        FAN                ; fan speed (PWM)
        FLAGS              ; bit0 button, bit1 alarm, bit2 manual
        RX_BYTE            ; last received byte
        RX_STATE           ; receive state (0..4)
        RX_CMD             ; received command
        RX_VAL             ; received value
        CMD_READY          ; 1 = new valid command for main loop
        SEND_FLAG          ; 1 = time to send a packet (set by ISR)
        ADC_DLY            ; delay counter for ADC acquisition
    ENDC

;---------- Vectors ----------
    ORG 0x0000
    GOTO Main
    ORG 0x0004
    GOTO ISR

;---------- Main ----------
Main:
    CALL  Init             ; runs once
Loop:
    CALL  ParseRX          ; check incoming bytes
    BTFSS SEND_FLAG,0      ; is it time to send?
    GOTO  Loop
    CLRF  SEND_FLAG
    CALL  ReadADC          ; read oxygen level into O2
    CALL  SendPacket
    GOTO  Loop

;---------- Interrupt service routine (Timer0) ----------
ISR:
    MOVWF W_TEMP           ; save W
    SWAPF STATUS,W
    MOVWF STATUS_TEMP      ; save STATUS
    BTFSS INTCON,T0IF      ; was it Timer0?
    GOTO  ISR_End
    BSF   SEND_FLAG,0      ; ask main loop to send
    BCF   INTCON,T0IF      ; clear Timer0 flag
ISR_End:
    SWAPF STATUS_TEMP,W
    MOVWF STATUS           ; restore STATUS
    SWAPF W_TEMP,F
    SWAPF W_TEMP,W         ; restore W
    RETFIE

;---------- ADC: read AN0 (RA0) ----------
ReadADC:
    MOVLW d'7'             ; acquisition delay (about 20 us at 4 MHz)
    MOVWF ADC_DLY
AcqWait:
    DECFSZ ADC_DLY,F
    GOTO  AcqWait
    BSF   ADCON0, GO       ; start conversion
WaitADC:
    BTFSC ADCON0, GO       ; GO = 0 when conversion is done
    GOTO  WaitADC
    MOVF  ADRESH,W         ; left justified: ADRESH = top 8 bits
    MOVWF O2
    RETURN

;---------- Transmit: 7 bytes ----------
SendByte:
    BTFSS PIR1, TXIF       ; wait until TX buffer is empty
    GOTO  SendByte
    MOVWF TXREG            ; send byte in W
    RETURN

SendPacket:
    MOVLW 0xAA             ; header 1
    CALL  SendByte
    MOVLW 0x55             ; header 2
    CALL  SendByte
    MOVF  SEQ,W
    CALL  SendByte
    MOVF  O2,W
    CALL  SendByte
    MOVF  FAN,W
    CALL  SendByte
    MOVF  FLAGS,W
    CALL  SendByte
    MOVF  SEQ,W            ; CHK = SEQ ^ O2 ^ FAN ^ FLAGS
    XORWF O2,W
    XORWF FAN,W
    XORWF FLAGS,W
    CALL  SendByte
    INCF  SEQ,F            ; next packet number
    RETURN

;---------- Receive: 5 bytes (call from main loop) ----------
ParseRX:
    BTFSS RCSTA, OERR      ; overrun error?
    GOTO  ReadRX
    BCF   RCSTA, CREN      ; clear OERR by toggling CREN
    BSF   RCSTA, CREN
ReadRX:
    BTFSS PIR1, RCIF       ; is a new byte available?
    RETURN
    MOVF  RCREG,W
    MOVWF RX_BYTE
    MOVF  RX_STATE,W       ; jump to the current state
    XORLW 0
    BTFSC STATUS,Z
    GOTO  St0
    MOVF  RX_STATE,W
    XORLW 1
    BTFSC STATUS,Z
    GOTO  St1
    MOVF  RX_STATE,W
    XORLW 2
    BTFSC STATUS,Z
    GOTO  St2
    MOVF  RX_STATE,W
    XORLW 3
    BTFSC STATUS,Z
    GOTO  St3
    GOTO  St4

St0:                       ; wait for 0xAA
    MOVF  RX_BYTE,W
    XORLW 0xAA
    BTFSS STATUS,Z
    RETURN                 ; not 0xAA: stay in state 0
    MOVLW 1
    MOVWF RX_STATE
    RETURN
St1:                       ; wait for 0x55
    MOVF  RX_BYTE,W
    XORLW 0x55
    BTFSS STATUS,Z
    GOTO  RxReset          ; wrong header: restart
    MOVLW 2
    MOVWF RX_STATE
    RETURN
St2:                       ; store CMD
    MOVF  RX_BYTE,W
    MOVWF RX_CMD
    MOVLW 3
    MOVWF RX_STATE
    RETURN
St3:                       ; store VAL
    MOVF  RX_BYTE,W
    MOVWF RX_VAL
    MOVLW 4
    MOVWF RX_STATE
    RETURN
St4:                       ; verify CHK
    MOVF  RX_CMD,W
    XORWF RX_VAL,W
    XORWF RX_BYTE,W        ; result is 0 if packet is valid
    BTFSS STATUS,Z
    GOTO  RxReset          ; bad checksum: drop packet
    MOVLW 1
    MOVWF CMD_READY        ; main loop executes RX_CMD / RX_VAL
RxReset:
    CLRF  RX_STATE         ; back to waiting for header
    RETURN

;---------- Init ----------
Init:
    ; ---------- clear outputs and variables ----------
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

    ; ---------- Bank 1: direction and setup registers ----------
    BSF   STATUS, RP0

    MOVLW b'00000001'      ; RA0 = input (potentiometer)
    MOVWF TRISA
    MOVLW b'00000001'      ; RB0 = input (button), others output
    MOVWF TRISB
    MOVLW b'11111011'      ; RC2 = output (PWM), RC6/RC7 = 1 (UART)
    MOVWF TRISC
    CLRF  TRISD            ; PORTD = all outputs (alarm LED on RD0)

    MOVLW b'00001110'      ; ADFM=0 (left justified), only AN0 analog
    MOVWF ADCON1

    MOVLW d'25'            ; 9600 baud at 4 MHz with BRGH=1
    MOVWF SPBRG
    MOVLW b'00100100'      ; TXEN=1, BRGH=1
    MOVWF TXSTA

    MOVLW d'255'           ; PWM period (about 3.9 kHz)
    MOVWF PR2

    MOVLW b'11000111'      ; Timer0: internal clock, prescaler 1:256
    MOVWF OPTION_REG

    ; ---------- Bank 0: enable the modules ----------
    BCF   STATUS, RP0

    MOVLW b'10010000'      ; SPEN=1, CREN=1
    MOVWF RCSTA

    MOVLW b'01000001'      ; ADC: Fosc/8, channel AN0, ADON=1
    MOVWF ADCON0

    CLRF  CCPR1L           ; fan off at start
    MOVLW b'00001100'      ; CCP1 in PWM mode
    MOVWF CCP1CON
    MOVLW b'00000100'      ; Timer2 ON, prescaler 1:1
    MOVWF T2CON

    CLRF  TMR0
    BCF   INTCON, T0IF     ; clear old flag
    MOVLW b'10100000'      ; GIE=1, T0IE=1
    MOVWF INTCON
    RETURN

    END