let socket = net.listen("127.0.0.1", 0)?
print $socket.port
socket.close()
