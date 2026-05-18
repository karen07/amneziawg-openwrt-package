#!/bin/sh
# Exercise the complete watchdog loop, with deterministic DNS, time, UCI and
# awg/netifd commands. Runs on a host or against the installed OpenWrt script.
set -eu

TEST_DIR=$(CDPATH='' cd "$(dirname "$0")" && pwd)
WATCHDOG=${1:-$TEST_DIR/../amneziawg-tools/files/amneziawg_watchdog}
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
trap 'exit 1' INT TERM HUP
PASS_COUNT=0

fail() {
    printf '[FAIL] %s: %s\n' "${name:-setup}" "$*" >&2
    [ ! -f "$WORK/trace" ] || cat "$WORK/trace" >&2
    [ ! -f "$WORK/stderr" ] || cat "$WORK/stderr" >&2
    exit 1
}

# Change only the two absolute fixture paths, not the watchdog logic. The
# config_foreach mock ends the otherwise infinite loop after a fixed number
# of passes. No real network, UCI, routes, clock or sleep is used.
[ "$(grep -c '^\. /lib/functions.sh$' "$WATCHDOG")" -eq 1 ] \
    || fail 'unexpected UCI include'
[ "$(grep -c ' /etc/services 2>/dev/null' "$WATCHDOG")" -eq 1 ] \
    || fail 'unexpected services path'
# Preserve the literal variable until the generated fixture script runs.
cat >"$WORK/watchdog.sed" <<'EOS'
s|^\. /lib/functions.sh$|. "$MOCK_DIR/functions.sh"|
s| /etc/services 2>/dev/null| "$MOCK_DIR/services" 2>/dev/null|
EOS
sed -f "$WORK/watchdog.sed" "$WATCHDOG" >"$WORK/watchdog"

cat >"$WORK/services" <<'EOS'
vpn-test       51821/udp vpn-alias # comment
vpn-test       1234/tcp
tcp-only       443/tcp
EOS

cat >"$WORK/functions.sh" <<'EOS'
# Functions are sourced by the real watchdog. Child substitutions inherit
# pass/peer state, while awg set changes the endpoint in the parent shell.
trace() { printf '%s\n' "$*" >>"$MOCK_DIR/trace"; }
pass=0
endpoint=${ENDPOINT-'192.0.2.1:51820'}
endpoint2='192.0.2.20:51820'
config_load() { [ "$1" = network ] || exit 99; }
config_get() {
    local value
    case "$3" in
        watchdog_interval) value=${INTERVAL-60} ;;
        nohostroute) value=${NOHOSTROUTE-0} ;;
        tunlink) value=${TUNLINK-wan} ;;
        public_key)
            if [ "$2" = peer2 ]; then value=key2; else value=${KEY-key1}; fi ;;
        endpoint_host)
            if [ "$2" = peer2 ]; then value=second.test; else value=${HOST-vpn.test}; fi ;;
        endpoint_port) value=${PORT-51820} ;;
        persistent_keepalive) value=${KEEPALIVE-0} ;;
        *) trace "unexpected config_get $*"; exit 99 ;;
    esac
    # OpenWrt config_get sets the caller's local variable.
    IFS= read -r "$1" <<END_VALUE
$value
END_VALUE
}
config_get_bool() {
    local value
    case "$3" in
        disabled) value=${DISABLED-0} ;;
        watchdog) value=${PEER_WATCHDOG-1} ;;
        handshake_check) value=${HANDSHAKE_CHECK-0} ;;
        *) trace "unexpected config_get_bool $*"; exit 99 ;;
    esac
    IFS= read -r "$1" <<END_VALUE
$value
END_VALUE
}
config_foreach() {
    [ "$2" = amneziawg_awgtest ] || exit 99
    pass=$((pass + 1))
    [ "$pass" -le "${PASSES-1}" ] || exit 0
    trace "pass $pass"
    "$1" peer1
    if [ "${TWO_PEERS-0}" = 1 ]; then "$1" peer2; fi
}
sleep() { trace "sleep $1"; }
date() { [ "$1" = +%s ] || exit 99; echo "${NOW-1000}"; }
logger() { trace "log $*"; }
ifup() { trace "ifup $*"; }
amneziawg_up_route() {
    trace "route $*"
    [ "${ROUTE_FAIL_FIRST-0}" != 1 ] || [ "$pass" -ne 1 ]
}
nslookup() {
    local answer addr
    trace "dns $1"
    if [ "$1" = second.test ]; then
        answer='192.0.2.20'
    else
        case "$pass" in
            1) answer=${DNS1-192.0.2.1} ;;
            2) answer=${DNS2-${DNS1-192.0.2.1}} ;;
            *) answer=${DNS3-${DNS2-${DNS1-192.0.2.1}}} ;;
        esac
    fi
    printf 'Server: resolver.test\nAddress: 192.0.2.53\n'
    [ -n "$answer" ] || return 1
    printf 'Name: %s\n' "$1"
    for addr in $answer; do printf 'Address: %s\n' "$addr"; done
}
awg() {
    [ "$2" = awgtest ] || exit 99
    case "$1:$3" in
        show:peers)
            [ "${ABSENT_PEER-0}" = 1 ] || printf 'key1\nkey2\n' ;;
        show:endpoints)
            trace 'show endpoints'
            printf 'key1\t%s\nkey2\t%s\n' "$endpoint" "$endpoint2" ;;
        show:latest-handshakes)
            trace 'show latest-handshakes'
            printf 'key1\t%s\nkey2\t%s\n' "${LAST_HANDSHAKE-0}" "${LAST_HANDSHAKE-0}" ;;
        set:peer)
            trace "set $*"
            [ "${SET_FAIL_FIRST-0}" != 1 ] || [ "$pass" -ne 1 ] || return 1
            if [ "$4" = key1 ]; then
                if [ "$pass" -eq 1 ]; then
                    endpoint=${SET_ENDPOINT-192.0.2.2:51820}
                else
                    endpoint=${SET_ENDPOINT2-${SET_ENDPOINT-192.0.2.2:51820}}
                fi
            else
                endpoint2='192.0.2.20:51820'
            fi ;;
        *) trace "unexpected awg $*"; exit 99 ;;
    esac
}
EOS

run_case() {
    name=$1
    shift
    : >"$WORK/trace"
    # All scenario parameters are passed through env; one run cannot leak
    # state into the next. Use the same interpreter as the test runner.
    env MOCK_DIR="$WORK" "$@" sh "$WORK/watchdog" awgtest \
        >"$WORK/stdout" 2>"$WORK/stderr" || fail 'watchdog exited unsuccessfully'
    # Upstream accepts an empty digit string before its numeric port test.
    # This can emit a shell diagnostic, but must not resolve or set the peer.
    if [ "$name" != 'invalid endpoint port ()' ]; then
        [ ! -s "$WORK/stderr" ] || fail 'unexpected shell diagnostic'
    fi
}

count() {
    actual=$(grep -c "$1" "$WORK/trace" || true)
    [ "$actual" -eq "$2" ] || fail "expected $2 matches of '$1', got $actual"
}

exact() {
    grep -qxF "$1" "$WORK/trace" || fail "missing trace: $1"
}

pass_case() {
    PASS_COUNT=$((PASS_COUNT + 1))
    printf '[PASS] %s\n' "$name"
}

# DNS state machine: cases 1-8 in the upstream script.
run_case 'DNS failure retries in 10 seconds and logs once' DNS1= PASSES=2
count '^set ' 0
count '^route ' 0
count 'does not resolve' 1
count '^sleep 10$' 3
pass_case

run_case 'unchanged address, sorted/deduplicated DNS and cached answer' \
    'DNS1=192.0.2.2 192.0.2.1 192.0.2.2' 'DNS2=192.0.2.1 192.0.2.2' PASSES=2
count '^set ' 0
count '^route ' 1
exact 'route awgtest 192.0.2.1 wan peer1'
count '^sleep 60$' 2
pass_case

run_case 'first DNS answer differs from current endpoint' DNS1=192.0.2.2
exact 'set set awgtest peer key1 endpoint vpn.test:51820'
exact 'route awgtest 192.0.2.2 wan peer1'
pass_case

run_case 'peer with no endpoint receives DNS endpoint' ENDPOINT='(none)' DNS1=192.0.2.2
count '^set ' 1
count '^route ' 1
pass_case

run_case 'DNS changes but current IP remains in answer' \
    'DNS2=192.0.2.1 192.0.2.3' PASSES=2
count '^set ' 0
count '^route ' 2
pass_case

run_case 'DNS address changes and answer is cached after update' \
    DNS2=192.0.2.2 PASSES=3
count '^set ' 1
count '^route ' 2
pass_case

run_case 'DNS blocked answers are ignored and logged once' 'DNS1=0.0.0.0 ::' PASSES=2
count '^set ' 0
count '^route ' 0
count 'resolves only to' 1
pass_case

run_case 'DNS recovers after failure' DNS1= DNS2=192.0.2.2 PASSES=2
count '^set ' 1
count '^route ' 1
count '^sleep 10$' 2
count '^sleep 60$' 1
pass_case

run_case 'DNS blocked answer followed by valid AAAA address' DNS1=:: \
    DNS2=2001:db8::2 SET_ENDPOINT='[2001:db8::2]:51820' PASSES=2
count '^set ' 1
exact 'route awgtest 2001:db8::2 wan peer1'
pass_case

run_case 'IPv6 endpoint readback strips brackets and port' \
    DNS1=2001:db8::1 ENDPOINT='[2001:db8::1]:51820'
count '^set ' 0
exact 'route awgtest 2001:db8::1 wan peer1'
pass_case

run_case 'awg set failure is retried' DNS1=192.0.2.2 SET_FAIL_FIRST=1 PASSES=3
count '^set ' 2
count '^route ' 1
count 'awg set endpoint .* failed' 1
pass_case

run_case 'mismatching awg DNS readback is retried' DNS1=192.0.2.2 \
    SET_ENDPOINT=192.0.2.9:51820 SET_ENDPOINT2=192.0.2.2:51820 PASSES=3
count '^set ' 2
count '^route ' 1
count 'different result' 1
pass_case

run_case 'failed host route is retried without resetting endpoint' ROUTE_FAIL_FIRST=1 PASSES=3
count '^set ' 0
count '^route ' 2
count 'failed to rebuild' 1
pass_case

run_case 'failed host route after endpoint update is retried' \
    DNS1=192.0.2.2 ROUTE_FAIL_FIRST=1 PASSES=3
count '^set ' 1
count '^route ' 2
pass_case

run_case 'nohostroute suppresses dependencies even after DNS change' \
    NOHOSTROUTE=1 DNS1=192.0.2.2 PASSES=2
count '^set ' 1
count '^route ' 0
pass_case

run_case 'tunlink is forwarded verbatim' TUNLINK=wan2
exact 'route awgtest 192.0.2.1 wan2 peer1'
pass_case

run_case 'multiple peers have independent cached answers' TWO_PEERS=1 DNS2=192.0.2.2 PASSES=3
count '^dns vpn.test$' 3
count '^dns second.test$' 3
count '^route .* peer1$' 2
count '^route .* peer2$' 1
count '^set ' 1
pass_case

# Peer filtering and endpoint ports.
for pair in DISABLED=1 PEER_WATCHDOG=0 ABSENT_PEER=1 KEY= HOST= \
    HOST=192.0.2.1 HOST=2001:db8::1; do
    run_case "skip peer ($pair)" "$pair"
    count '^dns ' 0
    count '^set ' 0
    count '^route ' 0
    count '^ifup ' 0
    pass_case
done

run_case 'hostname ending in IP-like prefix is still resolved' HOST=192.0.2.1.example.test
exact 'dns 192.0.2.1.example.test'
pass_case

for port in 0 65536 '' tcp-only unknown-service; do
    run_case "invalid endpoint port ($port)" "PORT=$port" PASSES=2
    count '^dns ' 0
    count 'invalid endpoint port' 1
    pass_case
done

for pair in 1:1 65535:65535 vpn-test:51821 vpn-alias:51821; do
    run_case "valid endpoint port (${pair%:*})" "PORT=${pair%:*}" DNS1=192.0.2.2
    exact "set set awgtest peer key1 endpoint vpn.test:${pair#*:}"
    pass_case
done

for pair in 1:10 10:10 60:60 nonsense:10; do
    run_case "watchdog interval (${pair%:*})" "INTERVAL=${pair%:*}"
    exact "sleep ${pair#*:}"
    # initial startup sleep is always 10 seconds; test the actual pass delay.
    [ "$(tail -n 1 "$WORK/trace")" = "sleep ${pair#*:}" ] || fail 'incorrect pass interval'
    pass_case
done

# Handshake expiry: no real time passes. In addition to AWG-specific ranges,
# test both sides of the strict > threshold comparison and invalid values.
for pair in 25:819 25:820 25:821 25:0 100:779 100:780 100:781; do
    keepalive=${pair%:*}
    last=${pair#*:}
    expected=0
    case "$pair" in
        25:819 | 100:779) expected=1 ;;
        *) : ;;
    esac
    run_case "handshake threshold ($pair)" HANDSHAKE_CHECK=1 \
        "KEEPALIVE=$keepalive" "LAST_HANDSHAKE=$last"
    count '^ifup awgtest$' "$expected"
    pass_case
done

for pair in HANDSHAKE_CHECK=0 NOHOSTROUTE=1; do
    run_case "handshake disabled ($pair)" HANDSHAKE_CHECK=1 "$pair" KEEPALIVE=25 LAST_HANDSHAKE=1
    count '^show latest-handshakes$' 0
    count '^ifup ' 0
    pass_case
done

for pair in 20-30:819 20-30:820 20-100:779 20-100:780 00020-00100:779 008:819 0-30:819 65535:1; do
    expected=0
    case "$pair" in
        20-30:819 | 20-100:779 | 00020-00100:779 | 008:819 | 0-30:819) expected=1 ;;
        *) : ;;
    esac
    run_case "AWG keepalive range/decimal ($pair)" HANDSHAKE_CHECK=1 \
        "KEEPALIVE=${pair%:*}" "LAST_HANDSHAKE=${pair#*:}"
    count '^show latest-handshakes$' 1
    count '^ifup awgtest$' "$expected"
    pass_case
done

for value in 0 off OFF 0-0 25-20 1-65536 65536 1-2-3 -1 1- '' abc 999999999999999999999; do
    run_case "disabled or invalid keepalive ($value)" HANDSHAKE_CHECK=1 \
        "KEEPALIVE=$value" LAST_HANDSHAKE=1
    count '^show latest-handshakes$' 0
    count '^ifup ' 0
    pass_case
done

printf '\n[PASS] %s watchdog cases\n' "$PASS_COUNT"
