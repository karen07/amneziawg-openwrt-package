#!/bin/sh
# LuCI E2E entry point. Builds all repository packages with the shared OpenWrt
# builder (or uses E2E_KMOD_APK/E2E_TOOLS_APK/E2E_LUCI_APK) and runs
# tests/luci/run-runtime.sh.
set -eu

ROOT_DIR=$(CDPATH='' cd "$(dirname "$0")/../.." && pwd)
TEST_DIR="$ROOT_DIR/tests/luci"
ARTIFACT_DIR="$ROOT_DIR/tests/.artifacts"
OPENWRT_VERSION=${OPENWRT_VERSION:-SNAPSHOT}
export OPENWRT_VERSION

fail() {
    printf '[FAIL] %s\n' "$*" >&2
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

if [ -n "${E2E_KMOD_APK:-}" ] || [ -n "${E2E_TOOLS_APK:-}" ] || [ -n "${E2E_LUCI_APK:-}" ]; then
    [ -n "${E2E_KMOD_APK:-}" ] && [ -n "${E2E_TOOLS_APK:-}" ] && [ -n "${E2E_LUCI_APK:-}" ] \
        || fail 'Set E2E_KMOD_APK, E2E_TOOLS_APK and E2E_LUCI_APK together for prebuilt testing'
    KMOD_APK=$E2E_KMOD_APK
    TOOLS_APK=$E2E_TOOLS_APK
    LUCI_APK=$E2E_LUCI_APK
    [ -f "$KMOD_APK" ] || fail "kmod APK not found: $KMOD_APK"
    [ -f "$TOOLS_APK" ] || fail "tools APK not found: $TOOLS_APK"
    [ -f "$LUCI_APK" ] || fail "LuCI APK not found: $LUCI_APK"
else
    PARENT_DIR=$(dirname "$ROOT_DIR")
    OPENWRT_BUILD_SH=${OPENWRT_BUILD_SH:-$PARENT_DIR/openwrt-package-ci/openwrt-build.sh}
    [ -f "$OPENWRT_BUILD_SH" ] || fail "Missing shared OpenWrt builder: $OPENWRT_BUILD_SH"
    mkdir -p "$ARTIFACT_DIR"
    BUILDER_COPY="$ROOT_DIR/.openwrt-build-e2e.sh"
    cp "$OPENWRT_BUILD_SH" "$BUILDER_COPY"
    chmod +x "$BUILDER_COPY"
    trap 'rm -f "$BUILDER_COPY"' EXIT INT TERM

    KMOD_NAME="kmod-amneziawg_v${OPENWRT_VERSION}_x86_64_x86_64.apk"
    TOOLS_NAME="amneziawg-tools_v${OPENWRT_VERSION}_x86_64_x86_64.apk"
    LUCI_NAME="luci-proto-amneziawg_v${OPENWRT_VERSION}_x86_64_x86_64.apk"
    rm -f "$ARTIFACT_DIR/$KMOD_NAME" "$ARTIFACT_DIR/$TOOLS_NAME" "$ARTIFACT_DIR/$LUCI_NAME"

    printf '[INFO] Building packages for OpenWrt %s x86/64\n' "$OPENWRT_VERSION"
    "$BUILDER_COPY" build-target all "$OPENWRT_VERSION" \
        x86 64 x86_64 "$ARTIFACT_DIR" \
        || fail 'OpenWrt SDK build failed'

    KMOD_APK="$ARTIFACT_DIR/$KMOD_NAME"
    TOOLS_APK="$ARTIFACT_DIR/$TOOLS_NAME"
    LUCI_APK="$ARTIFACT_DIR/$LUCI_NAME"
    [ -f "$KMOD_APK" ] || fail "kmod APK missing: $KMOD_APK"
    [ -f "$TOOLS_APK" ] || fail "tools APK missing: $TOOLS_APK"
    [ -f "$LUCI_APK" ] || fail "LuCI APK missing: $LUCI_APK"
fi

printf '[PASS] kmod APK: %s\n' "$KMOD_APK"
printf '[PASS] tools APK: %s\n' "$TOOLS_APK"
printf '[PASS] LuCI APK: %s\n' "$LUCI_APK"
exec "$TEST_DIR/run-runtime.sh" "$KMOD_APK" "$TOOLS_APK" "$LUCI_APK"
