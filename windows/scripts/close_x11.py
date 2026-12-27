"""Presses the close button of a window under X11: python3 scripts/close_x11.py <title>"""
import sys
from Xlib import X, display
from Xlib.protocol import event
d = display.Display(); P, D = d.intern_atom("WM_PROTOCOLS"), d.intern_atom("WM_DELETE_WINDOW")
N = d.intern_atom("_NET_WM_NAME")
def walk(w):
    t = w.get_full_property(N, X.AnyPropertyType)
    if t and bytes(t.value).decode() == sys.argv[1] and P in w.list_properties():
        w.send_event(event.ClientMessage(window=w, client_type=P, data=(32, [D, X.CurrentTime, 0, 0, 0]))); d.sync(); print("closed"); sys.exit(0)
    for c in w.query_tree().children: walk(c)
walk(d.screen().root); sys.exit("no such window")
