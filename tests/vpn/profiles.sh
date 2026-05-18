#!/bin/sh
# Shared VPN E2E fixtures and assertions. No network or root privileges needed
# by the fixture checks; run.sh applies them to real OpenWrt VMs.

# The order follows the documented interface dump: 4 prefix fields, 25 AWG
# fields, 1 fwmark field. Keep this independent of the generator/RPC parser.
profile_options() {
    printf '%s\n' jc jmin jmax s1 s2 s3 s4 h1 h2 h3 h4 i1 i2 i3 i4 i5 \
        header_protection_key content_padding_addition rekey_after_time \
        rekey_timeout reject_after_time keepalive_timeout max_handshake_attempts \
        random_trailers disable_cookies
}

profile_settings() {
    case "$1" in
        baseline) return ;;
        obfuscated | protected) ;;
        *) return 1 ;;
    esac

    cat <<'SETTINGS'
jc|4
jmin|40
jmax|100
i1|<b 0x0102><r 8>
i2|<c>
i3|<t>
i4|<rc 12>
i5|<rd 16>
content_padding_addition|1-3
rekey_after_time|120
rekey_timeout|5
reject_after_time|180
keepalive_timeout|10
max_handshake_attempts|18
disable_cookies|0
SETTINGS

    case "$1" in
        obfuscated)
            cat <<'SETTINGS'
s1|12
s2|16
s3|20
s4|24
h1|1000-1100
h2|2000-2100
h3|3000-3100
h4|4000-4100
random_trailers|0
SETTINGS
            ;;
        protected)
            cat <<'SETTINGS'
s1|16
s2|16
s3|16
s4|16
h1|1
h2|2
h3|3
h4|4
random_trailers|1
SETTINGS
            printf 'header_protection_key|%s\n' "$2"
            ;;
        *) return 1 ;;
    esac
}

# Canonical tools dump uses "(null)" for omitted signature strings, "(none)"
# for absent keys, "off"/"on" for booleans, and decimal/range for numbers.
profile_expected() {
    profile_settings "$1" "$2" | awk -F '|' '
        { values[$1] = $2 }
        END {
            # Fresh device defaults for omitted AWG options.
            names = "jc jmin jmax s1 s2 s3 s4 h1 h2 h3 h4 i1 i2 i3 i4 i5"
            names = names " header_protection_key content_padding_addition rekey_after_time"
            names = names " rekey_timeout reject_after_time keepalive_timeout"
            names = names " max_handshake_attempts random_trailers disable_cookies"
            count = split(names, n, " ")
            for (i = 1; i <= count; i++) {
                name = n[i]
                if (name in values) {
                    v = values[name]
                    if (name == "random_trailers" || name == "disable_cookies")
                        v = (v == "1") ? "on" : "off"
                } else if (name ~ /^h[1-4]$/) {
                    v = substr(name, 2)
                } else if (name ~ /^i[1-5]$/) {
                    v = "(null)"
                } else if (name == "header_protection_key") {
                    v = "(none)"
                } else if (name == "random_trailers" || name == "disable_cookies") {
                    v = "off"
                } else {
                    v = "0"
                }
                print name "|" v
            }
        }
    '
}

check_dump() {
    # A peer record starts with the same interface name; its length is
    # different. Assert exactly one interface header and one peer record,
    # including the first field and the expected 25 AWG values.
    expected=$(profile_expected "$1" "$2") || return 1
    keepalive=20-30
    [ "$1" != baseline ] || keepalive=25
    awk -F '\t' -v expected="$expected" -v keepalive="$keepalive" '
        BEGIN {
            n = split(expected, lines, "\n")
            for (i = 1; i <= n; i++) {
                split(lines[i], part, "|")
                names[i] = part[1]
                values[i] = part[2]
            }
        }
        $1 == "awgtest" && NF == 30 {
            headers++
            for (i = 1; i <= n; i++) {
                if ($(i+4) != values[i]) {
                    print "AWG dump mismatch: " names[i] > "/dev/stderr"
                    bad = 1
                }
            }
        }
        $1 == "awgtest" && NF == 9 {
            peers++
            if ($9 != keepalive) {
                print "AWG dump mismatch: peer persistent_keepalive" > "/dev/stderr"
                bad = 1
            }
        }
        END { exit !(n == 25 && headers == 1 && peers == 1 && !bad) }
    '
}
