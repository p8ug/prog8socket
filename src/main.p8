;
; Minimal example of the socket library: connect to the nettestd echo
; service, send a line, print what comes back, close.
;
;   python3 tools/nettestd.py        (on the host)
;
%zeropage basicsafe
%import textio
%import net_platform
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

        ubyte fd = socket.create(socket.SOCK_STREAM)
        if not socket.connect(fd, cfg.server, cfg.port) {
            txt.print("connect failed: ")
            txt.print(socket.strerror(socket.errno))
            txt.nl()
            void socket.close(fd)
            return
        }
        txt.print("connected\n")

        ; protocol text is ASCII: write it as iso: strings
        void socket.send_string(fd, iso:"ECHO\n")
        str reply = "?" * 80
        void socket.recv_line(fd, reply, len(reply) - 1)     ; "OK ECHO"

        void socket.send_string(fd, iso:"hello from the c64!\n")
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
