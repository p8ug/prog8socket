;
; the drive soak_hook uses: the C64 Ultimate's own IEC drive, 11 (its
; "DOS emulation" of a directory of the USB stick), which is not
; Meatloaf: the file SOAKREF goes to its partition 2
;
soak_drive {
    %option ignore_unused

    const ubyte DEVICE = 11
    str cmd_root = ""
    str cmd_scratch = "s2:soakref"
    str name_write = "2:soakref,s,w"
    str name_read = "2:soakref,s,r"
}
