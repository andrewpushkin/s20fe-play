# kcat.py HOST PORT FILE : append kmsgd's stream to FILE with PC timestamps until it closes.
import socket, sys, time
s = socket.create_connection((sys.argv[1], int(sys.argv[2])), timeout=10)
s.settimeout(30)
f = open(sys.argv[3], "a", buffering=1); buf = b""
while True:
    try:
        d = s.recv(65536)
    except (socket.timeout, OSError):
        d = b""
    if not d:
        f.write(time.strftime("%T") + " EOF\n"); break
    buf += d
    *lines, buf = buf.split(b"\n")
    for l in lines:
        f.write(time.strftime("%T") + " " + l.decode("utf-8", "replace") + "\n")
