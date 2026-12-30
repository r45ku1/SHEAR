"""xclose.py <window id>: asks a window to close as the cross in its title bar does (WM_DELETE_WINDOW)."""
import ctypes, sys

x = ctypes.CDLL('libX11.so.6')
x.XOpenDisplay.restype = ctypes.c_void_p
x.XInternAtom.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_int]
x.XInternAtom.restype = ctypes.c_ulong
d = x.XOpenDisplay(None)
if not d:
    sys.exit('no screen')


class Client(ctypes.Structure):
    _fields_ = [('type', ctypes.c_int), ('serial', ctypes.c_ulong), ('send', ctypes.c_int), ('display', ctypes.c_void_p),
                ('window', ctypes.c_ulong), ('kind', ctypes.c_ulong), ('format', ctypes.c_int), ('data', ctypes.c_long * 5)]


class Event(ctypes.Union):
    _fields_ = [('client', Client), ('pad', ctypes.c_long * 24)]


e = Event()
w = int(sys.argv[1])
e.client.type, e.client.window, e.client.format = 33, w, 32
e.client.kind = x.XInternAtom(d, b'WM_PROTOCOLS', 0)
e.client.data[0] = x.XInternAtom(d, b'WM_DELETE_WINDOW', 0)
x.XSendEvent.argtypes = [ctypes.c_void_p, ctypes.c_ulong, ctypes.c_int, ctypes.c_long, ctypes.c_void_p]
x.XSendEvent(d, w, 0, 0, ctypes.byref(e))
x.XSync(ctypes.c_void_p(d), 0)
