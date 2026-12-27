"""End to end: starts the app binary in bridge mode with a test folder, plays an add-on, checks the published state.
python3 -I scripts/test_bridge_app.py <FuturesAI binary> <empty folder>"""
import base64, json, os, socket, struct, subprocess, sys, time
app, home = sys.argv[1], sys.argv[2]; port = 48999
base = json.loads(subprocess.run([os.path.join(os.path.dirname(app), "futures-cli"), "default-settings"], capture_output=True, text=True).stdout)
base.update(source="bridge", bridgePort=port); json.dump(base, open(home + "/settings.json", "w"))
p = subprocess.Popen([app], env={**os.environ, "FUTURES_HOME": home})
def state(): return next(m for m in json.load(open(home + "/state.json"))["markets"] if m["symbol"] == "GC")
def connect(token):
    for _ in range(40):
        try: s = socket.create_connection(("127.0.0.1", port), 2); break
        except OSError: time.sleep(.25)
    s.sendall(f"GET / HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: {base64.b64encode(os.urandom(16)).decode()}\r\nSec-WebSocket-Version: 13\r\n\r\n".encode())
    assert b" 101 " in s.recv(4096); return s
def send(s, o):
    d = json.dumps(o).encode(); k = os.urandom(4); n = len(d)
    s.sendall(b"\x81" + (bytes([128 | n]) if n < 126 else b"\xfe" + struct.pack(">H", n) if n < 65536 else b"\xff" + struct.pack(">Q", n)) + k + bytes(c ^ k[i % 4] for i, c in enumerate(d)))
try:
    for _ in range(40):
        if os.path.exists(home + "/bridge-token"): break
        time.sleep(.25)
    s = connect(None); now = time.time_ns
    send(s, {"type": "hello", "token": open(home + "/bridge-token").read(), "source": "Test add-on", "symbol": "GC", "contract": "GCTEST", "tick": .1, "delayed": False, "mbo": True})
    book = [["o", now(), "A", str(i), "B" if i < 50 else "A", round(1000 - (i + 1) * .1, 1) if i < 50 else round(1000 + (i - 49) * .1, 1), 200 if i in (10, 30, 45, 60, 75, 95) else 5] for i in range(100)]
    send(s, {"type": "batch", "seq": 0, "events": book + [["s", now()]]})
    for q in range(1, 25): send(s, {"type": "batch", "seq": q, "events": [["t", now(), 1000.1, 2, "B"], ["t", now(), 999.9, 1, "S"]]}); time.sleep(.15)
    time.sleep(1); g = state(); print(g["source"]["provider"], g["price"], [l["price"] for l in g["sellLiquidity"]], [l["price"] for l in g["buyLiquidity"]], g["pressure"][0]["buy"], g["pressure"][0]["sell"], g["quality"])
    assert g["price"] == 999.9 and len(g["sellLiquidity"]) == 3 and g["pressure"][0]["buy"] == 48 and g["pressure"][0]["sell"] == 24
    assert all(l["size"] == 200 for l in g["sellLiquidity"] + g["buyLiquidity"]) and not g["quality"]["ok"] and "scenario" not in g # under 60 minutes of history
    s.close(); time.sleep(1.5); g = state(); print("after disconnect:", g["quality"]["reasons"], len(g["sellLiquidity"])); assert g["sellLiquidity"] == [] and any("انفصلت" in r for r in g["quality"]["reasons"])
    print("bridge ok")
finally: p.terminate(); p.wait(10)
