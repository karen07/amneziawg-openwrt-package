#!/bin/sh
set -eu

branch=$(git symbolic-ref --quiet --short HEAD) || {
    printf 'rebuild-commits.sh: HEAD is not on a branch\n' >&2
    exit 1
}

unexpected=$(
    git ls-files --others --exclude-standard -- . \
        ':(exclude)generate.py' \
        ':(exclude)AGENTS.md' \
        ':(exclude)rebuild-commits.sh' \
        ':(exclude)README.md' \
        ':(exclude)VALIDATION.md' \
        ':(exclude)LICENSE' \
        ':(exclude)openwrt-build.env' \
        ':(exclude)tests' \
        ':(exclude)assets' \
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

main_dir=$(pwd)
original_head=$(git rev-parse HEAD)
root=$(git rev-list --max-parents=0 HEAD | head -n 1)
tmp=$(mktemp -d)
worktree="$tmp/worktree"

cleanup() {
    cd "$main_dir" 2>/dev/null || true
    git worktree remove --force "$worktree" >/dev/null 2>&1 || rm -rf "$worktree"
    git worktree prune
    rm -rf "$tmp"
}
trap cleanup 0
trap 'exit 1' INT TERM HUP

# Build the new history in a scratch worktree, so that the current branch and
# working tree are only touched after all stages have been generated.
git worktree add --quiet --detach "$worktree" HEAD

# Copy the current working tree (including uncommitted input changes) into the
# scratch worktree; the package directories are regenerated from scratch there.
rm -rf "$worktree/amneziawg" "$worktree/amneziawg-tools" "$worktree/luci-proto-amneziawg"
tar -C "$main_dir" --exclude=.git --exclude=.openwrt-build \
    --exclude=.openwrt-build-e2e.sh --exclude=tests/.artifacts --exclude=__pycache__ \
    -cf - . | tar -C "$worktree" -xf -

# tar only adds and overwrites; also propagate files deleted from the main
# working tree so that removals are part of the rebuilt history.
git -C "$main_dir" ls-tree -r --name-only HEAD | while IFS= read -r path; do
    if [ ! -e "$main_dir/$path" ]; then
        rm -f "$worktree/$path"
    fi
done

cd "$worktree"
git reset -q "$root"
git add -A
git rm -r --cached --quiet --ignore-unmatch amneziawg amneziawg-tools luci-proto-amneziawg
if ! git diff --cached --quiet; then
    git commit --amend -m "Add AmneziaWG package generator and build scripts"
fi
rm -rf amneziawg amneziawg-tools luci-proto-amneziawg

stage() {
    ./generate.py all --stage "$1" --snapshot-dir "$tmp/upstream"
    git add -A -- 'amneziawg*' 'luci-proto-amneziawg'
    ./generate.py check-stage --stage "$1"
    git commit -m "$2"
}

./generate.py snapshot --snapshot-dir "$tmp/upstream"

stage vanilla "Import vanilla WireGuard packages"
stage files "Rename WireGuard package files to AmneziaWG"
stage text "Rename WireGuard identifiers to AmneziaWG"
stage awg-kmod "Add AmneziaWG kernel module package"
stage awg-tools "Add AmneziaWG tools and proto script changes"
stage awg-luci "Add AmneziaWG LuCI changes"

commits=$(git rev-list --count HEAD)
if [ "$commits" -ne 7 ]; then
    printf 'rebuild-commits.sh: expected 7 commits after generation, got %s; %s is unchanged\n' \
        "$commits" "$branch" >&2
    exit 1
fi

./generate.py check-generated --snapshot-dir "$tmp/upstream"

new=$(git rev-parse HEAD)
if [ "$(git -C "$main_dir" rev-parse HEAD)" != "$original_head" ] \
    || [ "$(git -C "$main_dir" symbolic-ref --quiet --short HEAD)" != "$branch" ]; then
    printf 'rebuild-commits.sh: branch or HEAD changed; refusing reset\n' >&2
    exit 1
fi
git -C "$main_dir" reset --hard --quiet "$new"
printf '%s updated to %s\n' "$branch" "$new"
