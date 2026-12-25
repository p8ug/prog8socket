;
; Default server address for nettest.  'make nettest SERVER=a.b.c.d'
; writes build/gen/nettest_config.p8, which is found before this file;
; this one is only a placeholder.
;
cfg {
    str server = "192.168.1.10"
    str server_name = ""
    const uword port = 6464
}
