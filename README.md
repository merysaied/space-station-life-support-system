# Space Station Life Support System (AEGIS / ECLSS)

A PIC16F877A based life support monitor and controller for a space station cabin, with a live PC dashboard.

> **School project.** This is a term project for the **Introduction to Microcomputers** course
> (Eskişehir Osmangazi University, Fall 2026-27). It is a low-cost educational prototype, not a certified life support system.
> The whole PIC firmware is written in pure Assembly (PIC-AS), as the course requires.

## What it does

The system watches the cabin air and reacts like a small control unit:

1. **Senses** oxygen (O2) and carbon dioxide (CO2) levels. Two potentiometers simulate the sensors.
2. **Decides** the system state: Normal, Warning or Emergency.
3. **Acts:** it sets the ventilation fan speed (PWM) and lights a status LED.
4. **Reports** everything to the PC every ~65 ms and accepts commands from it.
5. **Emergency button:** a hardware interrupt forces Emergency immediately. The alarm stays latched until the PC sends a reset.

| State | Condition | Fan | LED |
|---|---|---|---|
| Normal | O2 high and CO2 low | slow | green (RD2) |
| Warning | O2 dropping or CO2 rising | faster | yellow (RD1) |
| Emergency | O2 very low, CO2 very high, or button | 100% | red (RD0) |

State changes use **hysteresis**, so the state does not flicker when a reading sits near a threshold.

## Course requirements covered

| Required peripheral | How it is used |
|---|---|
| Hardware UART (RC6/RC7) | Two-way link with the PC, 9600 baud, binary packets with checksum |
| Software UART (bit-banging) | Second serial channel on RD7 for a serial LCD (work in progress) |
| ADC | O2 on AN0, CO2 on AN1 (8-bit, left justified) |
| PWM (CCP1 + Timer2) | Fan speed on RC2 |
| Timer + interrupt | Timer0 interrupt sets the telemetry tick; RB0 interrupt for the emergency button; RX interrupt with a ring buffer |
| GPIO | Emergency button (input), 3 state LEDs (outputs) |

## Hardware and pin map

| Function | Pin |
|---|---|
| O2 potentiometer | RA0 (AN0) |
| CO2 potentiometer | RA1 (AN1) |
| Fan (PWM) | RC2 (CCP1) |
| Emergency button (to GND, internal pull-up) | RB0 (INT) |
| Green / Yellow / Red LED | RD2 / RD1 / RD0 (330 ohm each) |
| Software UART TX (serial LCD) | RD7 |
| Hardware UART TX / RX | RC6 / RC7 |

- Crystal: 4 MHz (XT). Programmer: PICkit or similar.
- PC link: USB-UART adapter (CP2102, FT232 or CH340) on RC6/RC7. In simulation, a virtual COM pair (com0com) with PICSimLab.

## Project files

| File | Purpose |
|---|---|
| `protocols_main.s` | PIC firmware (PIC-AS Assembly, MPLAB X) |
| `protocol.py` | Packet building/parsing and the serial `Link` class (pyserial) |
| `server.py` | Small local server: reads the PIC through `protocol.py` and serves the dashboard |
| `dashboard.html` | Live dashboard: values, charts, state, controls, packet inspector, event log |

## Communication protocol

**PIC to PC (telemetry, 8 bytes):**

```
AA 55 | SEQ | O2 | CO2 | FAN | FLAGS | CHK
```

- `CHK = SEQ ^ O2 ^ CO2 ^ FAN ^ FLAGS`
- `FLAGS`: bit0 emergency button, bit1 alarm, bit2 manual fan, bit3-4 state (00 Normal, 01 Warning, 10 Emergency)
- `SEQ` increments every packet, so the PC can count lost packets.

**PC to PIC (command, 5 bytes):**

```
AA 55 | CMD | VAL | CHK        CHK = CMD ^ VAL
```

| CMD | Meaning |
|---|---|
| `0x01` | Manual fan speed (`VAL` = 0 to 255) |
| `0x02` | Reset alarm and button latch |
| `0x03` | Back to automatic fan mode |

## How to run

**Firmware**
1. Open the project in MPLAB X (XC8 with pic-as, device PIC16F877A) and add `protocols_main.s`.
2. Build, then program the PIC (or load the `.hex` in PICSimLab).

**Dashboard**
```
pip install pyserial
python server.py --demo        # no PIC needed, simulated data
python server.py COM6          # real PIC or PICSimLab through a virtual COM port
```
The dashboard opens in the browser at `http://127.0.0.1:8000`.

## Thresholds

ADC values are 0 to 255. Current values (set in `protocols_main.s` and in `dashboard.html`, keep both the same):

| | Warning | Emergency |
|---|---|---|
| O2 | below 180 | below 100 |
| CO2 | at or above 80 | at or above 160 |

These are **temporary engineering values**. The plan is to base the CO2 limits on the NASA ISS air quality
report (CO2 limit of 3.0 mmHg, about 4000 ppm). The report has no O2 data, so the O2 limits stay an engineering choice.

## Status

| Part | Status |
|---|---|
| ADC, PWM, GPIO, Timer0, UART, emergency button interrupt, RX interrupt | Written. LEDs and button tested in PICSimLab |
| Control logic (states, hysteresis, fan) | Written, not fully tested |
| Python protocol and dashboard | Written, not tested with the real PIC yet |
| Software UART | Byte transmit routine written; LCD screen output not finished |
| Test on real hardware (breadboard) | Not done yet |

Course: Introduction to Microcomputers, Eskişehir Osmangazi University, 2026-27 Fall.
