# Instructions for agents working on this repository

`main` is exactly the seven generator-stage commits produced by
`rebuild-commits.sh`:

1. Add AmneziaWG package generator and build scripts
1. Import vanilla WireGuard packages
1. Rename WireGuard package files to AmneziaWG
1. Rename WireGuard identifiers to AmneziaWG
1. Add AmneziaWG kernel module package
1. Add AmneziaWG tools and proto script changes
1. Add AmneziaWG LuCI changes

Each commit is a stage diff; there are no ordinary commits on top.

## Editing

- Never add ordinary commits to `main`. After changing `generate.py`,
  `assets/`, `README.md`, `AGENTS.md` or anything else, run
  `./rebuild-commits.sh`, then check that the rebuilt tree equals the tree
  you had plus your intended change.
- The generated packages are produced by `generate.py`: `amneziawg-tools/`
  and `luci-proto-amneziawg/` derive from upstream WireGuard packages, while
  `amneziawg/Makefile` is generated from the pinned AmneziaWG kernel module
  version. Change the generator, not the generated files by hand.
- Do not add a `po/` directory to `luci-proto-amneziawg`: LuCI scans protocol
  strings into `modules/luci-base/po/templates/base.pot` with
  `build/mkbasepot.sh`, like for the other protocol packages.
- LuCI protocol icons live in `assets/` and are submitted to luci-base; do
  not put them back into `luci-proto-amneziawg`.
- Run `./generate.py check`, `sh tests/offline.sh` (generator, LuCI,
  VPN profiles, watchdog and shell integration tests) and the workspace
  formatter (`/home/karen/git/format.py`) before committing.
- Do not leave clones, copies or `.tmp-*` directories inside the repository:
  `rebuild-commits.sh` rejects untracked files outside the allowlisted input
  paths, while untracked files under `tests/` would be copied into the first
  stage commit. Use `mktemp` outside the repository.
- Force-pushing rewritten history or moving the release tag requires the
  owner's explicit approval.

## Upstream baselines

- The generated packages use `OPENWRT_REF=master` (the ucode
  `wireguard-tools` baseline) and `LUCI_REF=master` (the current LuCI
  `luci-proto-wireguard` baseline) by default. Do not move them unless the
  task is explicitly to do so.
- `AWG_TOOLS_VERSION` and `AWG_KERNEL_VERSION` in `generate.py` are pinned.
  Do not change them without the owner's approval;
  after a bump run `./generate.py check` and review the upstream contract
  checks (`src/junk.c`, `src/send.c`, `src/header_protection.h`,
  `src/config.c`, `src/show.c`).
- New or changed AmneziaWG options go through `AWG_OPTS` in `generate.py`:
  the tools script, the LuCI option names and validators, and the rpcd/status
  fields derive from it. Keep the hand-written option lists in `README.md`
  and `VALIDATION.md` in sync. Do not edit the generated option lists by
  hand.

## Expected stage diffs

- `rebuild-commits.sh` captures the freshest configured refs and pinned AWG
  archives in a temporary snapshot once per run. Do not fetch moving refs
  again during that run. It validates each staged diff and independently
  checks final package contents and executable bits using
  `generate.py check-generated --snapshot-dir ...` before updating the branch.
- Standalone `generate.py check` checks the upstream contract;
  `generate.py check-generated` compares the generated tree with a fresh
  snapshot (or the explicitly supplied snapshot).

`rebuild-commits.sh` must reproduce these stage diffs; anything else in a
stage diff is a bug and needs review:

- `awg-kmod`: only `amneziawg/Makefile`;
- `awg-tools`: `amneziawg-tools/Makefile`,
  `amneziawg-tools/files/amneziawg.uc`, the SPDX license header and AWG
  keepalive-range adaptation of `amneziawg-tools/files/amneziawg_watchdog`,
  and the SPDX license headers of `amneziawg-tools/files/amneziawg_up_route`
  and `amneziawg-tools/files/amneziawg-tools.defaults`;
- `awg-luci`: `luci-proto-amneziawg/Makefile`, `protocol/amneziawg.js`,
  `view/amneziawg/status.js`, `rpcd/ucode/luci.amneziawg`;

After a change, also compare the `text` stage with the final tree and check
that only the AmneziaWG-specific files above differ.

## Upstream pull requests

- The repository version of `luci-proto-amneziawg` and the upstream pull
  request are generated from the same LuCI `master` baseline and differ only
  in `include $(TOPDIR)/feeds/luci/luci.mk` instead of `include ../../luci.mk`
  and an explicit `PKG_NAME:=luci-proto-amneziawg` in the repository
  Makefile. The explicit name is required because the local build copies the
  package into a directory whose name differs from the package name, so
  `luci.mk` cannot derive it from the directory. Do not add `PKG_VERSION`,
  `LUCI_NAME` or `LUCI_MAINTAINER`; `luci.mk` derives the version itself.
- Keep the LuCI options consistent with what `amneziawg-tools` implements.
  The current tools package follows the master `wireguard.uc` protocol
  handler, so the master-only WireGuard watchdog options (`watchdog`,
  `watchdog_interval`, `handshake_check` and the per-peer `watchdog` flag)
  stay in the generated LuCI package; `tunlink` is supported.
- The master OpenWrt implementation of `amneziawg-tools` is installed as
  `/lib/netifd/proto/amneziawg.uc` (ucode handler) together with
  `/usr/bin/amneziawg_up_route` and
  `/etc/uci-defaults/16_amneziawg-tools`. The generator adds the AWG
  interface options to the handler and adds or normalizes the SPDX
  `GPL-2.0-only` headers of the tools files and the kernel module Makefile
  to match upstream `openwrt/packages` style. The watchdog uses the upper
  bound of a validated AWG PersistentKeepalive range for the existing
  WireGuard handshake expiry formula.
- Never add `Signed-off-by` in commits or patches; the owner adds it.
- Never claim a test that did not run: `./generate.py check` and package
  builds prove only generation and build; run the relevant E2E tests in
  `tests/` and try behaviour changes on the device.

## Release

- A release is built by CI from the pushed tag `v<OpenWrt version>`.
- When the history is rewritten, reset the release, the tag and the old CI
  runs before pushing the new history and the tag; ask the owner first.
