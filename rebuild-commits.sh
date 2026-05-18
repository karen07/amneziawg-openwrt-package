#!/bin/sh
set -e

unexpected=$(
    git ls-files --others --exclude-standard -- . \
        ':(exclude)generate.py' \
        ':(exclude)rebuild-commits.sh' \
        ':(exclude)README.md' \
        ':(exclude)LICENSE' \
        ':(exclude)openwrt-build.env' \
        ':(exclude).github' \
        ':(exclude).gitignore' \
        ':(exclude)amneziawg' \
        ':(exclude)amneziawg-tools' \
        ':(exclude)luci-proto-amneziawg'
)
if [ -n "$unexpected" ]; then
    printf 'unexpected untracked files:\n%s\n' "$unexpected" >&2
    exit 1
fi

root=$(git rev-list --max-parents=0 HEAD | head -n 1)

git reset -q "$root"
git add -A
git rm -r --cached --quiet --ignore-unmatch amneziawg amneziawg-tools luci-proto-amneziawg
if ! git diff --cached --quiet; then
    git commit --amend -m "Add AmneziaWG package generator and build scripts"
fi
rm -rf amneziawg amneziawg-tools luci-proto-amneziawg

stage() {
    ./generate.py all --stage "$1"
    git add -A -- 'amneziawg*' 'luci-proto-amneziawg'
    git diff --cached --quiet || git commit -m "$2"
}

stage vanilla "Import vanilla WireGuard packages"
stage files "Rename WireGuard package files to AmneziaWG"
stage text "Rename WireGuard identifiers to AmneziaWG"
stage full "Add AmneziaWG-specific changes"
