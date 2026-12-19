;
; filelog for the C64 with Meatloaf on a C64 Ultimate: the lines go to the
; test server (cfg.server, cfg.port) as "LOG <text>" over a TCP connection
; of the Ultimate's UCI (socket_uci_hw), beside the Meatloaf driver under
; test.  The server prints them as "[c64] text".  The file name is not
; used.  Without a UCI there is no log.
;

%import strings
%import socket_uci_hw

filelog_platform {
    %option ignore_unused

    ubyte handle
    bool connected

    ; the line, "LOG <text>" and a LF (ascii)
    str buffer = "?" * 140

    sub start(uword name) -> bool {
        connected = false
        if not socket_uci_hw.detect()
            return false
        return connect()
    }

    sub connect() -> bool {
        connected = false
        if not socket_uci_hw.open_socket(socket_uci_hw.NET_CMD_OPEN_TCP, cfg.server, cfg.port)
            return false
        handle = socket_uci_hw.data[0]
        connected = true
        return true
    }

    ; send text as a LOG line: false when it failed (twice: one reconnect,
    ; the server closes a connection that was idle for a minute)
    sub append(uword name, uword text) -> bool {
        void strings.copy(iso:"LOG ", buffer)
        void strings.ncopy(text, &buffer + 4, len(buffer) - 6)
        ubyte n = strings.length(buffer)
        buffer[n] = $0a
        n++
        repeat 2 {
            if connected or connect() {
                if socket_uci_hw.write_socket(handle, buffer, n) == n
                    return true
                void socket_uci_hw.close_socket(handle)
                connected = false
            }
        }
        return false
    }
}
