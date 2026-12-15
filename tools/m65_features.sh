#!/bin/sh
# socket_features.p8 (stdin) with MEGAIP_ADDRESS, MEGAIP_GATEWAY and
# MEGAIP_DNS_SERVER set from dotted addresses (empty: 0, DHCP / no gateway /
# mega-ip's DNS server), to stdout.
# usage: tools/m65_features.sh ADDRESS GATEWAY DNS < src/socket_features.p8
hex() {
    if [ -z "$1" ]; then
        echo 0
    else
        # shellcheck disable=SC2046
        printf '$%02x%02x%02x%02x' $(echo "$1" | tr . ' ')
    fi
}
sed -e "s/MEGAIP_ADDRESS = .*/MEGAIP_ADDRESS = $(hex "$1")/" \
    -e "s/MEGAIP_GATEWAY = .*/MEGAIP_GATEWAY = $(hex "$2")/" \
    -e "s/MEGAIP_DNS_SERVER = .*/MEGAIP_DNS_SERVER = $(hex "$3")/"
