; Prog8 options
;%encoding iso
%encoding petscii
%zeropage basicsafe

; Prog8 libraries
%import conv
%import diskio
%import strings
%import textio

; local modules
%import socket_platform
%import nk_platform

main {
    const uword bufsize = 8 * 256
    uword cfgbuf = memory("cfg", bufsize, 256)
    str cfgfile = "file.nk"
    str line = " " * 50
    uword bufptr

    ; socket id
    ubyte sockfd

    ; file buffer
    const uword filebufsize = 20000
    uword filebuf = memory("file", filebufsize, 256)
    uword filesize

    ; receive buffer
    const uword recvbufsize = nk.recvbufsize
    uword recvbuf = memory("recv", recvbufsize, 256)
    uword recvbufptr
    uword recvsize

    ; extra files
    const ubyte EXTRA_SLOT          = 17
    const uword extrabufsize        = 170
    uword extrabuf                  = memory("extra", extrabufsize, 256)
;    uword extrabufptr
    ubyte extracount
;    uword[] extras = [$0000] * 10   ; array of ">EXTRA:filename" lines

    ; working space
;    str tempstring = " " * 30       ; temporary buffer for string conversions

    ; parsed parameters (used to connect)
    str host    = " " * 80          ; IP address or FQDN only (what size for IPv6?)
    uword port  = 8056              ; default port

    ; project / binary name
    str binary = " " * 17           ; 16 char max filename

    ; parameters send through to server
    str project = " " * 30          ; ">PROJECT:filename" (16 char max filename)
    str files   = " " * 10          ; ">FILES:NN"
    ubyte filecount                 ; the number of files calculated
    ubyte filecount_chk             ; the number of files from >FILES:NN
    str client  = " " * 30          ; ">CLIENT:username"
    str source  = " " * 30          ; ">MAIN:filename" (16 char max filename)
    str target  = " " * 30          ; ">TARGET:cx16prog8"
    str sourcefile  = " " * 17      ; filename from above
    str done    = iso:">DONE"       ; message when file transfer is done
    str compile = iso:">COMPILE"     ; message sent to request compilation

    ; flags
    bool recvfull

    sub start() {
;        ubyte index
        ubyte i
        txt.lowercase()

        txt.print("Network Kompile v0.1")
        txt.nl()

        ; platform specific init
        nk.init()

        ; set client to unknown by default
        void strings.copy(">CLIENT:unknown", client)

        ; needs better error checking
        uword count = read_file(cfgfile, cfgbuf, bufsize)
        if count > 0 {
            ; null terminate after the last byte of the file
            cfgbuf[count] = 0
            ; txt.print("#" * 20)
            ; txt.nl()
            ; txt.print(cfgbuf)
            ; txt.print("#" * 20)
            ; txt.nl()
        } else {
            txt.nl()
            txt.print("No bytes read?")
            txt.nl()
            sys.exit(1)
        }

        if not socket.init() {
            txt.print("Network init failed: ")
            txt.print(socket.strerror(socket.errno))
            txt.nl()
;            txt.print("Try: LOAD\"NET.BIN\" manually.")
;            txt.nl()
            sys.exit(1)
        }
        defer socket.close_all()            ; on every way out, also sys.exit()

        ; debug
        txt.print("Parsing config file...")
        txt.nl()
        ubyte dbgcount = 0
        while read_line() {
            ; debug
          ;  txt.nl()
          ;  txt.nl()
          txt.print(line)
          txt.nl()
          ;  txt.nl()
          ;dbgcount++
          ;if dbgcount > 10
          ;  repeat {}
            if strings.startswith(line, ">HOST:") {
                parse_host()
            }
            if strings.startswith(line, ">PROJECT:") {
                ; copy & convert entire line
                 ascii_copy_string(&line, project)
                ; copy filename to use later to save the binary.
                void strings.ncopy(&line+9, binary, 16)
            }
            if strings.startswith(line, ">TARGET:") {
                ; copy & convert entire line
                ascii_copy_string(&line, target)
            }
            if strings.startswith(line, ">FILES:") {
                ; copy & convert entire line
                 ascii_copy_string(&line, files)
                ; also save as a ubyte in case we need it
                filecount_chk = conv.str2ubyte(&line + 7)
            }
            if strings.startswith(line, ">MAIN:") {
                ; copy & convert entire line
                 ascii_copy_string(&line, source)
                ; copy just filename
                void strings.ncopy(&line+6, sourcefile, 16)
                filecount=1
            }
            if strings.startswith(line, ">EXTRA:") and extracount < extrabufsize / EXTRA_SLOT {
                void strings.ncopy(&line+7, extrabuf + (extracount * EXTRA_SLOT), 16)
                extracount++
                filecount++
            }
        }

         txt.print("########## parsed config ##########")
         txt.nl()
         txt.print("host: ")
         txt.print(host)
         txt.nl()
         txt.print("port: ")
         txt.print_uw(port)
         txt.nl()
         ; project name with resulting binary filename
         txt.print(project)
         txt.nl()
         ; number of files to send
         txt.print(files)
         txt.nl()
         ; main source file
         txt.print(source)
         txt.nl()
         ; any extra files
         if extracount > 0 {
             txt.print("extra files: ")
             for i in 0 to extracount-1 {
                txt.print(extrabuf + (i * EXTRA_SLOT))
                txt.spc()
             }
             txt.nl()
         }
         ; validation check
         if filecount == filecount_chk {
            txt.print("calculated file count consistent\n")
        } else {
            txt.print("file count: ")
            txt.print_ub(filecount)
            txt.print(" does not match >FILES: ")
            txt.print_ub(filecount_chk)
            txt.nl()
        }

        ; create a socket
        sockfd = socket.create(socket.SOCK_STREAM)

        ; debug
        txt.print("connecting to: ")
        txt.print(host)
        txt.chrout(':')
        txt.print_uw(port)
        txt.nl()

        ; read main source file first
        filesize = read_file(sourcefile, filebuf, filebufsize)
        if filesize == 0 {
            txt.print("failed to read: ")
            txt.print(sourcefile)
            txt.nl()
            sys.exit(1)
        }

        ; null terminate file contents
        filebuf[filesize] = 0
        ; append :filesize to this line
        fixup_file(source, filesize)

        ; connect to host/port
        if not socket.connect(sockfd, host, port) {
            txt.print("connection failed: ")
            txt.print(socket.strerror(socket.errno))
            txt.nl()
            sys.exit(1)
        }
        txt.print("connected\n")

        txt.print("sending data\n")
        ; project line (with compiled binary name)
        void socket.send_string(sockfd, project)
        void socket.send_byte(sockfd, $0a)

        ; target line (with platform/toolchain)
        void socket.send_string(sockfd, target)
        void socket.send_byte(sockfd, $0a)

        ; file count
        void socket.send_string(sockfd, files)
        void socket.send_byte(sockfd, $0a)

        ; main source file
        void socket.send_string(sockfd, source)
        void socket.send_byte(sockfd, $0a)
        ; void socket.send(sockfd, filebuf, filesize)
        txt.print("sent bytes: ")
        txt.print_uw(socket.send_all(sockfd, filebuf, filesize))
        txt.nl()
        void socket.send_byte(sockfd, $0a)

        ; send a blank line prior to ">DONE"
        ; FIXME: this is causing an extra linefeed in the file.
        ;void socket.send_byte(sockfd, $0a)

        ; ">DONE" marker for file
        void socket.send_string(sockfd, done)
        void socket.send_byte(sockfd, $0a)

        ; send any EXTRA files
        i = 0
        repeat extracount {
            ; read main source file first
            txt.nl()
            txt.print("EXTRA file: ")
            txt.print(extrabuf + (i * EXTRA_SLOT))
            txt.nl()
            filesize = read_file(extrabuf + (i * EXTRA_SLOT), filebuf, filebufsize)
            if filesize == 0 {
                txt.print("failed to read: ")
                txt.print(extrabuf+(i * EXTRA_SLOT))
                txt.nl()
                void socket.close(sockfd)
                sys.exit(1)
            }

            ; convert filename in place now that we read it from disk
            ascii_copy_string(extrabuf + (i * EXTRA_SLOT), extrabuf + (i * EXTRA_SLOT))

            ; null terminate file contents
            filebuf[filesize] = 0

            ; send ">EXTRA:"
            void socket.send_string(sockfd, iso:">EXTRA:")
            ; send filename
            void socket.send_string(sockfd, extrabuf + (i * EXTRA_SLOT))
            ; send ':'
            void socket.send_byte(sockfd, ':')
            ; send filesize
            void socket.send_string(sockfd, conv.str_uw(filesize))
            void socket.send_byte(sockfd, $0a)
            
            ; void socket.send(0, filebuf, filesize)
            txt.print("sent bytes: ")
            txt.print_uw(socket.send_all(sockfd, filebuf, filesize))
            txt.nl()
            void socket.send_byte(sockfd, $0a)

            ; send a blank line prior to ">DONE"
            ;void socket.send_byte(sockfd, $0a)

            ; ">DONE" marker for file
            void socket.send_string(sockfd, done)
            void socket.send_byte(sockfd, $0a)
            i++
        }
        ; ">COMPILE" command
        void socket.send_string(sockfd, compile)
        void socket.send_byte(sockfd, $0a)

        txt.print("File sent, waiting a few seconds for compile...")
        txt.nl()

        ; delay 1 second
        ;sys.wait(60)

        ; read responses
        getdata()

        ; txt.nl()
        ; txt.print("recvsize: ")
        ; txt.print_uw(recvsize)
        ; txt.nl()

        while recv_line() {
            ; debug
            if line[0] == iso:'>' {
                txt.print(line)
                txt.nl()
            }
            if strings.startswith(line, iso:">ERROR") {
                txt.print("Compile error")
                txt.nl()
                ; goto the next line right away
                ; so we don't print ">ERROR" keyword
                continue
            }
            if strings.startswith(line, iso:">OUTPUT") {
                txt.print("Compiler output")
                txt.nl()
                ; goto the next line right away
                ; so we don't print ">OUTPUT" keyword
                continue
            }
            if strings.startswith(line, iso:">BINARY") {
                if recvfull {
                    txt.print("binary too large, not saved\n")
                    break
                }
                txt.print("Binary received...")
                ; debug
                ;print_ascii(line)
                txt.nl()
                if diskio.exists(binary) {
                    txt.print("deleting: ")
                    txt.print(binary)
                    txt.nl()
                    diskio.delete(binary)
                }
                void file_write(binary, recvbuf + recvbufptr, recvsize - recvbufptr)
                void socket.close(sockfd)
                txt.print("socket closed")
                txt.nl()
                sys.exit(0)
            }
            ; output lines from '>OUTPUT' or '>ERROR' etc
            print_ascii(line)
            txt.nl()
        }
        ; txt.print("recvbuf:")
        ; txt.nl()
        ; txt.print(recvbuf)
        txt.nl()

        void socket.close(sockfd)
        txt.print("socket closed")
        txt.nl()
    }

    ; copy a null terminated string while converting to ascii
    sub ascii_copy_string(uword src, uword dest) {
        ubyte i = 0
        while src[i] != $00 {
            dest[i] = pet2ascii(src[i])
            i++
        }
        ; null terminate string
        dest[i] = 0
    }

    ; append :filesize to string
    sub fixup_file(uword fpointer, uword fsize) {
        ubyte strlen = strings.length(fpointer)
        uword sizeptr = conv.str_uw(fsize)
        ubyte sizelen = strings.length(sizeptr)

        ; add ":" to end of string
        fpointer[strlen] = ':'
        ; copy number string
        void strings.copy(sizeptr, fpointer + strlen + 1)
        ; null terminate
        fpointer[strlen + sizelen + 1] = 0
    }

    ; parse ">HOST:" lines
    sub parse_host() {
        ubyte index
        bool found

        ; ip or fqdn starts after ">HOST:" at index 6
        index, found = strings.find(&line + 6, ':')
        if found {
            line[6+index] = 0
            port = conv.str2uword(&line + 7 + index)
        }
        ascii_copy_string(&line+6, host)    ; port keeps its default
    }


    ; reads user provided file into ptextbuf
    ; returns the number of bytes read.
    ; returns zero if f_open or f_read fails.
    sub read_file(uword filename, uword buffer, uword readsize) -> uword {
        uword count = 0
        txt.nl()
        txt.print("reading: ")
        txt.print(filename)
        if diskio.f_open(filename) {
            count = diskio.f_read(buffer, readsize - 1)
            txt.print(" (")
            txt.print_uw(count)
            txt.print(" bytes)")
            txt.nl()
        } else {
            txt.nl()
            txt.print("\nERROR: failed to open file.\n")
            txt.nl()
        }
        diskio.f_close()
        return count
    }

    ; write buffer to output filename.
    ; XXX: needs better handling of errors.
    sub file_write(uword filename, uword buffer, uword size) -> bool {
        bool ok = false
        ;uword count = 0
        txt.nl()
        txt.print("Writing: ")
        txt.print(filename)
        txt.nl()
        txt.print("Expecting ")
        txt.print_uw(size)
        txt.print(" bytes")
        txt.nl()
        if diskio.f_open_w(filename) {
            ; check status() here first...
            ok = diskio.f_write(buffer, size)
            if not ok {
                ; should check status() here also.
                txt.print("\nwrite error\n")
            }
        } else {
            txt.print("\nERROR: failed to open file.\n")
        }
        ; file is left in an inconsistent state and 
        ; zero length if we don't close it properly
        diskio.f_close_w()
        return ok
    }

    ; read the next line into the temp buffer
    ; cfgbuf has the file contents
    ; line holds the line
    ; bufptr points to the next line
    sub read_line() -> bool {
        ubyte i = 0

        if cfgbuf[bufptr] == 0 return false

        while cfgbuf[bufptr] != 0 {
            ubyte c = cfgbuf[bufptr]
            bufptr++
            if c == $0a break
            if c == $0d {
                ; eat the LF of a CRLF pair
                if cfgbuf[bufptr] == $0a
                    bufptr++
                break
            }
            if i < LINE_MAX {
                line[i] = c
                i++
            }
        }
        line[i] = 0
        return true
    }

    const ubyte LINE_MAX = 50
    ; read the next line into the temp buffer
    ; recvbuf has the server response
    ; line holds the line temporarily
    ; recvbufptr points to the next line
    sub recv_line() -> bool {
        ubyte i = 0
        if recvbufptr >= recvsize return false
        while recvbufptr < recvsize {
            ubyte c = recvbuf[recvbufptr]
            recvbufptr++
            if c == $0a break
            if c == $0d {
                ; eat the LF of a CRLF pair
                if recvbufptr < recvsize and recvbuf[recvbufptr] == $0a
                    recvbufptr++
                break
            }
            if i < LINE_MAX {
                line[i] = c
                i++
            }
        }
        line[i] = 0
        return true
    }

    ; convert ascii byte to petscii byte
    sub ascii2pet(ubyte char) -> ubyte {
        if char > 64 and char < 91 {
            char += 128
            return char
        } 
        if char > 92 and char < 123 {
            char -= 32
            return char
        }
        if char > 192 and char < 219 {
            char -= 128
            return char
        }
        when char {
            iso:'_' -> return $a4
            iso:'~' -> return 255
            $0a -> return $0d
        }
        return char
    }

    ; convert petscii byte to ascii byte
    sub pet2ascii(ubyte char) -> ubyte {
        if (128 + 64) < char and char < (128 + 91) {
            char -= 128
            return char
        } 
        if (96 -32) < char and char < (123 - 32) {
            char += 32
            return char
        }
        if (192 - 128) < char and char < (219 - 128) {
            char += 128
            return char
        }
        when char {
            $a4 -> return iso:'_'
            $ff -> return iso:'~'
            $0d -> return $0a
        }
        return char
    }

    sub getdata() {
        uword bytes_read
        ; allow ~15s for the compile, then ~4s between chunks.
        ; (time based: on some firmware an empty read takes 40 ms)
        uword limit = 15 * 60
        uword last = cbm.RDTIM16()

        ; poll data loop (until server disconnects)
        repeat {
            ; keep one byte spare so a full buffer can be told apart
            uword room = recvbufsize - 1 - recvsize
            if room == 0 {
                txt.print("receive buffer full\n")
                recvfull = true
                break
            }
            bytes_read = socket.recv(sockfd, recvbuf + recvsize, room)
            if bytes_read == socket.SOCKET_ERROR {
                if socket.errno != socket.EWOULDBLOCK
                    break
                if cbm.RDTIM16() - last >= limit
                    break
                sys.waitvsync()
                continue
            }
            ; zero: the server closed the connection
            if bytes_read == 0
                break
            recvsize += bytes_read
            last = cbm.RDTIM16()
            limit = 4 * 60
        }
    }

    ; prints ascii from the server locally as petscii
    ; *destructive* to server line which is ok.
    sub print_ascii(str message) {
        ubyte i
        for i in 0 to strings.length(message) {
            line[i] = ascii2pet(line[i])
        }
        txt.print(message)
    }
}
