#!/bin/sh
# Offline tests of the shipped host-route wrapper and uci-defaults migration.
# Only absolute dependency paths are redirected to temporary fixtures.
set -eu
TEST_DIR=$(CDPATH='' cd "$(dirname "$0")" && pwd)
FILES=${1:-$TEST_DIR/../amneziawg-tools/files}
ROUTE=${2:-$FILES/amneziawg_up_route}
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
trap 'exit 1' INT TERM HUP
PASS_COUNT=0
name=setup

fail() {
    printf '[FAIL] %s: %s\n' "$name" "$*" >&2
    [ ! -f "$WORK/trace" ] || cat "$WORK/trace" >&2
    exit 1
}

pass() {
    PASS_COUNT=$((PASS_COUNT + 1))
    printf '[PASS] %s\n' "$name"
}

export MOCK_DIR="$WORK"
[ "$(grep -c '/etc/crontabs/root' "$FILES/amneziawg-tools.defaults")" -eq 2 ] \
    || fail 'unexpected cron paths'
# The generated fixture script expands MOCK_DIR when executed.
cat >"$WORK/defaults.sed" <<'EOS'
s|/etc/crontabs/root|"$MOCK_DIR/crontab"|g
EOS
sed -f "$WORK/defaults.sed" "$FILES/amneziawg-tools.defaults" >"$WORK/defaults"
[ "$(grep -c '^\. /lib/netifd/netifd-proto.sh$' "$ROUTE")" -eq 1 ] \
    || fail 'unexpected netifd include'
cat >"$WORK/up_route.sed" <<'EOS'
s|^\. /lib/netifd/netifd-proto.sh$|. "$MOCK_DIR/netifd-proto.sh"|
EOS
sed -f "$WORK/up_route.sed" "$ROUTE" >"$WORK/up_route"

cat >"$WORK/mocks.sh" <<'EOS'
uci() {
    printf 'uci %s\n' "$*" >>"$MOCK_DIR/trace"
    case "$1" in
        show) cat "$MOCK_DIR/network" ;;
        set | commit) : ;;
        *) exit 99 ;;
    esac
}
logger() { printf 'logger %s\n' "$*" >>"$MOCK_DIR/trace"; }
EOS

cat >"$WORK/netifd-proto.sh" <<'EOS'
proto_add_host_dependency() {
    printf '%s|%s|%s|%s\n' "$1" "$2" "$3" "$4" >>"$MOCK_DIR/trace"
    return "${MOCK_ROUTE_RC-0}"
}
EOS

run_migration() {
    : >"$WORK/trace"
    sh -c '. "$MOCK_DIR/mocks.sh"; . "$MOCK_DIR/defaults"' || fail 'defaults failed'
}

unrelated='15 * * * * /usr/bin/other-task'
old='* * * * * /usr/bin/amneziawg_watchdog'
single="network.awgtest=interface
network.awgtest.proto='amneziawg'
network.other.proto='wireguard'"

name='missing crontab is a no-op'
printf '%s\n' "$single" >"$WORK/network"
run_migration
[ ! -s "$WORK/trace" ] && [ ! -e "$WORK/crontab" ] || fail 'unexpected mutation'
pass

name='unrelated cron entries untouched'
printf '%s\n' "$unrelated" >"$WORK/crontab"
run_migration
[ ! -s "$WORK/trace" ] || fail 'unexpected UCI command'
[ "$(cat "$WORK/crontab")" = "$unrelated" ] || fail 'cron changed'
pass

name='single AWG interface is enabled and old cron entries removed'
printf '%s\n' "$unrelated" "$old" "$old" >"$WORK/crontab"
run_migration
[ "$(cat "$WORK/crontab")" = "$unrelated" ] || fail 'cron migration incorrect'
expected='uci show network
uci set network.awgtest.watchdog=1
uci commit network'
[ "$(cat "$WORK/trace")" = "$expected" ] || fail 'unexpected UCI calls'
pass

name='migration is idempotent'
run_migration
[ ! -s "$WORK/trace" ] && [ "$(cat "$WORK/crontab")" = "$unrelated" ] || fail 'migration repeated'
pass

for sections in 0 2; do
    name="ambiguous cron migration ($sections AWG interfaces)"
    if [ "$sections" = 0 ]; then
        printf "network.other.proto='wireguard'\n" >"$WORK/network"
    else
        printf "%s\nnetwork.awg2.proto='amneziawg'\n" "$single" >"$WORK/network"
    fi
    printf '%s\n' "$old" "$unrelated" >"$WORK/crontab"
    run_migration
    [ "$(cat "$WORK/crontab")" = "$unrelated" ] || fail 'old cron entry not removed'
    ! grep -Eq '^uci (set|commit)' "$WORK/trace" || fail 'ambiguous configuration modified'
    [ "$(grep -c '^logger .*cron watchdog removed' "$WORK/trace")" -eq 1 ] || fail 'missing warning'
    pass
done

name='anonymous UCI section is migrated'
printf "network.@interface[0].proto='amneziawg'\n" >"$WORK/network"
printf '%s\n' "$old" >"$WORK/crontab"
run_migration
grep -qxF 'uci set network.@interface[0].watchdog=1' "$WORK/trace" \
    || fail 'anonymous section not migrated'
[ ! -s "$WORK/crontab" ] || fail 'old cron entry remains'
pass

run_route() {
    expected_rc=$1
    shift
    : >"$WORK/trace"
    rc=0
    sh "$WORK/up_route" "$@" || rc=$?
    [ "$rc" -eq "$expected_rc" ] || fail "expected exit $expected_rc, got $rc"
}

name='host-route helper forwards IPv4 and tunlink'
run_route 0 awgtest 192.0.2.1 wan peer1
[ "$(cat "$WORK/trace")" = 'awgtest|192.0.2.1|wan|peer1' ] || fail 'incorrect parameters'
pass

name='host-route helper supports IPv6 and automatic tunlink'
run_route 0 awgtest 2001:db8::1 '' peer2
[ "$(cat "$WORK/trace")" = 'awgtest|2001:db8::1||peer2' ] || fail 'incorrect parameters'
pass

name='host-route helper propagates netifd failure'
MOCK_ROUTE_RC=7 run_route 7 awgtest 192.0.2.1 wan peer1
[ "$(cat "$WORK/trace")" = 'awgtest|192.0.2.1|wan|peer1' ] || fail 'dependency not called'
pass

for missing in iface endpoint peer; do
    name="host-route helper rejects missing $missing"
    case "$missing" in
        iface) run_route 1 '' 192.0.2.1 wan peer1 ;;
        endpoint) run_route 1 awgtest '' wan peer1 ;;
        peer) run_route 1 awgtest 192.0.2.1 wan '' ;;
        *) fail "unexpected missing argument: $missing" ;;
    esac
    [ ! -s "$WORK/trace" ] || fail 'invalid dependency was called'
    pass
done

printf '\n[PASS] %s migration/host-route cases\n' "$PASS_COUNT"
