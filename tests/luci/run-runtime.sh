#!/bin/sh
# Real OpenWrt + LuCI E2E runtime with Playwright/Chromium, following the
# AntiBlock LuCI Docker test: build a prepared rootfs image, boot procd/ubus,
# run rpcd/uhttpd and drive the real LuCI interface from a browser container.
set -eu

ROOT_DIR=$(CDPATH='' cd "$(dirname "$0")/../.." && pwd)
TEST_DIR="$ROOT_DIR/tests/luci"
OPENWRT_VERSION=${OPENWRT_VERSION:-SNAPSHOT}
ROOTFS_IMAGE=${OPENWRT_ROOTFS_IMAGE:-ghcr.io/openwrt/rootfs:x86_64-$OPENWRT_VERSION}
RUNTIME_IMAGE="amneziawg-luci-e2e:${OPENWRT_VERSION}-$$"
STAGE="amneziawg-luci-stage-$$"
RUNTIME="amneziawg-luci-runtime-$$"
NETWORK="amneziawg-luci-net-$$"
E2E_PASSWORD=${E2E_PASSWORD:-amneziawg-luci-e2e-only}
E2E_KEEP=${E2E_KEEP:-0}
PLAYWRIGHT_VERSION=1.64.1
PLAYWRIGHT_IMAGE="amneziawg-luci-browser:v${PLAYWRIGHT_VERSION}-mcr"
ARTIFACT_DIR="$ROOT_DIR/tests/.artifacts"

cleanup() {
    if [ "$E2E_KEEP" = 1 ]; then
        printf '[INFO] Keeping E2E Docker containers and network\n'
        return
    fi
    docker rm -f "$RUNTIME" "$STAGE" >/dev/null 2>&1 || true
    docker network rm "$NETWORK" >/dev/null 2>&1 || true
    docker image rm "$RUNTIME_IMAGE" >/dev/null 2>&1 || true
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

[ "$#" -eq 3 ] || fail 'usage: tests/luci/run-runtime.sh <kmod.apk> <tools.apk> <luci.apk>'
KMOD_APK=$1
TOOLS_APK=$2
LUCI_APK=$3
[ -f "$KMOD_APK" ] || fail "kmod APK not found: $KMOD_APK"
[ -f "$TOOLS_APK" ] || fail "tools APK not found: $TOOLS_APK"
[ -f "$LUCI_APK" ] || fail "LuCI APK not found: $LUCI_APK"
case "$(basename "$KMOD_APK")" in
    kmod-amneziawg-*.apk | kmod-amneziawg_v*.apk) : ;;
    *) fail "Unexpected kmod APK name: $KMOD_APK" ;;
esac
case "$(basename "$TOOLS_APK")" in
    amneziawg-tools-*.apk | amneziawg-tools_v*.apk) : ;;
    *) fail "Unexpected tools APK name: $TOOLS_APK" ;;
esac
case "$(basename "$LUCI_APK")" in
    luci-proto-amneziawg-*.apk | luci-proto-amneziawg_v*.apk) : ;;
    *) fail "Unexpected LuCI APK name: $LUCI_APK" ;;
esac
command -v docker >/dev/null 2>&1 || fail 'docker is required'
docker info >/dev/null 2>&1 || fail 'Docker daemon is unavailable'

if ! docker image inspect "$PLAYWRIGHT_IMAGE" >/dev/null 2>&1; then
    printf '[INFO] Preparing browser image from Playwright base\n'
    docker build --platform linux/amd64 \
        -t "$PLAYWRIGHT_IMAGE" - <"$TEST_DIR/Dockerfile.browser" \
        || fail 'Cannot prepare browser image (JS dependency installation failed)'
fi

case "$OPENWRT_VERSION" in
    SNAPSHOT | *-SNAPSHOT) PULL_ROOTFS=1 ;;
    *)
        PULL_ROOTFS=0
        docker image inspect "$ROOTFS_IMAGE" >/dev/null 2>&1 || PULL_ROOTFS=1
        ;;
esac
if [ "$PULL_ROOTFS" -eq 1 ]; then
    printf '[INFO] Pulling official OpenWrt Docker rootfs: %s\n' "$ROOTFS_IMAGE"
    docker pull --platform linux/amd64 "$ROOTFS_IMAGE" \
        || fail 'Cannot pull official OpenWrt rootfs'
fi

docker run -d --platform linux/amd64 --name "$STAGE" "$ROOTFS_IMAGE" \
    /bin/sh -c 'while :; do sleep 3600; done' >/dev/null \
    || fail 'Cannot launch staging rootfs'

docker exec "$STAGE" /bin/sh -ec '
    if [ ! -x /sbin/init ]; then
        for script in /setup.sh /root/setup.sh /builder/setup.sh; do
            if [ -f "$script" ]; then
                cd / && /bin/sh "$script"
                break
            fi
        done
    fi
    test -x /sbin/init
    command -v apk
' || fail 'Cannot prepare OpenWrt rootfs'

docker cp "$KMOD_APK" "$STAGE:/tmp/kmod-amneziawg.apk" || fail 'Cannot copy kmod APK'
docker cp "$TOOLS_APK" "$STAGE:/tmp/amneziawg-tools.apk" || fail 'Cannot copy tools APK'
docker cp "$LUCI_APK" "$STAGE:/tmp/luci-proto-amneziawg.apk" || fail 'Cannot copy LuCI APK'

if ! docker exec "$STAGE" /bin/ash -ec '
    mkdir -p /var/lock
    apk update
    apk add luci
    apk add --allow-untrusted \
        /tmp/kmod-amneziawg.apk /tmp/amneziawg-tools.apk /tmp/luci-proto-amneziawg.apk
    apk info -e luci
    apk info -e kmod-amneziawg
    apk info -e amneziawg-tools
    apk info -e luci-proto-amneziawg
    command -v uhttpd
    command -v rpcd
    test -r /lib/netifd/proto/amneziawg.uc
    test -x /usr/bin/awg
    test -e /www/luci-static/resources/protocol/amneziawg.js
    test -e /usr/share/rpcd/ucode/luci.amneziawg
    test -e /usr/share/rpcd/acl.d/luci-amneziawg.json
    grep -q "awgCheckJc" /www/luci-static/resources/protocol/amneziawg.js

    # ujail namespace creation is denied by non-privileged Docker; disable
    # only the test-image jail declarations, not package files.
    for service in uhttpd rpcd; do
        if [ -f "/etc/init.d/$service" ]; then
            sed -i "s/procd_add_jail/: &/g" "/etc/init.d/$service"
        fi
    done
    rm -f /tmp/kmod-amneziawg.apk /tmp/amneziawg-tools.apk /tmp/luci-proto-amneziawg.apk
'; then
    docker exec "$STAGE" /bin/ash -c \
        'apk info -vv 2>&1 | head -60
         ls -l /www/luci-static/resources/protocol 2>&1 || true' >&2 || true
    docker logs "$STAGE" >&2 || true
    fail 'Cannot install LuCI and local APKs in OpenWrt rootfs'
fi
printf '[PASS] OpenWrt + LuCI + AmneziaWG APKs installed\n'

docker exec -e "E2E_PASSWORD=$E2E_PASSWORD" "$STAGE" /bin/ash -ec \
    'printf "%s\n%s\n" "$E2E_PASSWORD" "$E2E_PASSWORD" | passwd root' \
    || fail 'Cannot assign root password in disposable OpenWrt image'
docker commit "$STAGE" "$RUNTIME_IMAGE" >/dev/null \
    || fail 'Cannot commit prepared rootfs'
docker rm -f "$STAGE" >/dev/null || fail 'Cannot stop staging container'

docker network create "$NETWORK" >/dev/null || fail 'Cannot create Docker network'
docker run -d \
    --name "$RUNTIME" \
    --hostname openwrt-luci-e2e \
    --cap-add NET_ADMIN --cap-add NET_RAW --cap-drop MKNOD \
    --network "$NETWORK" \
    -p 127.0.0.1::80 \
    -v "$TEST_DIR:/tests:ro" \
    "$RUNTIME_IMAGE" /bin/ash /tests/openwrt-init.sh >/dev/null \
    || fail 'Cannot boot OpenWrt runtime'

booted=0
attempt=0
while [ "$attempt" -lt 60 ]; do
    if docker exec "$RUNTIME" ubus call system board >/dev/null 2>&1; then
        booted=1
        break
    fi
    attempt=$((attempt + 1))
    sleep 1
done
[ "$booted" -eq 1 ] || fail 'OpenWrt procd/ubus did not start'
printf '[PASS] Real OpenWrt procd/ubus started\n'

if ! docker exec "$RUNTIME" /bin/ash -ec '
    /etc/init.d/rpcd start
    /etc/init.d/uhttpd start
    uci show network.awgtest
'; then
    fail 'Cannot start rpcd/uhttpd or the seeded awgtest interface is missing'
fi

ready=0
attempt=0
while [ "$attempt" -lt 60 ]; do
    if docker exec "$RUNTIME" /bin/ash -ec '
        wget --no-proxy -q -O /dev/null http://127.0.0.1/
        wget --no-proxy -q -O /dev/null \
            http://127.0.0.1/luci-static/resources/luci.js
        wget --no-proxy -q -O /dev/null \
            http://127.0.0.1/luci-static/resources/protocol/amneziawg.js
    '; then
        ready=1
        break
    fi
    attempt=$((attempt + 1))
    sleep 1
done
if [ "$ready" -ne 1 ]; then
    printf '[INFO] OpenWrt HTTP diagnostics:\n' >&2
    docker exec "$RUNTIME" /bin/ash -c '
        ubus call service list "{\"name\":\"uhttpd\"}" 2>&1 || true
        netstat -lnt 2>&1 || true
        wget --no-proxy -T 5 -O /dev/null http://127.0.0.1/ 2>&1 || true
        logread 2>&1 | tail -40 || true
    ' >&2 || true
    docker logs "$RUNTIME" >&2 || true
    fail 'OpenWrt HTTP/static resources unavailable'
fi
printf '[PASS] OpenWrt HTTP server and AmneziaWG LuCI assets respond\n'

mkdir -p "$ARTIFACT_DIR"
printf '[INFO] Browser image: %s\n' "$PLAYWRIGHT_IMAGE"
if ! docker run --rm --init --shm-size=512m \
    --network "$NETWORK" \
    -v "$TEST_DIR:/tests:ro" \
    -v "$ARTIFACT_DIR:/artifacts" \
    -e "E2E_LUCI_URL=http://$RUNTIME" \
    -e "E2E_PASSWORD=$E2E_PASSWORD" \
    -e "E2E_SCREENSHOTS=${E2E_SCREENSHOTS:-0}" \
    "$PLAYWRIGHT_IMAGE" node /tests/browser.js; then
    printf '\n[INFO] OpenWrt runtime diagnostics:\n' >&2
    docker exec "$RUNTIME" /bin/ash -c '
        uci show network.awgtest 2>&1 || true
        logread 2>&1 | tail -40 || true
    ' >&2 || true
    fail 'Browser/OpenWrt LuCI E2E checks failed'
fi

printf '\n[PASS] All real LuCI/OpenWrt E2E checks passed\n'
