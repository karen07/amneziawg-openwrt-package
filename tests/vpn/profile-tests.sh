#!/bin/sh
# Offline fixture/validator tests; these do not claim a working VPN tunnel.
set -eu
# profiles.sh is linted separately by format.py.
# shellcheck source=/dev/null
. "$(dirname "$0")/profiles.sh"

key='AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA='

# Independent example dump: the same shape as the tools output.
baseline_dump() {
    printf 'awgtest\t(hidden)\tpub\t51820\t0\t0\t0\t0\t0\t0\t0\t1\t2\t3\t4\t'
    printf '(null)\t(null)\t(null)\t(null)\t(null)\t(none)\t'
    printf '0\t0\t0\t0\t0\t0\toff\toff\toff\n'
    printf 'awgtest\tpeer\t(none)\t192.0.2.1:51820\t10.10.0.2/32\t0\t0\t0\t25\n'
}

reject() {
    if check_dump "$1" "$key" 2>/dev/null; then
        printf '[FAIL] Invalid dump accepted\n' >&2
        exit 1
    fi
}

baseline_dump | check_dump baseline "$key"
baseline_dump | reject obfuscated
baseline_dump | reject protected
baseline_dump | awk 'NR == 1 { $0 = $0 "\t extra" } { print }' | reject baseline
baseline_dump | sed '2d' | reject baseline

for profile in baseline obfuscated protected; do
    # All fields are listed once, in exactly the documented order.
    expected=$(profile_expected "$profile" "$key")
    [ "$(printf '%s\n' "$expected" | cut -d '|' -f 1)" = "$(profile_options)" ]
    [ "$(printf '%s\n' "$expected" | wc -l)" -eq 25 ]
    # Construct a record from the profile to test positive and negative paths.
    {
        printf 'awgtest\t(hidden)\tpub\t51820\t'
        printf '%s\n' "$expected" | cut -d '|' -f 2 | tr '\n' '\t'
        printf 'off\n'
        keepalive=20-30
        [ "$profile" != baseline ] || keepalive=25
        printf 'awgtest\tpeer\t(none)\t192.0.2.1:51820\t10.10.0.2/32\t0\t0\t0\t%s\n' "$keepalive"
    } | check_dump "$profile" "$key"
done
printf '[PASS] Offline VPN profile and dump checker tests\n'
