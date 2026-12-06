HDR = bytes([0xAA, 0x55])
CMD_FAN   = 0x01   # set fan speed
CMD_RESET = 0x02   # clear alarm

def chk(data):
    # XOR of all bytes (same algorithm as the PIC)
    c = 0
    for b in data:
        c ^= b
    return c

def build_cmd(cmd, val):
    # PC -> PIC (5 bytes): AA 55 CMD VAL CHK
    return HDR + bytes([cmd, val, cmd ^ val])

def build_telemetry(seq, o2, fan, flags):
    # PIC -> PC (7 bytes), used only for testing without the PIC
    body = bytes([seq, o2, fan, flags])
    return HDR + body + bytes([chk(body)])

def parse_telemetry(buf):
    # buf is a bytearray filled by the serial reader
    while len(buf) >= 7:
        if buf[0] == 0xAA and buf[1] == 0x55 and chk(buf[2:6]) == buf[6]:
            seq, o2, fan, flags = buf[2:6]
            del buf[:7]                    # remove the valid packet
            return {"seq": seq, "o2": o2, "fan": fan,
                    "button": flags & 1,           # bit0: emergency button
                    "alarm": (flags >> 1) & 1,     # bit1: alarm on
                    "manual": (flags >> 2) & 1}    # bit2: manual mode
        del buf[0]                         # bad frame: resync by 1 byte
    return None                            # not enough bytes yet