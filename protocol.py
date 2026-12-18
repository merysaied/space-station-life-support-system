import serial
import threading
import time
from serial.tools import list_ports

HDR = bytes([0xAA, 0x55])

CMD_FAN   = 0x01   # set fan speed (manual mode)
CMD_RESET = 0x02   # clear alarm and button latch
CMD_AUTO  = 0x03   # back to automatic fan mode

STATE_NAMES = {0: "Normal", 1: "Warning", 2: "Emergency"}


def available_ports():
    # list of COM port names found on this computer (for the GUI port selector)
    return [p.device for p in list_ports.comports()]


def chk(data):
    # XOR of all bytes (same algorithm as the PIC)
    c = 0
    for b in data:
        c ^= b
    return c


def build_cmd(cmd, val=0):
    # PC -> PIC (5 bytes): AA 55 CMD VAL CHK
    return HDR + bytes([cmd, val, cmd ^ val])


def build_telemetry(seq, o2, co2, fan, flags):
    # PIC -> PC (8 bytes), used only for testing without the PIC
    body = bytes([seq, o2, co2, fan, flags])
    return HDR + body + bytes([chk(body)])


def parse_telemetry(buf):
    # buf is a bytearray filled by the serial reader
    # FLAGS: bit0 button, bit1 alarm, bit2 manual, bit3-4 state, bit5 buzzer muted
    while len(buf) >= 8:
        if buf[0] == 0xAA and buf[1] == 0x55 and chk(buf[2:7]) == buf[7]:
            seq, o2, co2, fan, flags = buf[2:7]
            del buf[:8]                              # remove the valid packet
            state = (flags >> 3) & 0x03
            return {"seq": seq, "o2": o2, "co2": co2, "fan": fan,   # co2: no sensor any more, always 0
                    "button": flags & 1,
                    "alarm": (flags >> 1) & 1,
                    "manual": (flags >> 2) & 1,
                    "muted": (flags >> 5) & 1,
                    "state": state,                  # 0 Normal, 1 Warning, 2 Emergency
                    "state_name": STATE_NAMES.get(state, "?")}
        del buf[0]                                   # bad frame: resync by 1 byte
    return None                                      # not enough bytes yet


class Link:
    TIMEOUT = 1.0   # seconds without a packet = connection lost

    def __init__(self, port, baud=9600):
        try:
            self.ser = serial.Serial(port, baud, timeout=0.1)
        except (serial.SerialException, OSError) as e:
            raise ConnectionError("Cannot open " + str(port) + ": " + str(e))
        self.buf = bytearray()
        self.last = None            # last valid packet
        self.last_time = 0.0        # time of last valid packet
        self.last_seq = None
        self.received = 0           # valid packets
        self.lost = 0               # missing packets (from seq gaps)
        self.error = None           # text of the last serial error
        self.running = True
        self.lock = threading.Lock()
        threading.Thread(target=self._run, daemon=True).start()

    def _run(self):
        while self.running:
            try:
                data = self.ser.read(64)
            except (serial.SerialException, OSError) as e:
                self.error = "Serial error: " + str(e)   # cable removed or port closed
                self.running = False
                break
            if not data:
                continue
            self.buf.extend(data)
            while True:
                pkt = parse_telemetry(self.buf)
                if pkt is None:
                    break
                with self.lock:
                    if self.last_seq is not None:
                        # seq wraps after 255
                        self.lost += (pkt["seq"] - self.last_seq - 1) & 0xFF
                    self.last_seq = pkt["seq"]
                    self.last = pkt
                    self.last_time = time.time()
                    self.received += 1

    def get(self):
        # returns the last packet (or None)
        with self.lock:
            return self.last

    def connected(self):
        with self.lock:
            return self.running and (time.time() - self.last_time) < self.TIMEOUT

    def send(self, cmd, val=0):
        # returns True if the command was written
        try:
            self.ser.write(build_cmd(cmd, val))
            return True
        except (serial.SerialException, OSError) as e:
            self.error = "Send error: " + str(e)
            return False

    def set_fan(self, value):
        return self.send(CMD_FAN, max(0, min(255, int(value))))

    def reset_alarm(self):
        return self.send(CMD_RESET, 0)

    def auto_mode(self):
        return self.send(CMD_AUTO, 0)

    def close(self):
        self.running = False
        try:
            self.ser.close()
        except (serial.SerialException, OSError):
            pass


if __name__ == "__main__":
    # quick test: python protocol.py COM6
    import sys
    if len(sys.argv) < 2:
        print("Ports found:", available_ports())
        print("Usage: python protocol.py COM6")
        sys.exit(0)
    try:
        link = Link(sys.argv[1])
    except ConnectionError as e:
        print(e)
        sys.exit(1)
    try:
        while True:
            p = link.get()
            if p and link.connected():
                print(p, "lost:", link.lost)
            else:
                print(link.error or "Connection lost / waiting...")
            time.sleep(0.5)
    except KeyboardInterrupt:
        link.close()