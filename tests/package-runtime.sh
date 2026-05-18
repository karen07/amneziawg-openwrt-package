#!/bin/sh
# Package E2E runtime: install the locally built APKs into an official OpenWrt
# rootfs container and run tests/package-tests.sh on the real BusyBox ash.
set -u

ROOT_DIR=$(CDPATH='' cd "$(dirname "$0")/.." && pwd)
TEST_DIR="$ROOT_DIR/tests"
OPENWRT_VERSION=${OPENWRT_VERSION:-SNAPSHOT}
ROOTFS_IMAGE=${OPENWRT_ROOTFS_IMAGE:-ghcr.io/openwrt/rootfs:x86_64-$OPENWRT_VERSION}
STAGE="amneziawg-package-stage-$$"
E2E_KEEP=${E2E_KEEP:-0}

cleanup() {
    if [ "$E2E_KEEP" = 1 ]; then
        printf '[INFO] Keeping E2E Docker container: %s\n' "$STAGE"
        return
    fi
    docker rm -f "$STAGE" >/dev/null 2>&1 || true
}
trap cleanup EXIT INT TERM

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

[ "$#" -eq 2 ] || fail 'usage: tests/package-runtime.sh <kmod.apk> <tools.apk>'
KMOD_APK=$1
TOOLS_APK=$2
[ -f "$KMOD_APK" ] || fail "kmod APK not found: $KMOD_APK"
[ -f "$TOOLS_APK" ] || fail "tools APK not found: $TOOLS_APK"
case "$(basename "$KMOD_APK")" in
    kmod-amneziawg-*.apk | kmod-amneziawg_v*.apk) : ;;
    *) fail "Unexpected kmod APK name: $KMOD_APK" ;;
esac
case "$(basename "$TOOLS_APK")" in
    amneziawg-tools-*.apk | amneziawg-tools_v*.apk) : ;;
    *) fail "Unexpected tools APK name: $TOOLS_APK" ;;
esac

command -v docker >/dev/null 2>&1 || fail 'docker is required'
docker info >/dev/null 2>&1 || fail 'Docker daemon is unavailable'

# Nightly rootfs tags move; refresh them. Release images are cached locally.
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

printf '\n[INFO] Installing APKs in OpenWrt %s x86/64 rootfs\n' "$OPENWRT_VERSION"
docker run -d --platform linux/amd64 \
    --name "$STAGE" \
    -v "$TEST_DIR:/tests:ro" \
    -v "$ROOT_DIR/amneziawg-tools/files:/tools-source:ro" \
    "$ROOTFS_IMAGE" \
    /bin/ash -c 'while :; do sleep 3600; done' >/dev/null \
    || fail 'Cannot start OpenWrt staging container'

running=0
attempt=0
while [ "$attempt" -lt 30 ]; do
    if docker exec "$STAGE" true >/dev/null 2>&1; then
        running=1
        break
    fi
    attempt=$((attempt + 1))
    sleep 0.25
done
[ "$running" -eq 1 ] || fail 'OpenWrt staging container did not start'

docker cp "$KMOD_APK" "$STAGE:/tmp/kmod-amneziawg.apk" \
    || fail 'Cannot copy kmod APK'
docker cp "$TOOLS_APK" "$STAGE:/tmp/amneziawg-tools.apk" \
    || fail 'Cannot copy tools APK'

if ! docker exec "$STAGE" /bin/ash -ec '
    mkdir -p /var/lock /etc/config
    apk update
    apk add --allow-untrusted \
        /tmp/kmod-amneziawg.apk /tmp/amneziawg-tools.apk
    apk info -e kmod-amneziawg
    apk info -e amneziawg-tools
    rm -f /tmp/kmod-amneziawg.apk /tmp/amneziawg-tools.apk
'; then
    docker exec "$STAGE" /bin/ash -c 'apk info -vv 2>&1 | head -40' >&2 || true
    docker logs "$STAGE" >&2 || true
    fail 'Cannot install local APKs and their feed dependencies'
fi
printf '[PASS] APKs installed with dependencies\n'

if ! docker exec "$STAGE" /bin/ash /tests/package-tests.sh; then
    printf '\n[INFO] Container diagnostics:\n' >&2
    docker exec "$STAGE" /bin/ash -c '
        echo "--- /lib/netifd/proto ---"
        ls -l /lib/netifd/proto 2>&1 || true
        echo "--- /lib/modules/amneziawg ---"
        find /lib/modules -name "amneziawg*" 2>&1 || true
        echo "--- installed packages ---"
        apk info -e kmod-amneziawg amneziawg-tools 2>&1 || true
        echo "--- /etc/config/network ---"
        cat /etc/config/network 2>&1 || true
    ' >&2 || true
    fail 'Package/service E2E checks failed'
fi

docker exec "$STAGE" /bin/ash /tests/watchdog-tests.sh /usr/bin/amneziawg_watchdog \
    || fail 'Installed watchdog regression checks failed'
docker exec "$STAGE" /bin/ash /tests/tools-shell-tests.sh \
    /tools-source /usr/bin/amneziawg_up_route \
    || fail 'Shell migration/installed host-route regression checks failed'

printf '\n[PASS] All package E2E checks passed\n'
