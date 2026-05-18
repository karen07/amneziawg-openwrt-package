#!/bin/sh
# Runs inside the qemu image (mount the artifacts directory at /work).
# Downloads the official OpenWrt x86-64 ext4 image, enables DHCP on eth0 and
# installs an ephemeral SSH public key for the test control connection.
set -eu

: "${OPENWRT_VERSION:?}"
WORK_DIR=${WORK_DIR:-/work}
BASE_IMAGE="$WORK_DIR/openwrt-base-${OPENWRT_VERSION}.img"
READY_MARKER="$WORK_DIR/.openwrt-base-${OPENWRT_VERSION}.ready"

# Snapshot images move just like the SDK. Do not silently reuse a VM with
# yesterday's kernel ABI when the package builder has fetched a new SDK.
case "$OPENWRT_VERSION" in
    SNAPSHOT | *-SNAPSHOT) REFRESH=1 ;;
    *) REFRESH=0 ;;
esac
if [ "$REFRESH" = 0 ] && [ -f "$BASE_IMAGE" ] && [ -f "$READY_MARKER" ] \
    && [ "${E2E_REBUILD_VM_IMAGE:-0}" != 1 ]; then
    exit 0
fi

case "$OPENWRT_VERSION" in
    SNAPSHOT)
        DOWNLOAD_DIR=snapshots
        IMAGE_NAME=openwrt-x86-64-generic-ext4-combined.img.gz
        ;;
    [0-9]*.[0-9]*-SNAPSHOT)
        DOWNLOAD_DIR="releases/$OPENWRT_VERSION"
        IMAGE_NAME="openwrt-${OPENWRT_VERSION}-x86-64-generic-ext4-combined.img.gz"
        ;;
    [0-9]*.[0-9]*.[0-9]*)
        DOWNLOAD_DIR="releases/$OPENWRT_VERSION"
        IMAGE_NAME="openwrt-${OPENWRT_VERSION}-x86-64-generic-ext4-combined.img.gz"
        ;;
    *)
        printf 'Unsupported OpenWrt version: %s\n' "$OPENWRT_VERSION" >&2
        exit 1
        ;;
esac

URL="https://downloads.openwrt.org/$DOWNLOAD_DIR/targets/x86/64/$IMAGE_NAME"
ARCHIVE="$WORK_DIR/$IMAGE_NAME"

printf '[INFO] Downloading %s\n' "$URL"
if [ "$REFRESH" = 1 ] || [ ! -s "$ARCHIVE" ]; then
    curl -fsSL -o "$ARCHIVE.tmp" "$URL"
    mv "$ARCHIVE.tmp" "$ARCHIVE"
fi

if [ ! -s "$WORK_DIR/id_ed25519" ]; then
    ssh-keygen -q -t ed25519 -N '' -f "$WORK_DIR/id_ed25519"
fi

TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT INT TERM

IMAGE="$TMP_DIR/openwrt.img"
printf '[INFO] Extracting root filesystem from %s\n' "$IMAGE_NAME"
gzip -dc "$ARCHIVE" >"$IMAGE"
test -s "$IMAGE"

PART_LINE=$(sfdisk -d "$IMAGE" | grep -E '2 *: start=')
START=$(printf '%s\n' "$PART_LINE" | sed -n 's/.*start= *\([0-9][0-9]*\).*/\1/p')
SIZE=$(printf '%s\n' "$PART_LINE" | sed -n 's/.*size= *\([0-9][0-9]*\).*/\1/p')
[ -n "$START" ] && [ -n "$SIZE" ] || {
    printf 'Cannot parse rootfs partition from %s\n' "$IMAGE_NAME" >&2
    exit 1
}

ROOTFS="$TMP_DIR/rootfs.img"
dd if="$IMAGE" of="$ROOTFS" bs=512 skip="$START" count="$SIZE" status=none

cat >"$TMP_DIR/network" <<'EOF'
config interface 'loopback'
        option device 'lo'
        option proto 'static'
        option ipaddr '127.0.0.1'
        option netmask '255.0.0.0'

config globals 'globals'
        option ula_prefix 'fd00::/48'

config interface 'lan'
        option device 'eth0'
        option proto 'dhcp'
        option auto '1'
EOF

# Let netifd use our /etc/config/network instead of generating a static LAN.
debugfs -w -R 'rm /etc/board.d/99-default_network' "$ROOTFS" >/dev/null 2>&1 || true
debugfs -w -R "write $TMP_DIR/network /etc/config/network" "$ROOTFS" >/dev/null 2>&1
debugfs -w -R "write $WORK_DIR/id_ed25519.pub /etc/dropbear/authorized_keys" \
    "$ROOTFS" >/dev/null 2>&1

dd if="$ROOTFS" of="$IMAGE" bs=512 seek="$START" conv=notrunc status=none
mv "$IMAGE" "$BASE_IMAGE"
touch "$READY_MARKER"
printf '[PASS] OpenWrt VM base image: %s\n' "$BASE_IMAGE"
