#!/bin/sh
# Runs inside the OpenWrt Docker rootfs after installing kmod-amneziawg and
# amneziawg-tools. The kernel module cannot be loaded in Docker (the container
# runs on the host kernel), so this script checks the installed package files
# and exercises the installed netifd protocol handler with stubbed netifd/ip/awg.
set -eu

WORK=/tmp/awg-package-tests
PASS_COUNT=0

fail() {
    printf '[FAIL] %s\n' "$*" >&2
    exit 1
}

pass() {
    PASS_COUNT=$((PASS_COUNT + 1))
    printf '[PASS] %s\n' "$*"
}

rm -rf "$WORK"
mkdir -p "$WORK"

# ---------------------------------------------------------------------------
# Installed package layout
# ---------------------------------------------------------------------------
command -v apk >/dev/null 2>&1 || fail 'apk is missing'
command -v ip >/dev/null 2>&1 || fail 'ip is missing'
command -v uci >/dev/null 2>&1 || fail 'uci is missing'
command -v ucode >/dev/null 2>&1 || fail 'ucode is missing'
[ -r /lib/functions.sh ] || fail '/lib/functions.sh is missing'
[ -x /usr/bin/awg ] || fail '/usr/bin/awg is missing or not executable'
[ -r /lib/netifd/proto/amneziawg.uc ] \
    || fail '/lib/netifd/proto/amneziawg.uc is missing or not readable'
[ ! -e /lib/netifd/proto/amneziawg.sh ] \
    || fail 'old shell protocol handler is still installed'
[ -x /usr/bin/amneziawg_watchdog ] \
    || fail '/usr/bin/amneziawg_watchdog is missing or not executable'
[ -x /usr/bin/amneziawg_up_route ] \
    || fail '/usr/bin/amneziawg_up_route is missing or not executable'
apk info -L amneziawg-tools 2>/dev/null \
    | grep -qx 'etc/uci-defaults/16_amneziawg-tools' \
    || fail 'the amneziawg-tools package does not contain 16_amneziawg-tools'
find /lib/modules -name 'amneziawg.ko*' 2>/dev/null \
    | grep -q . || fail 'amneziawg.ko is not installed'
apk info -e kmod-amneziawg >/dev/null 2>&1 || fail 'kmod-amneziawg is not installed'
apk info -e amneziawg-tools >/dev/null 2>&1 || fail 'amneziawg-tools is not installed'
pass 'APK files are installed'

# ---------------------------------------------------------------------------
# awg CLI operations that do not need a kernel interface
# ---------------------------------------------------------------------------
private_key=$(awg genkey) || fail 'awg genkey failed'
public_key=$(printf '%s\n' "$private_key" | awg pubkey) || fail 'awg pubkey failed'
preshared_key=$(awg genpsk) || fail 'awg genpsk failed'
[ "${#private_key}" -eq 44 ] || fail "awg genkey returned a bad key: $private_key"
[ "${#public_key}" -eq 44 ] || fail "awg pubkey returned a bad key: $public_key"
[ "${#preshared_key}" -eq 44 ] || fail "awg genpsk returned a bad key: $preshared_key"
pass 'awg key operations work'

# ---------------------------------------------------------------------------
# Proto handler option forwarding harness
# ---------------------------------------------------------------------------
mkdir -p "$WORK/bin"

cat >"$WORK/bin/awg" <<'EOS'
#!/bin/sh
echo "AWG $*" >> "$MOCK_LOG"
case "$1" in
    syncconf)
        cat > "$MOCK_AWG_CONFIG"
        exit "${MOCK_SYNC_RC:-0}"
        ;;
    genkey) printf '%s\n' "${MOCK_GENERATED_KEY:-}" ;;
    show)
        if [ "$3" = endpoints ]; then
            printf '%s' "${MOCK_ENDPOINTS:-}"
        fi
        ;;
esac
exit 0
EOS

cat >"$WORK/bin/ip" <<'EOS'
#!/bin/sh
echo "IP $*" >> "$MOCK_LOG"
exit 0
EOS

cat >"$WORK/bin/ubus" <<'EOS'
#!/bin/sh
echo "UBUS $*" >> "$MOCK_LOG"
exit 0
EOS

cat >"$WORK/bin/nslookup" <<'EOS'
#!/bin/sh
if [ "$1" = missing.test ]; then
    echo 'Server: resolver.test'
    exit 1
fi
echo "Name: $1"
echo "Address: 192.0.2.1"
exit 0
EOS

chmod +x "$WORK/bin/awg" "$WORK/bin/ip" "$WORK/bin/ubus" "$WORK/bin/nslookup"

# The ucode handler calls /usr/bin/awg directly. The real binary was exercised
# above, so replace it with the stub for the handler tests and restore it on
# exit.
mv /usr/bin/awg /usr/bin/awg.real
cp "$WORK/bin/awg" /usr/bin/awg
chmod +x /usr/bin/awg

restore_awg() {
    if [ -f /usr/bin/awg.real ]; then
        mv -f /usr/bin/awg.real /usr/bin/awg
    fi
}
trap restore_awg EXIT

cat >"$WORK/harness.uc" <<'EOS'
import { cursor } from 'uci';

let handler = null;
netifd = {
    add_proto: function(h) { handler = h; }
};

include('/lib/netifd/proto/amneziawg.uc');

let uci = cursor();
if (!uci.load('network'))
    exit(2);

let section = 'awgtest';
let ctx = {
    uci: uci,
    section: section,
    iface: section,
    data: uci.get_all('network', section)
};

let config = handler.config(ctx);
let failed = false;
let proto = {
    // lo is an existing link in the staging rootfs; ip and awg are mocked.
    iface: ctx.data.test_existing == '1' ? 'lo' : section,
    proto: 'amneziawg',
    config: config,
    notify: function(msg) { return null; },
    update_link: function(up, data) {
        print('LINK ', up ? 'up' : 'down', '\n');
        if (!data) return;
        for (let addr in data.ipaddr ?? [])
            print('ADDR4 ', addr.ipaddr, '/', addr.mask, '\n');
        for (let addr in data.ip6addr ?? [])
            print('ADDR6 ', addr.ipaddr, '/', addr.mask, '\n');
        for (let route in data.routes ?? [])
            print('ROUTE4 ', route.target, '/', route.netmask, ' ', route.metric ?? 0, '\n');
        for (let route in data.routes6 ?? [])
            print('ROUTE6 ', route.target, '/', route.netmask, ' ', route.metric ?? 0, '\n');
        for (let prefix in data.ip6prefix ?? [])
            print('PREFIX ', prefix, '\n');
    },
    run_command: function() {},
    kill_command: function() {},
    error: function(errors) {},
    block_restart: function() {},
    set_available: function() {},
    add_host_dependency: function(host, ifname, id) {
        print('HOST ', host, ' ', ifname, ' ', id, '\n');
    },
    setup_failed: function() { failed = true; }
};

if (ctx.data.test_action == 'teardown')
    handler.teardown(proto);
else if (ctx.data.test_action == 'renew')
    handler.renew(proto);
else
    handler.setup(proto);
if (failed) exit(3);
exit(0);
EOS

# write_config [interface.option=value ...] [peer.option=value ...]
# Named peer sections allow assertions on dependency IDs and multiple peers.
write_config() {
    {
        printf "config interface 'awgtest'\n"
        printf "\toption proto 'amneziawg'\n"
        # Include defaults only if a test did not explicitly supply them.
        for default in private_key=test-private-key nohostroute=1; do
            present=0
            for item in "$@"; do
                [ "${item%%=*}" != "${default%%=*}" ] || present=1
            done
            [ "$present" -eq 1 ] || printf "\toption %s '%s'\n" "${default%%=*}" "${default#*=}"
        done
        for item in "$@"; do
            case "$item" in
                peer.* | peer2.*) continue ;;
                *) printf "\toption %s '%s'\n" "${item%%=*}" "${item#*=}" ;;
            esac
        done
        for prefix in peer peer2; do
            peer_started=0
            for item in "$@"; do
                case "$item" in
                    "$prefix".*)
                        if [ "$peer_started" -eq 0 ]; then
                            printf "config amneziawg_awgtest '%s'\n" "$prefix"
                            peer_started=1
                        fi
                        item=${item#*.}
                        printf "\toption %s '%s'\n" "${item%%=*}" "${item#*=}"
                        ;;
                    *) : ;;
                esac
            done
        done
    } >/etc/config/network
}

# run_case <name> <pattern> [awg_option=value ...]
# Checks that the service applies the configuration with awg syncconf and that
# the generated awg config contains <pattern>.
run_case() {
    name=$1
    pattern=$2
    shift 2

    write_config "$@"

    rm -f "$WORK/mock.log" "$WORK/mock-awg.conf" "$WORK/out" "$WORK/err"
    rc=0
    PATH="$WORK/bin:$PATH" MOCK_LOG="$WORK/mock.log" \
        MOCK_AWG_CONFIG="$WORK/mock-awg.conf" \
        ucode "$WORK/harness.uc" >"$WORK/out" 2>"$WORK/err" || rc=$?

    if [ "$rc" -ne 0 ]; then
        cat "$WORK/out" "$WORK/err" >&2
        cat "$WORK/mock.log" >&2 2>/dev/null || true
        fail "$name: expected success, got rc=$rc"
    fi
    grep -qx 'AWG syncconf awgtest /dev/stdin' "$WORK/mock.log" \
        || fail "$name: awg syncconf was not called"
    grep -qx 'IP link add dev awgtest type amneziawg' "$WORK/mock.log" \
        || fail "$name: interface was not created"
    if [ -n "$pattern" ]; then
        grep -qxF "$pattern" "$WORK/mock-awg.conf" \
            || fail "$name: generated awg config lacks '$pattern'"
    fi

    PASS_COUNT=$((PASS_COUNT + 1))
    printf '[PASS] %s\n' "$name"
}

# The proto handler only translates UCI options into the awg config and hands
# it to awg syncconf; validation belongs to LuCI and amneziawg-tools/kernel.
run_case 'empty AWG options' 'PrivateKey=test-private-key'
run_case 'valid junk and padding' 'Jc=4' \
    awg_jc=4 awg_jmin=40 awg_jmax=205 \
    awg_s1=11 awg_s2=12 awg_s3=13 awg_s4=14
run_case 'leading zeros are forwarded' 'S1=0008' \
    awg_jc=0004 awg_jmin=0000 awg_jmax=0205 \
    awg_s1=0008 awg_s2=0009 awg_s3=0010 awg_s4=0011
run_case 'long zero prefix is forwarded' 'Jc=0000000000000000000000004' \
    awg_jc=0000000000000000000000004 awg_jmax=205
run_case 'uint16 upper bound is forwarded' 'S1=65535' \
    awg_s1=65535 awg_s2=65534 awg_s3=65533 awg_s4=65532
run_case 'Hpk with S=12 is forwarded' \
    'HeaderProtectionKey=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=' \
    awg_header_protection_key=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA= \
    awg_s1=12 awg_s2=12 awg_s3=12 awg_s4=12
run_case 'booleans are normalized' 'RandomTrailers=1' \
    awg_random_trailers=1 awg_disable_cookies=1
run_case 'boolean on is normalized' 'RandomTrailers=1' awg_random_trailers=on
run_case 'boolean off is forwarded' 'DisableCookies=0' awg_disable_cookies=0
run_case 'Jc=0 without Jmax is forwarded' 'Jc=0' awg_jc=0
run_case 'H fields are forwarded' 'H1=1' \
    awg_h1=1 awg_h2=2 awg_h3=3 awg_h4=4
run_case 'I1 and range field are forwarded' 'I1=<r 128>' \
    awg_i1='<r 128>' awg_rekey_after_time=20-30
run_case 'non-decimal J/S values are forwarded' 'Jc=abc' \
    awg_jc=abc awg_s1=65536
run_case 'Jmin without Jmax is forwarded' 'Jmin=40' awg_jmin=40
run_case 'Jmin greater than Jmax is forwarded' 'Jmin=100' \
    awg_jmin=100 awg_jmax=50
run_case 'Jc without Jmax is forwarded' 'Jc=4' awg_jc=4
run_case 'packet size collision is forwarded' 'S4=116' \
    awg_s1=0 awg_s2=0 awg_s3=0 awg_s4=116
run_case 'Hpk with short S is forwarded' 'S1=11' \
    awg_header_protection_key=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA= \
    awg_s1=11 awg_s2=12 awg_s3=13 awg_s4=14
run_case 'H overlap is forwarded' 'H1=2' awg_h1=2
run_case 'Hpk invalid Base64 is forwarded' 'HeaderProtectionKey=not-a-key' \
    awg_header_protection_key=not-a-key
run_case 'u16 range out of range is forwarded' 'RekeyAfterTime=70000' \
    awg_rekey_after_time=70000
run_case 'CPS invalid tag is forwarded' 'I1=abc' awg_i1=abc
run_case 'peer keepalive is forwarded' 'PersistentKeepalive=25' \
    peer.public_key="$public_key" peer.persistent_keepalive=25
run_case 'peer keepalive range is forwarded' 'PersistentKeepalive=20-30' \
    peer.public_key="$public_key" peer.persistent_keepalive=20-30

# The service passes every AWG option from UCI to the generated awg config.
write_config \
    awg_jc=4 awg_jmin=40 awg_jmax=205 \
    awg_s1=12 awg_s2=13 awg_s3=14 awg_s4=15 \
    awg_h1=100-200 awg_h2=300 awg_h3=400 awg_h4=500 \
    'awg_i1=<b 0x0102><r 10>' 'awg_i2=<c>' 'awg_i3=<t>' \
    'awg_i4=<rc 20>' 'awg_i5=<rd 30>' \
    awg_header_protection_key='AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=' \
    awg_content_padding_addition=1-2 awg_rekey_after_time=20-30 \
    awg_rekey_timeout=5 awg_reject_after_time=180 \
    awg_keepalive_timeout=10-20 awg_max_handshake_attempts=18 \
    awg_random_trailers=1 awg_disable_cookies=0
rm -f "$WORK/mock.log" "$WORK/mock-awg.conf" "$WORK/out" "$WORK/err"
rc=0
PATH="$WORK/bin:$PATH" MOCK_LOG="$WORK/mock.log" \
    MOCK_AWG_CONFIG="$WORK/mock-awg.conf" \
    ucode "$WORK/harness.uc" >"$WORK/out" 2>"$WORK/err" || rc=$?
[ "$rc" -eq 0 ] || fail "all AWG options: setup failed with rc=$rc"
for line in \
    'Jc=4' 'Jmin=40' 'Jmax=205' \
    'S1=12' 'S2=13' 'S3=14' 'S4=15' \
    'H1=100-200' 'H2=300' 'H3=400' 'H4=500' \
    'I1=<b 0x0102><r 10>' 'I2=<c>' 'I3=<t>' 'I4=<rc 20>' 'I5=<rd 30>' \
    'HeaderProtectionKey=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=' \
    'ContentPaddingAddition=1-2' 'RekeyAfterTime=20-30' 'RekeyTimeout=5' \
    'RejectAfterTime=180' 'KeepaliveTimeout=10-20' \
    'MaxHandshakeAttempts=18' 'RandomTrailers=1' 'DisableCookies=0'; do
    grep -qxF "$line" "$WORK/mock-awg.conf" \
        || fail "generated awg config lacks '$line'"
done
PASS_COUNT=$((PASS_COUNT + 1))
printf '[PASS] all AWG options are passed to awg\n'

# Empty AWG options are omitted from the generated awg config.
write_config
rm -f "$WORK/mock.log" "$WORK/mock-awg.conf" "$WORK/out" "$WORK/err"
rc=0
PATH="$WORK/bin:$PATH" MOCK_LOG="$WORK/mock.log" \
    MOCK_AWG_CONFIG="$WORK/mock-awg.conf" \
    ucode "$WORK/harness.uc" >"$WORK/out" 2>"$WORK/err" || rc=$?
[ "$rc" -eq 0 ] || fail "empty AWG options: setup failed with rc=$rc"
awg_option_pattern='^(Jc|Jmin|Jmax|S1|S2|S3|S4|H1|H2|H3|H4|'
awg_option_pattern="${awg_option_pattern}I1|I2|I3|I4|I5|HeaderProtectionKey|"
awg_option_pattern="${awg_option_pattern}ContentPaddingAddition|RekeyAfterTime|"
awg_option_pattern="${awg_option_pattern}RekeyTimeout|RejectAfterTime|KeepaliveTimeout|"
awg_option_pattern="${awg_option_pattern}MaxHandshakeAttempts|RandomTrailers|DisableCookies)="
if grep -Eq "$awg_option_pattern" "$WORK/mock-awg.conf"; then
    fail 'empty AWG options were added to the awg config'
fi
PASS_COUNT=$((PASS_COUNT + 1))
printf '[PASS] empty AWG options are omitted\n'

# ---------------------------------------------------------------------------
# The master proto handler starts the watchdog for named endpoints
# ---------------------------------------------------------------------------
write_config awg_random_trailers=1 watchdog=1 \
    peer.public_key="$public_key" peer.endpoint_host=example.com \
    peer.endpoint_port=51820
rm -f "$WORK/mock.log" "$WORK/mock-awg.conf" "$WORK/out" "$WORK/err"
rc=0
PATH="$WORK/bin:$PATH" MOCK_LOG="$WORK/mock.log" \
    MOCK_AWG_CONFIG="$WORK/mock-awg.conf" \
    ucode "$WORK/harness.uc" >"$WORK/out" 2>"$WORK/err" || rc=$?
[ "$rc" -eq 0 ] || fail "watchdog setup failed with rc=$rc"
grep -q '^UBUS call service set ' "$WORK/mock.log" \
    || fail 'watchdog service was not started'
grep -q '"name": "amneziawg_watchdog_awgtest"' "$WORK/mock.log" \
    || fail 'watchdog service name is wrong'
PASS_COUNT=$((PASS_COUNT + 1))
printf '[PASS] watchdog service is started for named endpoints\n'

# ---------------------------------------------------------------------------
# Regression coverage for the master netifd/ucode integration. The commands
# are mocked, but config loading, validation and lifecycle use the real
# installed ucode handler and libuci. No real link is changed.
# ---------------------------------------------------------------------------
invoke_handler() {
    expected=$1
    shift
    write_config "$@"
    rm -f "$WORK/mock.log" "$WORK/mock-awg.conf" "$WORK/out" "$WORK/err"
    rc=0
    PATH="$WORK/bin:$PATH" MOCK_LOG="$WORK/mock.log" \
        MOCK_AWG_CONFIG="$WORK/mock-awg.conf" \
        MOCK_ENDPOINTS="${MOCK_ENDPOINTS:-}" MOCK_SYNC_RC="${MOCK_SYNC_RC:-0}" \
        MOCK_GENERATED_KEY="$private_key" \
        ucode "$WORK/harness.uc" >"$WORK/out" 2>"$WORK/err" || rc=$?
    if [ "$rc" -ne "$expected" ]; then
        cat "$WORK/out" "$WORK/err" >&2
        fail "handler expected rc=$expected, got $rc"
    fi
}

line_in() {
    grep -qxF "$2" "$WORK/$1" || fail "missing '$2' in $1"
}
no_line() {
    if grep -Eq "$2" "$WORK/$1"; then fail "unexpected '$2' in $1"; fi
}
service_start() {
    grep -q '^UBUS call service set ' "$WORK/mock.log" || fail 'missing procd service set'
}
service_stop() {
    grep -q '^UBUS -S call service delete ' "$WORK/mock.log" || fail 'missing procd service delete'
}
no_service_start() {
    no_line mock.log '^UBUS call service set '
}

# A valid pair of peers with both address families, MTU, metric and routes.
MOCK_ENDPOINTS=$(
    printf '%s\t192.0.2.1:51820\n' "$public_key"
    printf '%s\t[2001:db8::2]:51821\n' "$preshared_key"
    printf 'unknown\t192.0.2.77:1234\n'
)
invoke_handler 0 nohostroute=0 tunlink=wan2 mtu=1420 metric=15 \
    'addresses=10.10.0.1/24 2001:db8:1::1/64' 'ip6prefix=2001:db8:2::/64' \
    peer.public_key="$public_key" peer.preshared_key="$preshared_key" \
    peer.endpoint_host=192.0.2.1 'peer.allowed_ips=10.10.1.0/24 2001:db8:3::/64' \
    peer.route_allowed_ips=1 \
    peer2.public_key="$preshared_key" peer2.endpoint_host=2001:db8::2 \
    peer2.endpoint_port=51821 'peer2.allowed_ips=10.10.2.0/24' peer2.route_allowed_ips=0
line_in mock.log 'IP link set mtu 1420 dev awgtest'
line_in mock-awg.conf 'Endpoint=192.0.2.1:51820'
line_in mock-awg.conf 'Endpoint=[2001:db8::2]:51821'
line_in mock-awg.conf "PresharedKey=$preshared_key"
line_in mock-awg.conf 'AllowedIPs=10.10.1.0/24, 2001:db8:3::/64'
line_in mock-awg.conf 'AllowedIPs=10.10.2.0/24'
line_in out 'ADDR4 10.10.0.1/24'
line_in out 'ADDR6 2001:db8:1::1/64'
line_in out 'PREFIX 2001:db8:2::/64'
line_in out 'ROUTE4 10.10.1.0/24 15'
line_in out 'ROUTE6 2001:db8:3::/64 15'
no_line out '^ROUTE4 10.10.2.0'
line_in out 'HOST 192.0.2.1 wan2 peer'
line_in out 'HOST 2001:db8::2 wan2 peer2'
[ "$(grep -c '^HOST ' "$WORK/out")" -eq 2 ] || fail 'unexpected dependency'
line_in out 'LINK up'
pass 'dual-stack peers, addresses, allowed routes, metric and host dependencies'

invoke_handler 0 nohostroute=1 peer.public_key="$public_key" peer.endpoint_host=192.0.2.1
no_line out '^HOST '
no_line mock.log '^AWG show .* endpoints$'
pass 'nohostroute suppresses initial host dependencies'
unset MOCK_ENDPOINTS

for bad_peer in 'not-a-key' ''; do
    invoke_handler 0 peer.public_key="$bad_peer" peer.endpoint_host=192.0.2.2 \
        peer2.public_key="$public_key" peer2.endpoint_host=192.0.2.1
    [ "$(grep -c '^\[Peer\]$' "$WORK/mock-awg.conf")" -eq 1 ] || fail 'invalid peer not skipped'
    line_in mock-awg.conf "PublicKey=$public_key"
    pass "invalid/missing public key does not discard the valid peer ($bad_peer)"
done

invoke_handler 0 peer.public_key="$preshared_key" peer.disabled=1 \
    peer2.public_key="$public_key" peer2.endpoint_host=192.0.2.1
[ "$(grep -c '^\[Peer\]$' "$WORK/mock-awg.conf")" -eq 1 ] || fail 'disabled peer not skipped'
line_in mock-awg.conf "PublicKey=$public_key"
pass 'disabled peer omitted'

for value in 25-20 1-65536 abc 65536 1-2-3 -1; do
    invoke_handler 0 peer.public_key="$public_key" "peer.persistent_keepalive=$value"
    no_line mock-awg.conf '^PersistentKeepalive='
    line_in mock-awg.conf "PublicKey=$public_key"
    pass "invalid keepalive omitted ($value)"
done

for value in 0 off 65535 20-30 00020-00030; do
    invoke_handler 0 peer.public_key="$public_key" "peer.persistent_keepalive=$value"
    line_in mock-awg.conf "PersistentKeepalive=$value"
    pass "valid keepalive forwarded ($value)"
done

invoke_handler 0 peer.public_key="$public_key" peer.endpoint_host=missing.test \
    peer.preshared_key=bad
no_line mock-awg.conf '^(Endpoint|PresharedKey)='
line_in mock-awg.conf "PublicKey=$public_key"
pass 'unresolvable endpoint and invalid PSK omitted'

for port in 0 65536 not-a-service; do
    invoke_handler 0 peer.public_key="$public_key" \
        peer.endpoint_host=example.test "peer.endpoint_port=$port"
    no_line mock-awg.conf '^Endpoint='
    pass "invalid endpoint port omitted ($port)"
done

invoke_handler 0 private_key=generate
line_in mock.log 'AWG genkey'
[ "$(uci get network.awgtest.private_key)" = "$private_key" ] || fail 'generated key not saved'
line_in mock-awg.conf "PrivateKey=$private_key"
pass 'automatic private key generation persists in UCI'

for host in 192.0.2.1 2001:db8::1 ''; do
    invoke_handler 0 watchdog=1 peer.public_key="$public_key" "peer.endpoint_host=$host"
    service_stop
    no_service_start
    pass "watchdog does not start for literal/empty endpoint ($host)"
done

invoke_handler 0 watchdog=0 peer.public_key="$public_key" peer.endpoint_host=example.test
service_stop
no_service_start
pass 'watchdog disabled at interface level'

invoke_handler 0 watchdog=1 test_action=renew test_existing=1 \
    peer.public_key="$public_key" peer.endpoint_host=example.test
line_in mock.log 'AWG syncconf lo /dev/stdin'
no_line mock.log '^IP link (add|del) '
service_stop
service_start
# A renew must delete the old service before starting the new one.
first_ubus=$(grep '^UBUS ' "$WORK/mock.log" | sed -n '1p' | cut -d' ' -f1-5)
[ "$first_ubus" = 'UBUS -S call service delete' ] \
    || fail 'renew did not delete the previous watchdog first'
line_in out 'LINK up'
pass 'renew uses syncconf and replaces watchdog without recreating link'

invoke_handler 0 test_action=teardown test_existing=1
service_stop
line_in mock.log 'IP link del dev lo'
line_in out 'LINK down'
no_line mock.log '^AWG syncconf '
no_service_start
pass 'teardown deletes existing link and watchdog'

invoke_handler 0 test_action=teardown
service_stop
no_line mock.log '^IP link del '
line_in out 'LINK down'
pass 'teardown tolerates an already absent link'

MOCK_SYNC_RC=1 invoke_handler 3 watchdog=1 \
    peer.public_key="$public_key" peer.endpoint_host=example.test
no_line mock.log '^IP link set up '
no_line out '^LINK up$'
no_service_start
pass 'syncconf failure prevents link-up and watchdog startup'

# ---------------------------------------------------------------------------
# The ucode handler registers the amneziawg protocol with netifd
# ---------------------------------------------------------------------------
cat >"$WORK/register.uc" <<'EOS'
let handler = null;
netifd = {
    add_proto: function(h) { handler = h; }
};

include('/lib/netifd/proto/amneziawg.uc');

if (handler.name != 'amneziawg')
    exit(10);
if (!handler.available || !handler.no_proto_task || !handler['renew-handler'])
    exit(11);
if (type(handler.config) != 'function' || type(handler.setup) != 'function' ||
    type(handler.teardown) != 'function' || type(handler.renew) != 'function')
    exit(12);

print('OK\n');
EOS
registered=$(ucode "$WORK/register.uc") \
    || fail 'amneziawg.uc did not register the protocol'
[ "$registered" = OK ] \
    || fail "unexpected protocol registration: $registered"
pass 'amneziawg.uc registers the amneziawg protocol'

printf '[PASS] %d package/service checks passed\n' "$PASS_COUNT"
