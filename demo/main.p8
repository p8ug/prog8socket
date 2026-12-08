;
; Minimal example of the socket library: connect to the nettestd echo
; service, send a line, print what comes back, close.
;
;   python3 tools/nettestd.py        (on the host)
;
%zeropage basicsafe
%import textio
%import socket_platform
%import nettest_config

main {
    sub start() {
        txt.lowercase()

        if not socket.init() {
            txt.print("no network: ")
            txt.print(socket.strerror(socket.errno))
            txt.nl()
            return
        }
        defer socket.close_all()            ; on every way out, also sys.exit()

        ubyte fd = socket.create(socket.SOCK_STREAM)
        if not socket.connect(fd, cfg.server, cfg.port) {
            txt.print("connect failed: ")
            txt.print(socket.strerror(socket.errno))
            txt.nl()
            return
        }
        txt.print("connected\n")

        ; protocol text is ASCII: write it as iso: strings.  End lines with
        ; \x0a: \n is the target's newline, CR (13) on the Commodores
        void socket.send_string(fd, iso:"ECHO\x0a")
        str reply = "?" * 80
        void socket.recv_line(fd, reply, len(reply) - 1)     ; "OK ECHO"

        void socket.send_string(fd, iso:"hello from the c64!\x0a")
        if socket.recv_line(fd, reply, len(reply) - 1) != socket.SOCKET_ERROR {
            socket.to_petscii(reply, reply)
            txt.print("echo: ")
            txt.print(reply)
            txt.nl()
        } else {
            txt.print("no echo: ")
            txt.print(socket.strerror(socket.errno))
            txt.nl()
        }

        void socket.close(fd)
        txt.print("closed\n")
    }
}
