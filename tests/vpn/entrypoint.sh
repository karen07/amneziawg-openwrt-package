#!/bin/sh
# Starts one OpenWrt VM inside the Docker container. The rootfs is a qcow2
# overlay on the read-only base image; APKs are served over HTTP to the VM
# via the QEMU user-network gateway (10.0.2.2).
set -eu

: "${E2E_VM_BASE:?}"
: "${E2E_APK_DIR:=/apks}"
: "${E2E_VM_NAME:?}"

qemu-img create -f qcow2 -b "$E2E_VM_BASE" -F raw /tmp/disk.qcow2 >/dev/null

busybox httpd -f -p 8000 -h "$E2E_APK_DIR" >/tmp/httpd.log 2>&1 &
httpd_pid=$!
trap 'kill "$httpd_pid" 2>/dev/null || true' EXIT INT TERM

if [ -e /dev/kvm ] && [ -r /dev/kvm ] && [ -w /dev/kvm ]; then
    set -- -enable-kvm -cpu host
else
    printf '[WARN] /dev/kvm is unavailable, using TCG\n' >&2
    set -- -cpu max
fi

exec qemu-system-x86_64 \
    "$@" \
    -smp 2 -m 256M \
    -drive file=/tmp/disk.qcow2,format=qcow2,if=virtio \
    -netdev "user,id=n0,hostfwd=tcp:127.0.0.1:2222-:22,hostfwd=udp:0.0.0.0:51820-:51820" \
    -device virtio-net-pci,netdev=n0 \
    -display none \
    -serial file:/tmp/console.log
