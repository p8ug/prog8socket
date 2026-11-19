%import strings
%import textio
%import lib

net {
    %option ignore_unused

    ; user friendly messages
    sub msg() {
        str load_ok      = "uci found.\n"
        str load_fail    = "uci not found\n"
    }

    ; just return detect status.
    sub load() -> bool {
        return detect()
    }

    const ubyte NET_CMD_GET_INTERFACE_COUNT = $02
    const ubyte NET_CMD_GET_IP_ADDRESS      = $05
    const ubyte NET_CMD_TCP_SOCKET_CONNECT  = $07
    const ubyte NET_CMD_UDP_SOCKET_CONNECT  = $08
    const ubyte NET_CMD_SOCKET_CLOSE        = $09
    const ubyte NET_CMD_SOCKET_READ         = $10
    const ubyte NET_CMD_SOCKET_WRITE        = $11

    const ubyte TARGET_NETWORK  = $03
    const uword DATA_QUEUE_SZ   = 896
    const uword STATUS_QUEUE_SZ = 256
    ; max readdata() size
    const uword MAX_SOCKET_READ = DATA_QUEUE_SZ - 4

    ; registers
    &ubyte control_reg      = $df1c
    &ubyte status_reg       = $df1c
    &ubyte cmd_data_reg     = $df1d
    &ubyte id_reg           = $df1d
    &ubyte recv_data_reg    = $df1e
    &ubyte status_data_reg  = $df1f

    ; command register (write)
    const ubyte CMD_CLR_ERR             = 8   ; bit 3
    const ubyte CMD_ABORT               = 4   ; bit 2
    const ubyte CMD_DATA_ACK            = 2   ; bit 1
    const ubyte CMD_PUSH_CMD            = 1   ; bit 0

    ; status register (read)
    const ubyte STAT_DATAWAITING        = 128 ; bit 7
    const ubyte STAT_STATUSDATAWAITING  = 64  ; bit 6
    const ubyte STAT_STATE1             = 32  ; bit 5
    const ubyte STAT_STATE0             = 16  ; bit 4
    const ubyte STAT_ERROR              = 8   ; bit 3
    const ubyte STAT_ABORT_PENDING      = 4   ; bit 2
    const ubyte STAT_DATA_ACK           = 2   ; bit 1
    const ubyte STAT_CMD_BUSY           = 1   ; bit 0
    ; state1/0 bits:
    ; 00: Idle
    ; 01: Command Busy
    ; 10: Data Last
    ; 11: Data More
    const ubyte STATE_IS_IDLE           = $00
    const ubyte STATE_IS_CMD_BUSY       = $10
    const ubyte STATE_IS_DATA_LAST      = $20
    const ubyte STATE_IS_DATA_MORE      = $30

    ; error
    const uword NET_CLOSED              = $fffd
    const uword NET_ERROR               = $fffe
    const uword NET_NODATA              = $ffff

    ; global variables
    uword uii_cmdbuf = memory("uiicmd", 256, 256)
    uword uii_data = memory("uiidata", DATA_QUEUE_SZ * 2, 256)
    uword uii_status = memory("uiistatus", STATUS_QUEUE_SZ, 256)
    ubyte uii_target
    ubyte savetarget

    ; abort anything in process
    sub abort() {
        ; request abort
        control_reg = CMD_ABORT
        ; if we are good return immediately.
        if isclear() return

        ; give the Ultimate software a few ms to respond
        repeat 20 {
            sys.wait(1)
            if isclear() break
        }
    }

    ; acknowledge received data
    sub accept() {
        uword timeout = 0
        ; acknowledge we have read the data
        control_reg = CMD_DATA_ACK
        while (status_reg & STAT_DATA_ACK) != 0 {
            timeout++
            if timeout == 5000 break
        }
    }

    ; try to detect uci
    sub detect() -> bool {
        bool found = false

        if (id_reg & $7f) == $49 {
            abort()
            found = true
        }
        return found
    }

    ; check for cmd_busy condition
    sub isbusy() -> bool {
        return ((status_reg & (STAT_STATE0|STAT_STATE1)) == STATE_IS_CMD_BUSY)
    }

    ; check for no abort pending flag and state is idle
    sub isclear() -> bool {
        return status_reg & STAT_ABORT_PENDING == $00 and isidle()
    }

    ; check if we have state of data last
    sub isdatalast() -> bool {
        return ((status_reg & (STAT_STATE0|STAT_STATE1)) == STATE_IS_DATA_LAST)
    }

    ; check if we have state of data more
    sub isdatamore() -> bool {
        return ((status_reg & (STAT_STATE0|STAT_STATE1)) == STATE_IS_DATA_MORE)
    }

    ; check if we have data available
    sub isdatawaiting() -> bool {
        return ((status_reg & STAT_DATAWAITING) == STAT_DATAWAITING)
    }

    ; check for an error
    sub iserror() -> bool {
        return ((status_reg & STAT_ERROR) == STAT_ERROR)
    }

    ; check for state machine bits to both be off
    sub isidle() -> bool {
        return status_reg & (STAT_STATE0|STAT_STATE1) == STATE_IS_IDLE
    }

    ; check if we have status data available
    sub isstatusdatawaiting() -> bool {
        return ((status_reg & STAT_STATUSDATAWAITING) == STAT_STATUSDATAWAITING)
    }

    ; read data
    ; can read up to data_queue_sz (896)
    sub readdata() -> uword {
        uword i = 0

        ; avoid reading past the buffer size
        while isdatawaiting() and i < DATA_QUEUE_SZ {
            uii_data[i] = recv_data_reg
            i++
        }
        uii_data[i] = 0
        return i
    }

    ; read status data
    sub readstatus() -> ubyte {
        ubyte i = 0

        while isstatusdatawaiting() {
            uii_status[i] = status_data_reg
            i++
            ; truncate at last possible byte of buffer
            if i==255 break
        }
        uii_status[i] = 0
        return i
    }

    ; set target of the commands
    sub settarget(ubyte target) {
        uii_target = target
    }

    ; check if command succeeded
    sub success() -> bool {
        return (uii_status[0] == '0') and (uii_status[1] == '0')
    }

    ; send the command
    sub sendcommand(uword buffer, ubyte count) -> bool {
        bool cmdsent = false
        ubyte i

        buffer[0] = uii_target

        ; make sure the state machine is idle before sending a command
        if not isidle() {
            ubyte tries = 0
            while not isclear() {
                if isdatamore() or isdatalast() {
                    void readdata()
                    void readstatus()
                    accept()
                } else {
                    abort()
                }
                tries++
                if tries == 10
                    return false
            }
        }

        ubyte retries = 0
        while not cmdsent {
            i = 0
            repeat count {
                cmd_data_reg = buffer[i]
                i++
            }

            ; send push command
            control_reg = CMD_PUSH_CMD

            if iserror() {
                control_reg = CMD_CLR_ERR
                retries++
                if retries == 3
                    return false
            } else {
                while isbusy() {}
                cmdsent = true
            }
        }
        return cmdsent
    }

    ; connect via tcp or udp
    sub connect(str host, uword port, ubyte cmd) -> uword {
        ubyte size = strings.length(host)
        ; catch hostname size that won't fit uii_cmdbuf
        if size > 250 return NET_ERROR

        savetarget = uii_target

        uii_cmdbuf[0] = $00
        uii_cmdbuf[1] = cmd
        uii_cmdbuf[2] = lsb(port)
        uii_cmdbuf[3] = msb(port)

        ubyte i = 0
        repeat size {
            uii_cmdbuf[i+4] = host[i]
            i++
        }
        uii_cmdbuf[i+4] = $00

        ; issue network command
        settarget(TARGET_NETWORK)
        if not sendcommand(uii_cmdbuf, size + 5) {
            uii_target = savetarget
            return NET_ERROR
        }

        uword n = readdata()
        void readstatus()
        accept()

        ; restore previous target
        uii_target = savetarget

        if n == 0 or not success()
            return NET_ERROR
        return uii_data[0]
    }

    ; connect via tcp
    sub tcpconnect(str host, uword port) -> uword {
        return connect(host, port, NET_CMD_TCP_SOCKET_CONNECT)
    }

    sub socketclose(ubyte socketid) -> uword {
        savetarget = uii_target

        uii_cmdbuf[0] = $00
        uii_cmdbuf[1] = NET_CMD_SOCKET_CLOSE
        uii_cmdbuf[2] = socketid

        ; issue network command
        settarget(TARGET_NETWORK)
        if not sendcommand(uii_cmdbuf, $03) {
            uii_target = savetarget
            return NET_ERROR
        }

        void readdata()
        void readstatus()
        accept()

        ; restore previous target
        uii_target = savetarget

        if not success()
            return NET_ERROR
        return 0
    }

    ; reads from socket into uii_data buffer
    sub socketread(ubyte socketid, uword length) -> uword {
        savetarget = uii_target

        ; don't exceed UCI max data queue size
        if length > MAX_SOCKET_READ {
            length = MAX_SOCKET_READ
        }

        uii_cmdbuf[0] = $00
        uii_cmdbuf[1] = NET_CMD_SOCKET_READ
        uii_cmdbuf[2] = socketid
        uii_cmdbuf[3] = lsb(length)
        uii_cmdbuf[4] = msb(length)

        ; issue network command
        settarget(TARGET_NETWORK)
        if not sendcommand(uii_cmdbuf, $05) {
            uii_target = savetarget
            return NET_ERROR
        }

        uword n = readdata()
        void readstatus()
        accept()
        uii_target = savetarget

        ; check whether the socket was closed first
        ; before checking the header length
        if uii_status[0] == '0' and uii_status[1] == '1'
            return NET_CLOSED
        ; no 2-byte length header means nothing read
        ; return an error
        if n < 2
            return NET_ERROR
        ; return amount of data read from first two bytes of buffer.
        return mkword(uii_data[1], uii_data[0])
    }

    ; write length bytes from buff to socketid
    ; max 252 bytes (255-3 bytes of uii_cmdbuf structure)
    sub socketwrite(ubyte socketid, uword buff, ubyte length) -> uword {
        savetarget = uii_target

        ubyte i

        uii_cmdbuf[0] = $00
        uii_cmdbuf[1] = NET_CMD_SOCKET_WRITE
        uii_cmdbuf[2] = socketid

        ; check for zero length write attempt
        if length == 0
            return 0
        ; cap at 252 bytes
        if length > 252
            length = 252
        for i in 0 to length-1 {
            uii_cmdbuf[i+3] = buff[i]
        }

        ; issue network command
        settarget(TARGET_NETWORK)
        if not sendcommand(uii_cmdbuf, $03 + length) {
            uii_target = savetarget
            return NET_ERROR
        }

        uword n = readdata()
        void readstatus()
        accept()

        ; restore previous target
        uii_target = savetarget

        if n < 2 or not success()
            return 0

        return mkword(uii_data[1], uii_data[0])
    }

    ; convenience function to write a null terminated string
    sub socketwritestr(ubyte socketid, uword buff) {
        void socketwrite(socketid, buff, strings.length(buff))
    }
}
