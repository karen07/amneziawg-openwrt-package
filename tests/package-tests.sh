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
[ -r /lib/functions.sh ] || fail '/lib/functions.sh is missing'
[ -x /usr/bin/awg ] || fail '/usr/bin/awg is missing or not executable'
[ -x /lib/netifd/proto/amneziawg.sh ] \
    || fail '/lib/netifd/proto/amneziawg.sh is missing or not executable'
[ -x /usr/bin/amneziawg_watchdog ] \
    || fail '/usr/bin/amneziawg_watchdog is missing or not executable'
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
cat >"$WORK/harness.sh" <<'EOS'
#!/bin/sh
. /lib/functions.sh
INCLUDE_ONLY=1
. /lib/netifd/proto/amneziawg.sh

AWG=mock_awg

ip() {
    echo "IP $*" >> "$MOCK_LOG"
    case "$1" in
        -br) return 1 ;;
        *) return 0 ;;
    esac
}

logger() {
    echo "LOG $*" >> "$MOCK_LOG"
}

proto_setup_failed() {
    echo "FAILED $1" >> "$MOCK_LOG"
}

proto_init_update() { :; }
proto_send_update() { :; }
proto_add_ipv4_address() { :; }
proto_add_ipv6_address() { :; }
proto_add_ipv6_prefix() { :; }
proto_add_ipv4_route() { :; }
proto_add_ipv6_route() { :; }
proto_add_host_dependency() { :; }

mock_awg() {
    echo "AWG $*" >> "$MOCK_LOG"
    if [ "$1" = "syncconf" ]; then
        cat > "$MOCK_AWG_CONFIG"
    fi
    return 0
}

proto_amneziawg_setup "$1"
EOS
chmod +x "$WORK/harness.sh"

# write_config [awg_option=value ...] [peer.option=value ...]
write_config() {
    {
        printf "config interface 'awgtest'\n"
        printf "\toption proto 'amneziawg'\n"
        printf "\toption private_key 'test-private-key'\n"
        printf "\toption nohostroute '1'\n"
        for item in "$@"; do
            case "$item" in
                peer.*) continue ;;
                *) : ;;
            esac
            key=${item%%=*}
            value=${item#*=}
            printf "\toption %s '%s'\n" "$key" "$value"
        done
        peer_started=0
        for item in "$@"; do
            case "$item" in
                peer.*)
                    if [ "$peer_started" -eq 0 ]; then
                        printf "config amneziawg_awgtest\n"
                        peer_started=1
                    fi
                    item=${item#peer.}
                    key=${item%%=*}
                    value=${item#*=}
                    printf "\toption %s '%s'\n" "$key" "$value"
                    ;;
                *) : ;;
            esac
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
    MOCK_LOG="$WORK/mock.log" MOCK_AWG_CONFIG="$WORK/mock-awg.conf" \
        /bin/sh "$WORK/harness.sh" awgtest >"$WORK/out" 2>"$WORK/err" || rc=$?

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
        grep -qF "$pattern" "$WORK/mock-awg.conf" \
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
run_case 'peer keepalive is forwarded' 'PersistentKeepalive=70000' \
    peer.public_key='peer-public-key' peer.persistent_keepalive=70000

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
MOCK_LOG="$WORK/mock.log" MOCK_AWG_CONFIG="$WORK/mock-awg.conf" \
    /bin/sh "$WORK/harness.sh" awgtest >"$WORK/out" 2>"$WORK/err" || rc=$?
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
MOCK_LOG="$WORK/mock.log" MOCK_AWG_CONFIG="$WORK/mock-awg.conf" \
    /bin/sh "$WORK/harness.sh" awgtest >"$WORK/out" 2>"$WORK/err" || rc=$?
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
# proto_amneziawg_init_config registers the AWG option list
# ---------------------------------------------------------------------------
cat >"$WORK/init-config.sh" <<'EOS'
#!/bin/sh
. /lib/functions.sh
INCLUDE_ONLY=1
. /lib/netifd/proto/amneziawg.sh

proto_config_add_int() { echo "int $1"; }
proto_config_add_string() { echo "string $1"; }
proto_config_add_boolean() { echo "boolean $1"; }

proto_amneziawg_init_config
[ "$available" = 1 ] || exit 1
[ "$no_proto_task" = 1 ] || exit 1
EOS
/bin/sh "$WORK/init-config.sh" >"$WORK/registered-options.txt" \
    || fail 'proto_amneziawg_init_config failed'
for opt in awg_jc awg_jmin awg_jmax awg_s1 awg_s2 awg_s3 awg_s4; do
    grep -qx "int $opt" "$WORK/registered-options.txt" \
        || fail "$opt is not registered as int"
done
for opt in awg_h1 awg_h2 awg_h3 awg_h4 \
    awg_i1 awg_i2 awg_i3 awg_i4 awg_i5 \
    awg_header_protection_key awg_content_padding_addition \
    awg_rekey_after_time awg_rekey_timeout awg_reject_after_time \
    awg_keepalive_timeout awg_max_handshake_attempts; do
    grep -qx "string $opt" "$WORK/registered-options.txt" \
        || fail "$opt is not registered as string"
done
for opt in awg_random_trailers awg_disable_cookies; do
    grep -qx "boolean $opt" "$WORK/registered-options.txt" \
        || fail "$opt is not registered as boolean"
done
[ "$(grep -c ' awg_' "$WORK/registered-options.txt")" -eq 25 ] \
    || fail 'unexpected number of registered AWG options'
pass 'proto_amneziawg_init_config registers options'

printf '[PASS] %d package/service checks passed\n' "$PASS_COUNT"
