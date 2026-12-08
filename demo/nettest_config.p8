;
; Default server address for nettest.  'make nettest SERVER=a.b.c.d'
; writes build/gen/nettest_config.p8, which is found before this file.
;
cfg {
    str server = "192.168.70.34"
    const uword port = 6464
}
