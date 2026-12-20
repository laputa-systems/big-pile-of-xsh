import socket, time, sys
def recv_until(sock, needle, timeout=5):
    sock.settimeout(timeout); data=b""
    while needle not in data:
        chunk=sock.recv(65536)
        if not chunk: break
        data+=chunk
    return data
def connect(port):
    s=socket.create_connection(("127.0.0.1",port),timeout=3)
    recv_until(s,b"\r\n")
    s.sendall(b'CONNECT {"verbose":false,"pedantic":false,"user":"","pass":"","name":"bench","lang":"python","version":"0","headers":false}\r\n')
    s.sendall(b'PING\r\n'); recv_until(s,b"PONG\r\n")
    return s
port=int(sys.argv[1]); N=int(sys.argv[2])
s=connect(port)
s.sendall(b'SUB bench 1\r\n')
time.sleep(0.2)
t0=time.monotonic()
for i in range(N):
    s.sendall(f'PUB bench {len(str(i))}\r\n{i}\r\n'.encode())
# count deliveries
got=0; buf=b""
s.settimeout(5)
while got < N:
    try: chunk=s.recv(65536)
    except Exception: break
    if not chunk: break
    buf+=chunk
    got=buf.count(b'\r\n')
    # each MSG has 2 CRLFs; count headers
    got=buf.count(b'MSG bench')
print(f"published={N} deliveries_seen={got} elapsed={time.monotonic()-t0:.3f}s")
s.close()
