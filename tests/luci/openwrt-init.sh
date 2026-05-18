#!/bin/ash
set -eu

# Use the actual IP assigned by Docker; netifd must not replace it with a
# different default LAN address. No host network or privileged Docker is used.
[ ! -e /dev/watchdog ] && [ ! -e /dev/watchdog0 ] || {
    echo 'Hardware watchdog must not be visible in E2E Docker' >&2
    exit 1
}

E2E_IP=$(ip -4 -o addr show dev eth0 | awk 'NR == 1 {split($4, a, "/"); print a[1]}')
E2E_GATEWAY=$(ip -4 route show default | awk 'NR == 1 {print $3}')
[ -n "$E2E_IP" ] && [ -n "$E2E_GATEWAY" ] || {
    echo 'Cannot detect Docker IPv4 address and gateway' >&2
    exit 1
}

cat >/etc/config/network <<EONET
config interface 'loopback'
        option device 'lo'
        option proto 'static'
        option ipaddr '127.0.0.1'
        option netmask '255.0.0.0'

config interface 'lan'
        option device 'eth0'
        option proto 'static'
        option ipaddr '$E2E_IP'
        option netmask '255.255.255.0'
        option gateway '$E2E_GATEWAY'

config interface 'awgtest'
        option proto 'amneziawg'
        option private_key 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA='
        option auto '0'
        option nohostroute '1'
        option awg_jc '0'
        option awg_jmin '0'
        option awg_jmax '0'
        option awg_s1 '56'
        option awg_s2 '48'
        option awg_s3 '32'
        option awg_s4 '16'
        option awg_h1 '1'
        option awg_h2 '2'
        option awg_h3 '3'
        option awg_h4 '4'

config amneziawg_awgtest 'awgpeer'
        option public_key 'BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBE='
        option private_key 'EEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEEE='
        option description 'e2e-peer'
        option endpoint_host '192.0.2.1'
        option endpoint_port '51822'
        option allowed_ips '10.20.0.0/24'
        option persistent_keepalive '25'
EONET

# The Docker container runs on the host kernel without amneziawg, so the
# status page and rpcd tests get a canned `awg show all dump` output. Every
# other awg command runs the real binary from the package.
mv /usr/bin/awg /usr/bin/awg.real
cat >/usr/bin/awg <<'EOAWG'
#!/bin/sh
if [ "$1" = "show" ] && [ "$2" = "all" ] && [ "$3" = "dump" ]; then
    cat /etc/awg-dump.txt
    exit 0
fi
exec /usr/bin/awg.real "$@"
EOAWG
chmod +x /usr/bin/awg
AWG_DUMP_KEY='CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCE='
AWG_PEER_KEY='BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBE='
{
    printf 'awgtest\t(hidden)\t%s\t51820\t' "$AWG_DUMP_KEY"
    printf '4\t40\t205\t12\t13\t14\t15\t100-200\t300\t400\t500\t'
    printf '<b 0x0102>\t<c>\t<t>\t<rc 20>\t<rd 30>\t(hidden)\t'
    printf '1-2\t20-30\t5\t180\t10-20\t18\ton\toff\t0x0\n'
    printf 'awgtest\t%s\t(none)\t192.0.2.1:51822\t10.20.0.0/24\t' "$AWG_PEER_KEY"
    printf '1700000000\t1234\t5678\t20-30\n'
    printf 'awgempty\t(hidden)\t%s\t51821\t' "$AWG_DUMP_KEY"
    printf '0\t0\t0\t0\t0\t0\t0\t1\t2\t3\t4\t'
    printf '(null)\t(null)\t(null)\t(null)\t(null)\t(none)\t'
    printf '0\t0\t0\t0\t0\t0\toff\toff\t0x0\n'
} >/etc/awg-dump.txt

# Disable a DHCP server in this disposable web-UI test, not in package files.
if uci -q get dhcp.lan >/dev/null 2>&1; then
    uci -q set dhcp.lan.ignore=1
    uci -q commit dhcp
fi

exec /sbin/init
