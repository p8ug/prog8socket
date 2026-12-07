%zeropage basicsafe

;%import netdrv_uci
%import socket_uci
%import textio

main {
;    bool debug = true
    bool debug = false
    str hostname = "192.168.70.10"

    sub start() {
        bool connected = false      ; connected state of socket
        bool opened = false         ; flag if we have opened a socket
        ubyte sockfd
        uword bytes_read

        ; turn on lowercase
        txt.lowercase()

        ; load the library
        if net.load()
            txt.print(net.msg.load_ok)
        else
            txt.print(net.msg.load_fail)

        ; configure sockaddr0
        socket.sockaddr0.addr = hostname
        socket.sockaddr0.port = 8056

        ; create a socket
        sockfd = socket.create()

        ; connect to host/port in sockaddr
        uword handle = socket.connect(sockfd)
        connected = handle != net.NET_ERROR
        if connected {
            sockfd = lsb(handle)
            txt.print("connected\n")
            opened = true
        } else {
            txt.print("connection failed\n")
            txt.print_uwhex(handle, true)
            txt.nl()
        }

        if connected {
            txt.print("sending data\n")
            socket.send_byte(sockfd, $0a)
            socket.send_byte(sockfd, $0d)
            socket.send_string(sockfd, iso:"hello server!")
            socket.send_byte(sockfd, $0a)
            socket.send_byte(sockfd, $0d)


            txt.print("before read\n")

            ; ask for data, see if that changes the flags
;            bytes_read = socket.recv(sockfd, net.MAX_SOCKET_READ)
            bytes_read = socket.recv(sockfd, 2048)
            txt.print("bytes_read: ")
            txt.print_uw(bytes_read)
            txt.nl()

            ubyte i
            ; $ffff (signed value: -1) means nothing read.
            if bytes_read == net.NET_NODATA {
                txt.print(" [no data] ")
            } else if bytes_read == net.NET_ERROR {
                txt.print("read error\n")
            } else if bytes_read == net.NET_CLOSED {
                txt.print("closed by host\n")
                connected = false
            } else {
;                for i in 0 to 10 {
;                    txt.print_ubhex(net.uii_data[i], false)
;                    txt.spc()
;                }
;                txt.nl()
;                for i in 2 to 30 {
;                    if net.uii_data[i] == $00
;                        break
;                    txt.chrout(net.uii_data[i])
;                }
            }

            txt.nl()

            repeat 10 {
                if net.status_reg != $00 {
                    txt.print("no data?\n")
                }
                txt.chrout('x')
            }


            ; try some read benchmarking...
            cbm.SETTIM(0,0,0)

            long size
            bool reading = true
            while reading {
                bytes_read = socket.recv(sockfd, 800)
                if bytes_read == net.NET_NODATA {
                    txt.print(" [no data] ")
                    reading = false
                } else if bytes_read == net.NET_ERROR {
                    txt.print("read error\n")
                    reading = false
                } else if bytes_read == net.NET_CLOSED {
                    txt.print("closed by host\n")
                    reading = false
                } else if bytes_read != 800 {
                    txt.print("\nshort read: ")
                    txt.print_uw(bytes_read)
                    txt.nl()
                    reading = false
                    size += bytes_read
                } else {
                    size += bytes_read
                    txt.chrout('.')
                }
            }
            txt.nl()
            txt.print("\njiffies: ")
            txt.print_uw(cbm.RDTIM16())
            txt.nl()
            txt.print("size: ")
            txt.print_l(size)
            txt.nl()
        }

    ; debug off
    debug = false
    if opened {
        txt.print("closing socket/connection\n")
        void socket.close(sockfd)
    }
    txt.print("status: ")
    txt.print(socket.status(sockfd))
    txt.nl()

    txt.print("final status\n")

    ; don't exit
    repeat {}
    }
}
