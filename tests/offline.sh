#!/bin/sh
# Fast regression suite, no downloads, privileged commands or Docker needed.
set -eu
TEST_DIR=$(CDPATH='' cd "$(dirname "$0")" && pwd)
python3 "$TEST_DIR/generator-tests.py"
node "$TEST_DIR/luci/import-tests.js"
sh "$TEST_DIR/vpn/profile-tests.sh"
sh "$TEST_DIR/watchdog-tests.sh"
sh "$TEST_DIR/tools-shell-tests.sh"
