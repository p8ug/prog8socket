;
; soak's hook for the C64 with Meatloaf: between a connection's request
; and reading its reply (on the network device, 16) it uses a drive on the
; same bus, so that the bus changes device with a connection open and its
; reply waiting in the device.  soak_drive.p8 says which drive: Meatloaf's
; own drive 9 (this directory, make run-ml-drive-soak) or the Ultimate's
; drive 11 (demo/c64mld11, make run-ml-drive11-soak).
;
; init() sends soak_drive's first command (drive 9: "CD//", its root
; directory), scratches the file SOAKREF and writes it once: REF_SIZE
; bytes, byte i is lsb(i * 7 + 13).  Each between() then, in turn:
;
;   reads SOAKREF and compares every byte; the last one must come with EOI
;   reads the drive's status, which must start with "00"
;
; The RESULT line gets " drv <operations> drvfail <failed>".  A cycle
; whose connection was fine but whose drive operation failed counts as
; failed, with "drive ..." as the error.
;
%import strings
%import conv
%import soak_drive

soak_hook {
    %option ignore_unused

    const bool ACTIVE = true
    const ubyte DEVICE = soak_drive.DEVICE
    const ubyte LFN_DATA = 8
    const ubyte LFN_CMD = 9
    const uword REF_SIZE = 300

    const ubyte ST_TIMEOUT_READ = $02
    const ubyte ST_EOI = $40
    const ubyte ST_NO_DEVICE = $80

    str why = "?" * 40                      ; what the last failure was (ascii)
    str status = "?" * 40                   ; the drive's last status line
    str stats_buffer = "?" * 40
    uword ops
    uword fails
    bool read_turn

    sub init() -> bool {
        ops = 0
        fails = 0
        read_turn = true
        why[0] = 0
        ; the drive's directory is whatever was saved: go to a known one
        if soak_drive.cmd_root[0] != 0 {
            command(soak_drive.cmd_root)
            if not status_ok()
                return note(iso:"drive cd: ")
        }
        ; 01 files scratched, or 62 not found
        command(soak_drive.cmd_scratch)
        if status[0] == 0
            return note(iso:"drive scratch: ")

        cbm.SETNAM(strings.length(soak_drive.name_write), soak_drive.name_write)
        cbm.SETLFS(LFN_DATA, DEVICE, 2)
        void cbm.OPEN()
        cbm.CLEARST()
        void cbm.CHKOUT(LFN_DATA)
        uword i
        for i in 0 to REF_SIZE - 1
            cbm.CHROUT(pattern(i))
        ubyte st = cbm.READST()
        cbm.CLRCHN()
        cbm.CLOSE(LFN_DATA)
        if st & ST_NO_DEVICE != 0 {
            void strings.copy(iso:"drive write: no device", why)
            return false
        }
        if not read_status()
            return note(iso:"drive write: ")
        return true
    }

    sub between() -> bool {
        ops++
        bool ok
        if read_turn
            ok = read_file()
        else {
            ok = read_status()
            if not ok
                void note(iso:"drive status: ")
        }
        read_turn = not read_turn
        if not ok
            fails++
        return ok
    }

    sub stats() -> uword {
        void strings.copy(iso:" drv ", stats_buffer)
        void strings.append(stats_buffer, conv.str_uw(ops))
        void strings.append(stats_buffer, iso:" drvfail ")
        void strings.append(stats_buffer, conv.str_uw(fails))
        return stats_buffer
    }

    sub pattern(uword i) -> ubyte {
        return lsb(i * 7 + 13)
    }

    ; read SOAKREF and compare it
    sub read_file() -> bool {
        cbm.SETNAM(strings.length(soak_drive.name_read), soak_drive.name_read)
        cbm.SETLFS(LFN_DATA, DEVICE, 2)
        void cbm.OPEN()
        cbm.CLEARST()
        void cbm.CHKIN(LFN_DATA)
        bool ok = true
        uword i
        for i in 0 to REF_SIZE - 1 {
            ubyte b = cbm.CHRIN()
            ubyte st = cbm.READST()
            if st & (ST_TIMEOUT_READ | ST_NO_DEVICE) != 0 {
                ok = at(iso:"drive read: bus at ", i)
                break
            }
            if b != pattern(i) {
                ok = at(iso:"drive read: data at ", i)
                break
            }
            if i == REF_SIZE - 1 {
                if st & ST_EOI == 0
                    ok = at(iso:"drive read: no end at ", i)
            } else if st & ST_EOI != 0 {
                ok = at(iso:"drive read: short at ", i)
                break
            }
        }
        cbm.CLRCHN()
        cbm.CLOSE(LFN_DATA)
        return ok
    }

    ; send a command (petscii) and read the status it gives
    sub command(uword text) {
        cbm.SETNAM(strings.length(text), text)
        cbm.SETLFS(LFN_CMD, DEVICE, 15)
        void cbm.OPEN()
        read_status_open()
    }

    ; the drive's status line into 'status'; true when it starts with "00"
    sub read_status() -> bool {
        cbm.SETNAM(0, 0)
        cbm.SETLFS(LFN_CMD, DEVICE, 15)
        void cbm.OPEN()
        read_status_open()
        return status_ok()
    }

    ; with the command channel open: read the line, close the channel
    sub read_status_open() {
        cbm.CLEARST()
        void cbm.CHKIN(LFN_CMD)
        ubyte n = 0
        while n < len(status) - 1 {
            ubyte b = cbm.CHRIN()
            ubyte st = cbm.READST()
            if st & (ST_TIMEOUT_READ | ST_NO_DEVICE) != 0
                break
            if b == 13
                break
            status[n] = b
            n++
            if st != 0
                break
        }
        status[n] = 0
        cbm.CLRCHN()
        cbm.CLOSE(LFN_CMD)
    }

    sub status_ok() -> bool {
        return status[0] == iso:'0' and status[1] == iso:'0'
    }

    ; why = text and the start of the drive's status (digits, commas and
    ; capitals: the same in PETSCII and ASCII); returns false
    sub note(uword text) -> bool {
        void strings.copy(text, why)
        status[16] = 0
        if status[0] == 0
            void strings.append(why, iso:"no answer")
        else
            void strings.append(why, status)
        return false
    }

    ; why = text and a number; returns false
    sub at(uword text, uword i) -> bool {
        void strings.copy(text, why)
        void strings.append(why, conv.str_uw(i))
        return false
    }
}
