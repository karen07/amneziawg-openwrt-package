#!/bin/sh
# shellcheck disable=SC2016,SC2310
# Real AmneziaWG VPN E2E: two Docker containers, each running its own OpenWrt
# QEMU/KVM (or TCG) VM with the locally built kmod-amneziawg and amneziawg-tools
# APKs. The VMs establish an AmneziaWG tunnel through the two containers and
# exchange ICMP traffic in WG-compatible, obfuscated and header-protected modes.
set -eu

ROOT_DIR=$(CDPATH='' cd "$(dirname "$0")/../.." && pwd)
TEST_DIR="$ROOT_DIR/tests/vpn"
ARTIFACT_DIR="$ROOT_DIR/tests/.artifacts"
VPN_ARTIFACT_DIR="$ARTIFACT_DIR/vpn"
OPENWRT_VERSION=${OPENWRT_VERSION:-SNAPSHOT}
QEMU_IMAGE=${E2E_QEMU_IMAGE:-amneziawg-vpn-qemu:latest}
E2E_KEEP=${E2E_KEEP:-0}
VM_A="amneziawg-vpn-a-$$"
VM_B="amneziawg-vpn-b-$$"
NETWORK="amneziawg-vpn-net-$$"
APK_SERVE_DIR=
LUCI_APK=

# profiles.sh is linted separately by format.py.
# shellcheck source=/dev/null
. "$TEST_DIR/profiles.sh"

cleanup() {
    if [ "$E2E_KEEP" = 1 ]; then
        printf '[INFO] Keeping VPN E2E containers %s and %s (network %s)\n' \
            "$VM_A" "$VM_B" "$NETWORK"
        return
    fi
    docker rm -f "$VM_A" "$VM_B" >/dev/null 2>&1 || true
    docker network rm "$NETWORK" >/dev/null 2>&1 || true
    [ -z "$APK_SERVE_DIR" ] || rm -rf "$APK_SERVE_DIR"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

fail() {
    printf '\n[FAIL] %s\n' "$*" >&2
    exit 1
}

case "$OPENWRT_VERSION" in
    master | MASTER | snapshot)
        fail 'Use OPENWRT_VERSION=SNAPSHOT (not master) for the OpenWrt main branch'
        ;;
    *) : ;;
esac
printf '%s\n' "$OPENWRT_VERSION" \
    | grep -Eq '^(SNAPSHOT|[0-9]+\.[0-9]+(-SNAPSHOT|\.[0-9]+))$' \
    || fail "Unsupported version: $OPENWRT_VERSION (SNAPSHOT, N.N-SNAPSHOT or N.N.N)"

command -v docker >/dev/null 2>&1 || fail 'docker is required'
docker info >/dev/null 2>&1 || fail 'Docker daemon is unavailable'

mkdir -p "$VPN_ARTIFACT_DIR"

# ---------------------------------------------------------------------------
# Build (or reuse) kmod-amneziawg and amneziawg-tools APKs
# ---------------------------------------------------------------------------
if [ -n "${E2E_KMOD_APK:-}" ] || [ -n "${E2E_TOOLS_APK:-}" ] || [ -n "${E2E_LUCI_APK:-}" ]; then
    [ -n "${E2E_KMOD_APK:-}" ] && [ -n "${E2E_TOOLS_APK:-}" ] \
        || fail 'Set both E2E_KMOD_APK and E2E_TOOLS_APK for prebuilt testing'
    KMOD_APK=$E2E_KMOD_APK
    TOOLS_APK=$E2E_TOOLS_APK
    LUCI_APK=${E2E_LUCI_APK:-}
else
    PARENT_DIR=$(dirname "$ROOT_DIR")
    OPENWRT_BUILD_SH=${OPENWRT_BUILD_SH:-$PARENT_DIR/openwrt-package-ci/openwrt-build.sh}
    [ -f "$OPENWRT_BUILD_SH" ] || fail "Missing shared OpenWrt builder: $OPENWRT_BUILD_SH"
    BUILDER_COPY="$ROOT_DIR/.openwrt-build-e2e.sh"
    cp "$OPENWRT_BUILD_SH" "$BUILDER_COPY"
    chmod +x "$BUILDER_COPY"
    KMOD_NAME="kmod-amneziawg_v${OPENWRT_VERSION}_x86_64_x86_64.apk"
    TOOLS_NAME="amneziawg-tools_v${OPENWRT_VERSION}_x86_64_x86_64.apk"
    LUCI_NAME="luci-proto-amneziawg_v${OPENWRT_VERSION}_x86_64_x86_64.apk"
    rm -f "$ARTIFACT_DIR/$KMOD_NAME" "$ARTIFACT_DIR/$TOOLS_NAME" "$ARTIFACT_DIR/$LUCI_NAME"
    printf '[INFO] Building packages for OpenWrt %s x86/64\n' "$OPENWRT_VERSION"
    "$BUILDER_COPY" build-target all "$OPENWRT_VERSION" \
        x86 64 x86_64 "$ARTIFACT_DIR" \
        || {
            rm -f "$BUILDER_COPY"
            fail 'OpenWrt SDK build failed'
        }
    rm -f "$BUILDER_COPY"
    KMOD_APK="$ARTIFACT_DIR/$KMOD_NAME"
    TOOLS_APK="$ARTIFACT_DIR/$TOOLS_NAME"
    LUCI_APK="$ARTIFACT_DIR/$LUCI_NAME"
fi
[ -f "$KMOD_APK" ] || fail "kmod APK not found: $KMOD_APK"
[ -f "$TOOLS_APK" ] || fail "tools APK not found: $TOOLS_APK"
# Stage explicit input files, including prebuilt APKs outside .artifacts.
# The HTTP server exposes only these disposable copies.
APK_SERVE_DIR=$(mktemp -d "$VPN_ARTIFACT_DIR/apks.XXXXXX")
KMOD_NAME=kmod.apk
TOOLS_NAME=tools.apk
cp "$KMOD_APK" "$APK_SERVE_DIR/$KMOD_NAME"
cp "$TOOLS_APK" "$APK_SERVE_DIR/$TOOLS_NAME"
if [ -n "$LUCI_APK" ]; then
    [ -f "$LUCI_APK" ] || fail "LuCI APK not found: $LUCI_APK"
    cp "$LUCI_APK" "$APK_SERVE_DIR/luci.apk"
    printf '[PASS] LuCI APK: %s\n' "$LUCI_APK"
else
    printf '[SKIP] Real rpcd verification: prebuilt LuCI APK not supplied\n'
fi
printf '[PASS] kmod APK: %s\n' "$KMOD_APK"
printf '[PASS] tools APK: %s\n' "$TOOLS_APK"

# ---------------------------------------------------------------------------
# QEMU runner image and OpenWrt VM base image
# ---------------------------------------------------------------------------
if ! docker image inspect "$QEMU_IMAGE" >/dev/null 2>&1; then
    printf '[INFO] Building QEMU runner image: %s\n' "$QEMU_IMAGE"
    docker build --platform linux/amd64 -t "$QEMU_IMAGE" \
        -f "$TEST_DIR/Dockerfile.qemu" "$TEST_DIR" \
        || fail 'Cannot build QEMU runner image'
fi

docker run --rm --platform linux/amd64 \
    -v "$VPN_ARTIFACT_DIR:/work" \
    -v "$TEST_DIR/prepare-image.sh:/prepare-image.sh:ro" \
    -e "OPENWRT_VERSION=$OPENWRT_VERSION" \
    -e "E2E_REBUILD_VM_IMAGE=${E2E_REBUILD_VM_IMAGE:-0}" \
    "$QEMU_IMAGE" /bin/sh /prepare-image.sh \
    || fail 'Cannot prepare OpenWrt VM base image'
BASE_IMAGE="/vm/openwrt-base-${OPENWRT_VERSION}.img"
[ -f "$VPN_ARTIFACT_DIR/openwrt-base-${OPENWRT_VERSION}.img" ] \
    || fail "VM base image missing: $VPN_ARTIFACT_DIR/openwrt-base-${OPENWRT_VERSION}.img"

KVM_ARGS=
if docker run --rm --platform linux/amd64 --device /dev/kvm \
    "$QEMU_IMAGE" test -e /dev/kvm >/dev/null 2>&1; then
    KVM_ARGS="--device /dev/kvm"
    printf '[PASS] /dev/kvm is available for the VMs\n'
else
    printf '[WARN] /dev/kvm is unavailable, using slow TCG emulation\n'
fi

# ---------------------------------------------------------------------------
# Start two VM containers on one Docker network
# ---------------------------------------------------------------------------
docker network create "$NETWORK" >/dev/null || fail 'Cannot create Docker network'

start_vm() {
    name=$1
    # shellcheck disable=SC2086
    docker run -d --platform linux/amd64 --name "$name" \
        $KVM_ARGS \
        --hostname "$(basename "$name")" \
        --network "$NETWORK" \
        -v "$VPN_ARTIFACT_DIR:/vm:ro" \
        -v "$VPN_ARTIFACT_DIR:/keys:ro" \
        -v "$APK_SERVE_DIR:/apks:ro" \
        -v "$TEST_DIR/entrypoint.sh:/entrypoint.sh:ro" \
        -e "E2E_VM_BASE=$BASE_IMAGE" \
        -e "E2E_APK_DIR=/apks" \
        -e "E2E_VM_NAME=$name" \
        "$QEMU_IMAGE" /entrypoint.sh >/dev/null \
        || fail "Cannot start VM container $name"
}
start_vm "$VM_A"
start_vm "$VM_B"

vm_ssh() {
    container=$1
    shift
    docker exec -i "$container" ssh \
        -i /keys/id_ed25519 \
        -o BatchMode=yes \
        -o PreferredAuthentications=publickey \
        -o StrictHostKeyChecking=no \
        -o UserKnownHostsFile=/dev/null \
        -o LogLevel=ERROR \
        -o ConnectTimeout=5 \
        -p 2222 root@127.0.0.1 "$@"
}

vm_debug() {
    container=$1
    printf '\n--- %s console ---\n' "$container" >&2
    docker exec "$container" sh -c '
        tail -60 /tmp/console.log 2>/dev/null
        echo "--- httpd ---"
        cat /tmp/httpd.log 2>/dev/null
    ' >&2 || true
    printf '\n--- %s login/log/status ---\n' "$container" >&2
    vm_ssh "$container" '
        logread | tail -50
        echo "--- ifstatus ---"
        ifstatus awgtest 2>&1
        echo "--- awg show ---"
        awg show awgtest 2>&1
    ' >&2 || true
}

wait_boot() {
    container=$1
    attempt=0
    while [ "$attempt" -lt 60 ]; do
        if vm_ssh "$container" true >/dev/null 2>&1; then
            return 0
        fi
        attempt=$((attempt + 1))
        sleep 2
    done
    vm_debug "$container"
    fail "VM $container did not boot or SSH is unavailable"
}

wait_boot "$VM_A"
wait_boot "$VM_B"
printf '[PASS] Two OpenWrt %s VMs booted in Docker containers\n' "$OPENWRT_VERSION"

# ---------------------------------------------------------------------------
# Install our APKs into both VMs
# ---------------------------------------------------------------------------
install_apks() {
    container=$1
    vm_ssh "$container" '
        i=0
        while [ $i -lt 30 ]; do
            ip -4 addr show dev eth0 2>/dev/null | grep -q "inet 10.0.2.15/" && exit 0
            i=$((i + 1))
            sleep 2
        done
        echo "DHCP address 10.0.2.15 was not assigned" >&2
        exit 1
    ' || {
        vm_debug "$container"
        fail "VM $container did not obtain its DHCP address"
    }
    vm_ssh "$container" "
        wget -q -O /tmp/kmod.apk 'http://10.0.2.2:8000/$KMOD_NAME' &&
        wget -q -O /tmp/tools.apk 'http://10.0.2.2:8000/$TOOLS_NAME'
    " || {
        vm_debug "$container"
        fail "Cannot download APKs into VM $container"
    }
    vm_ssh "$container" '
        apk update >/tmp/apk-install.log 2>&1 &&
        apk add --allow-untrusted /tmp/kmod.apk /tmp/tools.apk \
            >>/tmp/apk-install.log 2>&1 &&
        modprobe amneziawg &&
        lsmod | grep -q "^amneziawg "
    ' || {
        vm_ssh "$container" 'cat /tmp/apk-install.log' >&2 || true
        vm_debug "$container"
        fail "Cannot install AmneziaWG APKs in VM $container"
    }
    vm_ssh "$container" '
        test -x /usr/bin/awg &&
        test -r /lib/netifd/proto/amneziawg.uc
    ' || fail "AmneziaWG files are missing in VM $container"
}
install_apks "$VM_A"
install_apks "$VM_B"
printf '[PASS] kmod-amneziawg and amneziawg-tools are installed in both VMs\n'

if [ -n "$LUCI_APK" ]; then
    vm_ssh "$VM_A" '
        wget -q -O /tmp/luci.apk http://10.0.2.2:8000/luci.apk &&
        apk add --allow-untrusted /tmp/luci.apk rpcd rpcd-mod-ucode ucode-mod-uci \
            >>/tmp/apk-install.log 2>&1 &&
        /etc/init.d/rpcd restart
    ' || {
        vm_ssh "$VM_A" 'cat /tmp/apk-install.log' >&2 || true
        fail 'Cannot install LuCI APK and start rpcd in VM A'
    }
    attempt=0
    while ! vm_ssh "$VM_A" 'ubus list luci.amneziawg | grep -qx luci.amneziawg'; do
        attempt=$((attempt + 1))
        [ "$attempt" -lt 30 ] || fail 'Real luci.amneziawg RPC did not register'
        sleep 1
    done
    printf '[PASS] Real AmneziaWG rpcd service is registered\n'
fi

# ---------------------------------------------------------------------------
# Configure the tunnel through netifd/uci on both VMs
# ---------------------------------------------------------------------------
keypair() {
    container=$1
    private=$(vm_ssh "$container" 'awg genkey' | tr -d '\r\n')
    public=$(vm_ssh "$container" "printf '%s\n' '$private' | awg pubkey" | tr -d '\r\n')
    [ "${#private}" -eq 44 ] || fail "VM $container returned a bad private key"
    [ "${#public}" -eq 44 ] || fail "VM $container returned a bad public key"
    printf '%s %s\n' "$private" "$public"
}
KEYPAIR_A=$(keypair "$VM_A")
PRIV_A=${KEYPAIR_A%% *}
PUB_A=${KEYPAIR_A#* }
KEYPAIR_B=$(keypair "$VM_B")
PRIV_B=${KEYPAIR_B%% *}
PUB_B=${KEYPAIR_B#* }

IP_A=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$VM_A")
IP_B=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$VM_B")
[ -n "$IP_A" ] && [ -n "$IP_B" ] || fail 'Cannot determine container IP addresses'
printf '[INFO] Container addresses: A=%s B=%s\n' "$IP_A" "$IP_B"

configure_vm() {
    container=$1
    private=$2
    peer_public=$3
    address=$4
    peer_address=$5
    endpoint_host=$6
    vm_ssh "$container" "
        uci -q delete network.awgtest || true
        uci -q delete network.awgpeer || true
        uci set network.awgtest=interface
        uci set network.awgtest.proto='amneziawg'
        uci set network.awgtest.private_key='$private'
        uci set network.awgtest.addresses='$address/32'
        uci set network.awgtest.listen_port='51820'
        uci set network.awgtest.nohostroute='1'
        uci set network.awgtest.auto='1'
        uci set network.awgpeer=amneziawg_awgtest
        uci set network.awgpeer.public_key='$peer_public'
        uci set network.awgpeer.endpoint_host='$endpoint_host'
        uci set network.awgpeer.endpoint_port='51820'
        uci set network.awgpeer.allowed_ips='$peer_address/32'
        uci set network.awgpeer.route_allowed_ips='1'
        uci set network.awgpeer.persistent_keepalive='25'
        uci commit network
        /etc/init.d/firewall stop 2>/dev/null || true
        /etc/init.d/network restart
    " || fail "Cannot configure network in VM $container"
}

configure_vm "$VM_A" "$PRIV_A" "$PUB_B" 10.10.0.1 10.10.0.2 "$IP_B"
configure_vm "$VM_B" "$PRIV_B" "$PUB_A" 10.10.0.2 10.10.0.1 "$IP_A"

wait_interface() {
    container=$1
    attempt=0
    while [ "$attempt" -lt 30 ]; do
        if vm_ssh "$container" "ifstatus awgtest 2>/dev/null | grep -q '\"up\": true'"; then
            return 0
        fi
        attempt=$((attempt + 1))
        sleep 1
    done
    vm_debug "$container"
    fail "AmneziaWG interface in VM $container did not come up"
}
wait_interface "$VM_A"
wait_interface "$VM_B"
printf '[PASS] AmneziaWG interface is up in both VMs\n'

# ---------------------------------------------------------------------------
# Reuse the same VMs. Each profile is applied through UCI and netifd; recreate
# the interface between profiles because omitted AWG options may be retained
# by syncconf (see VALIDATION.md). Never report a mocked dump as runtime data.
# ---------------------------------------------------------------------------
HPK=$(vm_ssh "$VM_A" 'awg genpsk' | tr -d '\r\n')
[ "${#HPK}" -eq 44 ] || fail 'Cannot generate test HeaderProtectionKey'

stop_interface() {
    vm_ssh "$1" 'ifdown awgtest' || fail "ifdown failed on $1"
    attempt=0
    while vm_ssh "$1" 'ip link show dev awgtest >/dev/null 2>&1'; do
        attempt=$((attempt + 1))
        [ "$attempt" -lt 30 ] || fail "Interface still exists on $1 after ifdown"
        sleep 1
    done
    # Distinguish a missing interface from a lost SSH connection.
    vm_ssh "$1" true || fail "SSH lost on $1"
}

apply_profile() {
    profile=$1
    target=$2
    {
        profile_options | while IFS= read -r name; do
            printf "uci -q delete network.awgtest.awg_%s || true\n" "$name"
        done
        profile_settings "$profile" "$HPK" | while IFS='|' read -r name value; do
            [ -n "$name" ] || continue
            printf "uci set network.awgtest.awg_%s='%s'\n" "$name" "$value"
        done
        if [ "$profile" = baseline ]; then
            printf "uci set network.awgpeer.persistent_keepalive='25'\n"
        else
            printf "uci set network.awgpeer.persistent_keepalive='20-30'\n"
        fi
        printf 'uci commit network\nifup awgtest\n'
    } | vm_ssh "$target" 'sh -se' || fail "Cannot apply $profile profile on $target"
}

ping_check() {
    target=$1
    destination=$2
    try=0
    while [ "$try" -lt 5 ]; do
        if output=$(vm_ssh "$target" "ping -c 3 -W 3 $destination" 2>&1) \
            && printf '%s\n' "$output" | grep -Eq '(^|[[:space:]])0% packet loss'; then
            return
        fi
        try=$((try + 1))
        sleep 1
    done
    printf '%s\n' "$output" >&2
    vm_debug "$target"
    fail "Ping $destination from $target failed"
}

assert_traffic() {
    target=$1
    peer=$2
    # Use machine-readable values instead of human-readable status text.
    vm_ssh "$target" "awg show awgtest latest-handshakes &&
        awg show awgtest transfer" \
        | awk -v peer="$peer" '
            $1 == peer && NF == 2 && $2 ~ /^[0-9]+$/ && $2 > 0 { handshake = 1 }
            $1 == peer && NF == 3 {
                if ($2 ~ /^[0-9]+$/ && $3 ~ /^[0-9]+$/ && $2 > 0 && $3 > 0)
                    transfer = 1
            }
            END { exit !(handshake && transfer) }
        ' || fail "Missing handshake or bidirectional counters on $target"
}

assert_profile() {
    profile=$1
    target=$2
    dump=$(vm_ssh "$target" 'awg show all dump') \
        || fail "Cannot read real AWG dump on $target"
    # The helper checks the interface record length and all AWG options.
    # Do not log the dump: it includes private keys.
    printf '%s\n' "$dump" | check_dump "$profile" "$HPK" \
        || fail "Unexpected effective AWG settings ($profile on $target)"
}

assert_rpcd() {
    profile=$1
    [ -n "$LUCI_APK" ] || return 0
    # Compare one real rpcd response against independent expected fields.
    # Perform all JSON checks inside the VM: no keys are logged or copied.
    {
        profile_expected "$profile" "$HPK" | while IFS='|' read -r name value; do
            [ -n "$name" ] || continue
            if [ "$name" = header_protection_key ] && [ "$value" != '(none)' ]; then
                value='(hidden)'
            fi
            printf '%s|%s\n' "$name" "$value"
        done
        printf 'name|awgtest\npublic_key|%s\nlisten_port|51820\n' "$PUB_A"
        printf 'peers[0].public_key|%s\n' "$PUB_B"
        printf 'peers[0].allowed_ips[0]|10.10.0.2/32\n'
        if [ "$profile" = baseline ]; then
            printf 'peers[0].persistent_keepalive|25\n'
        else
            printf 'peers[0].persistent_keepalive|20-30\n'
        fi
    } | vm_ssh "$VM_A" '
        set -e
        rpc=$(ubus call luci.amneziawg getAwgInstances)
        while IFS="|" read -r name expected; do
            if [ "$expected" = "(null)" ]; then
                # jsonfilter may return no text for JSON null. Check the
                # instance JSON to distinguish null from a missing field or string.
                printf "%s" "$rpc" | jsonfilter -e "@.awgtest" |
                    grep -Eq "\"$name\"[[:space:]]*:[[:space:]]*null[[:space:]]*[,}]" || {
                    echo "RPC field $name is not null" >&2
                    exit 1
                }
                continue
            fi
            actual=$(printf "%s" "$rpc" | jsonfilter -e "@.awgtest.$name") || {
                echo "Missing RPC field $name" >&2
                exit 1
            }
            [ "$actual" = "$expected" ] || {
                echo "RPC field $name differs" >&2
                exit 1
            }
        done
        for name in "peers[0].latest_handshake" "peers[0].transfer_rx" "peers[0].transfer_tx"; do
            actual=$(printf "%s" "$rpc" | jsonfilter -e "@.awgtest.$name")
            [ "$actual" -gt 0 ] || exit 1
        done
        for name in private_key "peers[0].private_key" "peers[0].preshared_key"; do
            actual=$(printf "%s" "$rpc" | jsonfilter -e "@.awgtest.$name" 2>/dev/null || true)
            [ -z "$actual" ] || {
                echo "RPC unexpectedly includes sensitive field $name" >&2
                exit 1
            }
        done
    ' || fail "RPC mapping check failed ($profile)"
}

check_profile() {
    profile=$1
    assert_profile "$profile" "$VM_A"
    assert_profile "$profile" "$VM_B"
    ping_check "$VM_A" 10.10.0.2
    ping_check "$VM_B" 10.10.0.1
    assert_traffic "$VM_A" "$PUB_B"
    assert_traffic "$VM_B" "$PUB_A"
    assert_rpcd "$profile"
    printf '[PASS] %s: effective settings, handshake and traffic in both directions\n' "$profile"
}

check_profile baseline
for profile in obfuscated protected baseline; do
    stop_interface "$VM_A"
    stop_interface "$VM_B"
    apply_profile "$profile" "$VM_A"
    apply_profile "$profile" "$VM_B"
    wait_interface "$VM_A"
    wait_interface "$VM_B"
    check_profile "$profile"
done

# Real watchdog/procd/DNS regression. Stop the remote interface until the
# endpoint has changed so a roaming packet cannot make this test pass.
# The DNS record is private to the disposable VM and never queries the
# public Internet. We do not wait minutes to force stale handshakes here:
# the deterministic watchdog suite exercises that threshold.
set_watchdog_dns() {
    address=$1
    vm_ssh "$VM_A" "
        uci set dhcp.awg_watchdog_test=domain
        uci set dhcp.awg_watchdog_test.name='awg-watchdog.test'
        uci set dhcp.awg_watchdog_test.ip='$address'
        uci commit dhcp
        /etc/init.d/dnsmasq restart
    " || fail 'Cannot update the VM DNS fixture'
    attempt=0
    while ! vm_ssh "$VM_A" "
        nslookup awg-watchdog.test 2>/dev/null |
            awk '/^Address:/ { if (++n > 1) print \$2 }' |
            grep -qxF '$address'
    "; do
        attempt=$((attempt + 1))
        [ "$attempt" -lt 30 ] || fail "VM DNS did not resolve awg-watchdog.test to $address"
        sleep 1
    done
}

watchdog_running() {
    vm_ssh "$VM_A" '
        ubus call service list "{\"name\":\"amneziawg_watchdog_awgtest\"}" |
            jsonfilter -e "@.amneziawg_watchdog_awgtest.instances.main.running" |
            grep -qx true
    '
}

watchdog_absent() {
    # Query success is required; a broken ubus call is not a successful stop.
    vm_ssh "$VM_A" '
        result=$(ubus call service list "{\"name\":\"amneziawg_watchdog_awgtest\"}") || exit 2
        service=$(printf "%s" "$result" | jsonfilter -e "@.amneziawg_watchdog_awgtest")
        [ -z "$service" ]
    '
}

wait_watchdog_endpoint() {
    expected=$1
    attempt=0
    while ! vm_ssh "$VM_A" "
        awg show awgtest endpoints |
            grep -F '$PUB_B' |
            grep -qF '$expected:51820'
    "; do
        attempt=$((attempt + 1))
        if [ "$attempt" -ge 45 ]; then
            vm_debug "$VM_A"
            fail "Watchdog did not set endpoint to $expected"
        fi
        sleep 1
    done
}

stop_interface "$VM_A"
stop_interface "$VM_B"
set_watchdog_dns 192.0.2.123
vm_ssh "$VM_A" '
    uci set network.awgtest.watchdog=1
    uci set network.awgtest.watchdog_interval=10
    uci set network.awgtest.handshake_check=0
    uci set network.awgtest.nohostroute=0
    uci set network.awgtest.tunlink=lan
    uci set network.awgpeer.endpoint_host=awg-watchdog.test
    uci set network.awgpeer.persistent_keepalive=20-30
    uci commit network
    ifup awgtest
' || fail 'Cannot configure the real DNS watchdog'
wait_interface "$VM_A"
wait_watchdog_endpoint 192.0.2.123
attempt=0
while ! watchdog_running; do
    attempt=$((attempt + 1))
    [ "$attempt" -lt 30 ] || fail 'Watchdog service is not running under procd'
    sleep 1
done
# Initial delay is 10 seconds; let the service process/cache the first answer.
sleep 12
set_watchdog_dns "$IP_B"
wait_watchdog_endpoint "$IP_B"
printf '[PASS] Real watchdog re-resolves a changed DNS endpoint under procd\n'

vm_ssh "$VM_B" 'ifup awgtest' || fail 'Cannot restart remote endpoint'
wait_interface "$VM_B"
ping_check "$VM_A" 10.10.0.2
ping_check "$VM_B" 10.10.0.1
assert_traffic "$VM_A" "$PUB_B"
assert_traffic "$VM_B" "$PUB_A"
printf '[PASS] Tunnel recovers after watchdog DNS update\n'

stop_interface "$VM_A"
attempt=0
while ! watchdog_absent; do
    attempt=$((attempt + 1))
    [ "$attempt" -lt 30 ] || fail 'Watchdog service still running after ifdown'
    sleep 1
done
vm_ssh "$VM_A" 'true' || fail 'SSH lost before watchdog teardown verification'
printf '[PASS] ifdown stops the real watchdog service\n'

printf '\n[PASS] All AmneziaWG VPN E2E checks passed\n'
