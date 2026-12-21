;
; the drive soak_hook uses: Meatloaf's own drive 9, in its root directory
;
soak_drive {
    %option ignore_unused

    const ubyte DEVICE = 9
    str cmd_root = "cd//"                   ; sent first; empty: nothing
    str cmd_scratch = "s0:soakref"
    str name_write = "0:soakref,s,w"
    str name_read = "0:soakref,s,r"
}
