import json
import math
import os
import sys
import threading
import time
import webbrowser
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler

from protocol import Link, available_ports

PORT_HTTP = 8000


class DemoLink:
    # fake PIC for testing the dashboard without hardware (python server.py --demo)
    def __init__(self):
        self.t0 = time.time()
        self.received = 0
        self.lost = 0
        self.error = None
        self.seq = 0
        self.latch = False
        self.manual = False
        self.muted = False
        self.fan_man = 0
        self.last = None
        self.running = True
        threading.Thread(target=self._run, daemon=True).start()

    def _run(self):
        while self.running:
            t = time.time() - self.t0
            o2 = max(0, min(255, int(150 + 105 * math.cos(t / 12))))
            if self.latch or o2 < 100:
                state = 2
            elif o2 < 180:
                state = 1
            else:
                state = 0
            fan = (60, 160, 255)[state]
            if self.manual and state != 2:
                fan = self.fan_man
            flags = (1 if self.latch else 0) | ((1 if state == 2 else 0) << 1) \
                | ((1 if self.manual else 0) << 2) | (state << 3) \
                | ((1 if self.muted else 0) << 5)
            self.last = {"seq": self.seq, "o2": o2, "co2": 0, "fan": fan,
                         "button": flags & 1, "alarm": (flags >> 1) & 1,
                         "manual": (flags >> 2) & 1, "muted": (flags >> 5) & 1,
                         "state": state,
                         "state_name": ("Normal", "Warning", "Emergency")[state]}
            self.seq = (self.seq + 1) & 0xFF
            self.received += 1
            time.sleep(0.065)

    def get(self):
        return self.last

    def connected(self):
        return True

    def set_fan(self, v):
        self.manual = True
        self.fan_man = max(0, min(255, int(v)))
        return True

    def reset_alarm(self):
        self.latch = False
        return True

    def auto_mode(self):
        self.manual = False
        return True

    def close(self):
        self.running = False


def make_handler(link, port_name, demo, page_path):
    class Handler(BaseHTTPRequestHandler):
        def _send(self, code, body, ctype):
            self.send_response(code)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            if self.path in ("/", "/index.html"):
                with open(page_path, "rb") as f:
                    self._send(200, f.read(), "text/html; charset=utf-8")
            elif self.path.startswith("/api/telemetry"):
                data = {"connected": link.connected(), "packet": link.get(),
                        "received": link.received, "lost": link.lost,
                        "error": link.error, "port": port_name, "demo": demo}
                self._send(200, json.dumps(data).encode(), "application/json")
            else:
                self._send(404, b"not found", "text/plain")

        def do_POST(self):
            if self.path != "/api/cmd":
                self._send(404, b"not found", "text/plain")
                return
            try:
                n = int(self.headers.get("Content-Length", 0))
                req = json.loads(self.rfile.read(n) or b"{}")
                cmd = req.get("cmd")
                if cmd == "fan":
                    ok = link.set_fan(req.get("value", 0))
                elif cmd == "reset":
                    ok = link.reset_alarm()
                elif cmd == "auto":
                    ok = link.auto_mode()
                else:
                    ok = False
            except (ValueError, TypeError):
                ok = False
            self._send(200, json.dumps({"ok": bool(ok)}).encode(), "application/json")

        def log_message(self, *args):
            pass   # keep the terminal clean

    return Handler


def main():
    args = sys.argv[1:]
    demo = "--demo" in args
    if demo:
        link = DemoLink()
        port_name = "DEMO"
    else:
        ports = [a for a in args if not a.startswith("--")]
        if not ports:
            print("Ports found:", available_ports())
            print("Usage: python server.py COM6      (or: python server.py --demo)")
            return
        port_name = ports[0]
        try:
            link = Link(port_name)
        except ConnectionError as e:
            print(e)
            return

    page = os.path.join(os.path.dirname(os.path.abspath(__file__)), "dashboard.html")
    server = ThreadingHTTPServer(("127.0.0.1", PORT_HTTP),
                                 make_handler(link, port_name, demo, page))
    url = "http://127.0.0.1:%d" % PORT_HTTP
    print("Dashboard running at", url, "(Ctrl+C to stop)")
    webbrowser.open(url)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        link.close()
        server.server_close()


if __name__ == "__main__":
    main()