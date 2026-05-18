#!/usr/bin/env python3
# Copyright (C) 2026 Karen Khachatryan <karen0734@gmail.com>
# SPDX-License-Identifier: AGPL-3.0-only
# GitHub: https://github.com/karen07

from __future__ import annotations

import argparse
import hashlib
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import urllib.request
from dataclasses import dataclass
from pathlib import Path


@dataclass(frozen=True)
class AwgOpt:
    name: str
    kind: str
    placeholder: str | None
    description: str
    lo: int | None = None
    hi: int | None = None
    secret: bool = False
    check: str | None = None

    @property
    def lower(self) -> str:
        return self.name.lower()

    @property
    def snake(self) -> str:
        value = re.sub(r"([A-Z]+)([A-Z][a-z])", r"\1_\2", self.name)
        value = re.sub(r"([a-z0-9])([A-Z])", r"\1_\2", value)
        return value.lower()

    @property
    def uci(self) -> str:
        return f"awg_{self.snake}"

    @property
    def luci_datatype(self) -> str:
        if self.kind == "int":
            if self.lo is not None and self.hi is not None:
                return f"and(uinteger,range({self.lo},{self.hi}))"

            return "uinteger"

        return "string"


AWG_OPTS = [
    AwgOpt(
        "Jc",
        "int",
        "e.g. 4",
        "Junk packet count, 0-65535 (recommended 4-12).",
        lo=0,
        hi=65535,
        check="jc",
    ),
    AwgOpt(
        "Jmin",
        "int",
        "e.g. 64",
        "Junk packet minimum size, 0-65535 bytes.",
        lo=0,
        hi=65535,
        check="jmin",
    ),
    AwgOpt(
        "Jmax",
        "int",
        "e.g. 205",
        "Junk packet maximum size, 0-65535 bytes.",
        lo=0,
        hi=65535,
        check="jmax",
    ),
    AwgOpt(
        "S1",
        "int",
        "e.g. 56",
        "Handshake initiation random prefix size, 0-65535 bytes.",
        lo=0,
        hi=65535,
        check="padding",
    ),
    AwgOpt(
        "S2",
        "int",
        "e.g. 48",
        "Handshake response random prefix size, 0-65535 bytes.",
        lo=0,
        hi=65535,
        check="padding",
    ),
    AwgOpt(
        "S3",
        "int",
        "e.g. 32",
        "Cookie reply random prefix size, 0-65535 bytes.",
        lo=0,
        hi=65535,
        check="padding",
    ),
    AwgOpt(
        "S4",
        "int",
        "e.g. 16",
        "Transport packet random prefix size, 0-65535 bytes.",
        lo=0,
        hi=65535,
        check="padding",
    ),
    AwgOpt(
        "H1",
        "string",
        "e.g. 135792468-135903579",
        "Handshake initiation packet type header. "
        "Number or range, 0-4294967295. "
        "H1-H4 ranges must not overlap.",
        check="header",
    ),
    AwgOpt(
        "H2",
        "string",
        "e.g. 864201357-864312468",
        "Handshake response packet type header. "
        "Number or range, 0-4294967295. "
        "H1-H4 ranges must not overlap.",
        check="header",
    ),
    AwgOpt(
        "H3",
        "string",
        "e.g. 2198765432-2198876543",
        "Handshake cookie packet type header. "
        "Number or range, 0-4294967295. "
        "H1-H4 ranges must not overlap.",
        check="header",
    ),
    AwgOpt(
        "H4",
        "string",
        "e.g. 4012345678-4012456789",
        "Transport packet type header. "
        "Number or range, 0-4294967295. "
        "H1-H4 ranges must not overlap.",
        check="header",
    ),
    AwgOpt(
        "I1", "string", "<r 128>", "First special junk packet signature.", check="junk"
    ),
    AwgOpt("I2", "string", None, "Second special junk packet signature.", check="junk"),
    AwgOpt("I3", "string", None, "Third special junk packet signature.", check="junk"),
    AwgOpt("I4", "string", None, "Fourth special junk packet signature.", check="junk"),
    AwgOpt("I5", "string", None, "Fifth special junk packet signature.", check="junk"),
    AwgOpt(
        "HeaderProtectionKey",
        "string",
        None,
        "Header protection key shared by both sides. 32-byte Base64 key.",
        secret=True,
        check="hpk",
    ),
    AwgOpt(
        "ContentPaddingAddition",
        "string",
        None,
        "Content padding addition. Number or range, 0-65535 bytes.",
        check="u16range",
    ),
    AwgOpt(
        "RekeyAfterTime",
        "string",
        None,
        "Rekey after time. Number or range, 0-65535 seconds.",
        check="u16range",
    ),
    AwgOpt(
        "RekeyTimeout",
        "string",
        None,
        "Rekey timeout. Number or range, 0-65535 seconds.",
        check="u16range",
    ),
    AwgOpt(
        "RejectAfterTime",
        "string",
        None,
        "Reject after time. Number or range, 0-65535 seconds.",
        check="u16range",
    ),
    AwgOpt(
        "KeepaliveTimeout",
        "string",
        None,
        "Keepalive timeout. Number or range, 0-65535 seconds.",
        check="u16range",
    ),
    AwgOpt(
        "MaxHandshakeAttempts",
        "string",
        None,
        "Maximum handshake attempts. Number or range, 0-65535 attempts.",
        check="u16range",
    ),
    AwgOpt(
        "RandomTrailers",
        "bool",
        None,
        "Enable random packet trailers.",
    ),
    AwgOpt(
        "DisableCookies",
        "bool",
        None,
        "Disable cookie messages.",
    ),
]

# Cross-field rules of the kernel module that the generated UI has to mirror:
# HeaderProtectionKey is rejected unless S1-S4 are at
# least HEADER_PROTECTION_NONCE_SIZE bytes (read from the pinned kernel module
# sources), and the junk packet buffer is allocated with the size of Jmax, so
# Jmin must never exceed Jmax.

# The junk packet grammar mirrors the AmneziaWG kernel module (src/junk.c):
# accepted tags and their kinds.  The tag set is verified against the pinned
# module sources, the maximum packet size is read from them as well.
AWG_JUNK_HEX_TAG = "b"
AWG_JUNK_SIZE_TAGS = ("r", "rc", "rd")
AWG_JUNK_FLAG_TAGS = ("c", "t")
AWG_JUNK_FLAG_SIZE = 4

# Fixed packet sizes that the S1-S4 prefixes extend (kernel src/messages.h).
# The Amnezia client rejects equal totals (isPacketSizeEqual) and the
# RandomTrailers documentation warns about random sizes being misclassified.
# The kernel and amneziawg-go also match the H1-H4 header range, so this is a
# client-parity policy check, not a kernel classification requirement.
AWG_PADDING_BASE_SIZES = {"S1": 148, "S2": 92, "S3": 64, "S4": 32}

# Default H1-H4 values when a field is not set (kernel src/device.c); overlap
# validation resolves missing fields with them.
AWG_HEADER_DEFAULTS = {"H1": 1, "H2": 2, "H3": 3, "H4": 4}

# u16_range_t in the AWG tools and kernel module stores 16-bit ends, so a
# "number or range" value is limited to 0-65535.
AWG_U16_MAX = 65535

# Keys of the vanilla WireGuard [Interface]/[Peer] sections (handled by the
# generated proto script) and the one upstream-only peer key (parsed by tools,
# but the kernel module only accepts/echoes the flag with no per-peer
# state/effect and the userspace UAPI rejects it); everything else in tools'
# src/config.c must be in AWG_OPTS.
AWG_TOOLS_BASE_KEYS = {
    "ListenPort",
    "FwMark",
    "PrivateKey",
    "Endpoint",
    "PublicKey",
    "AllowedIPs",
    "PersistentKeepalive",
    "PresharedKey",
}
AWG_TOOLS_IGNORED_KEYS = {"AdvancedSecurity"}

# AWG_OPTS name -> field printed by src/show.c dump_print(); the interface
# fields of `awg show all dump` are indexed by the RPC in this order.
AWG_DUMP_FIELDS = {
    "Jc": "junk_packet_count",
    "Jmin": "junk_packet_min_size",
    "Jmax": "junk_packet_max_size",
    "S1": "init_packet_junk_size",
    "S2": "response_packet_junk_size",
    "S3": "cookie_reply_packet_junk_size",
    "S4": "transport_packet_junk_size",
    "H1": "init_header",
    "H2": "resp_header",
    "H3": "cookie_header",
    "H4": "transport_header",
    "I1": "i1",
    "I2": "i2",
    "I3": "i3",
    "I4": "i4",
    "I5": "i5",
    "HeaderProtectionKey": "header_protection_key",
    "ContentPaddingAddition": "content_padding_addition",
    "RekeyAfterTime": "rekey_after_time",
    "RekeyTimeout": "rekey_timeout",
    "RejectAfterTime": "reject_after_time",
    "KeepaliveTimeout": "keepalive_timeout",
    "MaxHandshakeAttempts": "max_handshake_attempts",
    "RandomTrailers": "random_trailers",
    "DisableCookies": "disable_cookies",
}


AWG_TOOLS_VERSION = "3.1.20260812"
AWG_TOOLS_RELEASE = "3"
AWG_KERNEL_VERSION = "3.1.20261113-02"
AWG_TOOLS_REPO = os.environ.get(
    "AWG_TOOLS_REPO",
    "https://github.com/amnezia-vpn/amneziawg-tools.git",
)
AWG_KERNEL_REPO = os.environ.get(
    "AWG_KERNEL_REPO",
    "https://github.com/amnezia-vpn/amneziawg-linux-kernel-module.git",
)
PROJECT_AUTHOR = "Karen Khachatryan"
PROJECT_EMAIL = "karen0734@gmail.com"
PROJECT_COPYRIGHT = f"Copyright (C) 2026 {PROJECT_AUTHOR} <{PROJECT_EMAIL}>"

# OpenWrt package maintainer. This is the maintainer of the OpenWrt packages,
# not the upstream Amnezia project authors.
AWG_MAINTAINER = f"{PROJECT_AUTHOR} <{PROJECT_EMAIL}>"

# Package license metadata comes from the actual generated package/upstream,
# not merely from the WireGuard OpenWrt package used as a generation template.
AWG_TOOLS_LICENSE = "GPL-2.0-only"
AWG_TOOLS_LICENSE_FILES = "COPYING"
AWG_KERNEL_LICENSE = "GPL-2.0-only"
AWG_KERNEL_LICENSE_FILES = "COPYING"
AWG_LUCI_LICENSE = "Apache-2.0"

AWG_LUCI_MK_INCLUDE = "include $(TOPDIR)/feeds/luci/luci.mk"
AWG_LUCI_NAME = "luci-proto-amneziawg"


OPENWRT_REPO = os.environ.get(
    "OPENWRT_REPO",
    "https://github.com/openwrt/openwrt.git",
)
OPENWRT_REF = os.environ.get("OPENWRT_REF", "master")
OPENWRT_WG_TOOLS_DIR = "package/network/utils/wireguard-tools"

LUCI_REPO = os.environ.get(
    "LUCI_REPO",
    "https://github.com/openwrt/luci.git",
)
LUCI_REF = os.environ.get("LUCI_REF", "master")
LUCI_WG_PROTO_DIR = "protocols/luci-proto-wireguard"

AWG_TOOLS_DIR = Path("amneziawg-tools")
AWG_FILES_DIR = AWG_TOOLS_DIR / "files"
AWG_TOOLS_PROTO_FILE = AWG_FILES_DIR / "amneziawg.uc"
AWG_TOOLS_WATCHDOG_FILE = AWG_FILES_DIR / "amneziawg_watchdog"
AWG_TOOLS_UP_ROUTE_FILE = AWG_FILES_DIR / "amneziawg_up_route"
AWG_TOOLS_DEFAULTS_FILE = AWG_FILES_DIR / "amneziawg-tools.defaults"

AWG_LUCI_DIR = Path("luci-proto-amneziawg")
AWG_LUCI_PROTO_FILE = (
    AWG_LUCI_DIR / "htdocs/luci-static/resources/protocol/amneziawg.js"
)
AWG_LUCI_STATUS_FILE = (
    AWG_LUCI_DIR / "htdocs/luci-static/resources/view/amneziawg/status.js"
)
AWG_LUCI_RPCD_FILE = AWG_LUCI_DIR / "root/usr/share/rpcd/ucode/luci.amneziawg"

AWG_KMOD_DIR = Path("amneziawg")
AWG_KMOD_MAKEFILE = AWG_KMOD_DIR / "Makefile"

OPENWRT_SRC_DIR = Path(".openwrt-wg-src")
LUCI_SRC_DIR = Path(".luci-proto-wireguard-src")


def run(cmd: list[str]) -> None:
    print("+", " ".join(cmd))
    subprocess.run(cmd, check=True)


def github_repo_url(repo: str) -> str:
    """Return a GitHub repository URL suitable for HTTP archive downloads."""

    repo = repo.rstrip("/")
    if repo.endswith(".git"):
        repo = repo[:-4]
    return repo


def github_codeload_base(repo: str) -> str:
    repo = github_repo_url(repo)
    prefix = "https://github.com/"

    if not repo.startswith(prefix):
        raise RuntimeError(f"not a GitHub repository URL: {repo}")

    repo_path = repo[len(prefix) :]
    return f"https://codeload.github.com/{repo_path}/tar.gz/refs/tags/"


def github_tag_archive_url(repo: str, version: str) -> str:
    return f"{github_codeload_base(repo)}v{version}?"


def apk_version(version: str) -> str:
    """Normalize numeric AWG versions to a restricted APK-compatible format."""

    package_version = version.replace("-", ".")
    if not re.fullmatch(r"[0-9]+(?:\.[0-9]+)*", package_version):
        raise RuntimeError(f"Unsupported upstream version: {version!r}")
    return package_version


def make_version(version: str) -> tuple[list[str], str]:
    if apk_version(version) == version:
        return [f"PKG_VERSION:={version}"], "$(PKG_VERSION)"

    return [
        f"PKG_UPSTREAM_VERSION:={version}",
        "PKG_VERSION:=$(subst -,.,$(PKG_UPSTREAM_VERSION))",
    ], "$(PKG_UPSTREAM_VERSION)"


ARCHIVE_CACHE: dict[str, bytes] = {}
SOURCE_SNAPSHOT: Path | None = None


def archive_bytes(repo: str, version: str) -> bytes:
    """Download a GitHub tag archive once so its readers share the download."""

    key = f"{repo}@{version}"
    data = ARCHIVE_CACHE.get(key)

    if data is None:
        url = github_tag_archive_url(repo, version)
        print(f"Fetching archive: {url}")
        request = urllib.request.Request(
            url,
            headers={"User-Agent": "amneziawg-openwrt-package/generate.py"},
        )
        with urllib.request.urlopen(request) as response:
            data = response.read()
        ARCHIVE_CACHE[key] = data

    return data


def archive_sha256(repo: str, version: str) -> str:
    source_hash = hashlib.sha256(archive_bytes(repo, version)).hexdigest()
    print(f"  PKG_HASH: {source_hash}")
    return source_hash


def archive_file(repo: str, version: str, path: str) -> str:
    """Return the text of path from the archive, e.g. src/header_protection.h."""

    suffix = "/" + path.lstrip("/")

    with tarfile.open(
        fileobj=io.BytesIO(archive_bytes(repo, version)), mode="r:gz"
    ) as tar:
        for member in tar:
            if member.isfile() and member.name.endswith(suffix):
                file = tar.extractfile(member)
                if file is not None:
                    return file.read().decode("utf-8")

    raise RuntimeError(f"{path} not found in the {repo} {version} archive")


def module_source(path: str) -> str:
    return archive_file(AWG_KERNEL_REPO, AWG_KERNEL_VERSION, path)


def tools_source(path: str) -> str:
    return archive_file(AWG_TOOLS_REPO, AWG_TOOLS_VERSION, path)


AWG_MIN_PADDING: int | None = None
AWG_JUNK_MAX_SIZE: int | None = None


def awg_header_protection_min_padding() -> int:
    """HEADER_PROTECTION_NONCE_SIZE from the pinned kernel module sources."""

    global AWG_MIN_PADDING

    if AWG_MIN_PADDING is None:
        text = module_source("src/header_protection.h")
        match = re.search(r"HEADER_PROTECTION_NONCE_SIZE\s*=\s*(\d+)", text)

        if match is None:
            raise RuntimeError(
                "HEADER_PROTECTION_NONCE_SIZE not found in src/header_protection.h"
            )

        AWG_MIN_PADDING = int(match.group(1))

    return AWG_MIN_PADDING


def awg_junk_max_packet_size() -> int:
    """JP_MAX_PACKET_SIZE from the pinned kernel module sources."""

    global AWG_JUNK_MAX_SIZE

    if AWG_JUNK_MAX_SIZE is None:
        text = module_source("src/junk.c")
        match = re.search(r"#define\s+JP_MAX_PACKET_SIZE\s+(\d+)", text)

        if match is None:
            raise RuntimeError("JP_MAX_PACKET_SIZE not found in src/junk.c")

        AWG_JUNK_MAX_SIZE = int(match.group(1))

    return AWG_JUNK_MAX_SIZE


def check_awg_upstream_contract() -> None:
    """Fail when the pinned upstream sources no longer match the generator."""

    junk = module_source("src/junk.c")
    tags = set(re.findall(r'strcmp\(key, "([^"]+)"\)', junk))
    expected_tags = {AWG_JUNK_HEX_TAG, *AWG_JUNK_SIZE_TAGS, *AWG_JUNK_FLAG_TAGS}

    if tags != expected_tags:
        raise RuntimeError(
            "src/junk.c tags changed: "
            f"expected {sorted(expected_tags)}, found {sorted(tags)}"
        )

    flag_sizes = re.findall(r"pkt_size\s*=\s*sizeof\(u32\)", junk)

    if len(flag_sizes) != len(AWG_JUNK_FLAG_TAGS):
        raise RuntimeError(
            "src/junk.c: the fixed tag size no longer matches AWG_JUNK_FLAG_SIZE"
        )

    awg_junk_max_packet_size()

    send = module_source("src/send.c")

    if "kzalloc(wg->jmax" not in send:
        raise RuntimeError(
            "src/send.c: junk buffer is no longer allocated by Jmax; "
            "review the Jmin <= Jmax guard"
        )

    if "get_random_u32_inclusive(wg->jmin, wg->jmax)" not in send:
        raise RuntimeError(
            "src/send.c: junk size no longer comes from [Jmin, Jmax]; "
            "review the Jmin <= Jmax guard"
        )

    awg_header_protection_min_padding()

    config = tools_source("src/config.c")
    keys = set(re.findall(r'key_match\("([^"]+)"\)', config))
    expected_keys = (
        {opt.name for opt in AWG_OPTS} | AWG_TOOLS_BASE_KEYS | AWG_TOOLS_IGNORED_KEYS
    )

    if keys != expected_keys:
        raise RuntimeError(
            "src/config.c keys changed: "
            f"missing in upstream {sorted(expected_keys - keys)}, "
            f"new in upstream {sorted(keys - expected_keys)}"
        )

    show = tools_source("src/show.c")
    start = show.find("static void dump_print(")

    if start < 0:
        raise RuntimeError("src/show.c: dump_print() not found")

    dump = show[start:]
    end = dump.find("\n}\n")

    if end > 0:
        dump = dump[:end]

    fields = re.findall(r"\bdevice->([A-Za-z_]\w*)", dump)
    expected = ["name", "private_key", "public_key", "listen_port"]
    expected += [AWG_DUMP_FIELDS[opt.name] for opt in AWG_OPTS]
    expected.append("fwmark")

    position = 0

    for field in fields:
        if position < len(expected) and field == expected[position]:
            position += 1

    if position != len(expected):
        raise RuntimeError(
            "src/show.c: dump_print() fields no longer match AWG_OPTS order "
            f"(stopped at {expected[position]!r})"
        )


def latest_awg_tag(repo: str) -> str:
    result = subprocess.run(
        ["git", "ls-remote", "--tags", "--refs", repo, "v*"],
        check=True,
        text=True,
        stdout=subprocess.PIPE,
    )

    tags = []
    for line in result.stdout.splitlines():
        tag = line.rsplit("refs/tags/", 1)[-1]
        match = re.fullmatch(r"v(\d+)\.(\d+)\.(\d{8})(?:-(\d+))?", tag)
        if match:
            key = tuple(int(value or 0) for value in match.groups())
            tags.append((key, tag))

    if not tags:
        raise RuntimeError(f"no AWG release tags found in {repo}")

    return max(tags)[1]


def check_awg_version() -> None:
    apk_version(AWG_TOOLS_VERSION)
    apk_version(AWG_KERNEL_VERSION)

    tools_pinned = f"v{AWG_TOOLS_VERSION}"
    kernel_pinned = f"v{AWG_KERNEL_VERSION}"
    tools = latest_awg_tag(AWG_TOOLS_REPO)
    kernel = latest_awg_tag(AWG_KERNEL_REPO)

    print(
        "AWG versions: "
        f"tools={tools_pinned} (upstream {tools}), "
        f"kernel={kernel_pinned} (upstream {kernel})"
    )

    if tools != tools_pinned or kernel != kernel_pinned:
        raise RuntimeError(
            "AmneziaWG version changed upstream; review AWG changes and update "
            "AWG_TOOLS_VERSION and/or AWG_KERNEL_VERSION before regenerating "
            "the package"
        )


def rm_rf(path: Path) -> None:
    if not path.exists() and not path.is_symlink():
        return

    if path.is_dir() and not path.is_symlink():
        shutil.rmtree(path)
    else:
        path.unlink()


def sparse_checkout(
    work_dir: Path,
    repo: str,
    ref: str,
    sparse_dir: str,
) -> None:
    rm_rf(work_dir)
    work_dir.mkdir(parents=True)

    run(["git", "-C", str(work_dir), "init", "-q"])
    run(["git", "-C", str(work_dir), "remote", "add", "origin", repo])
    run(["git", "-C", str(work_dir), "sparse-checkout", "init", "--cone"])
    run(["git", "-C", str(work_dir), "sparse-checkout", "set", sparse_dir])
    run(["git", "-C", str(work_dir), "fetch", "--depth=1", "origin", ref])
    run(["git", "-C", str(work_dir), "checkout", "-q", "--detach", "FETCH_HEAD"])


def snapshot_sources(directory: Path) -> None:
    """Capture fresh upstream inputs once, outside the generated worktree."""

    directory = directory.resolve()
    directory.mkdir(parents=True, exist_ok=False)
    check_awg_version()
    check_awg_upstream_contract()
    manifest = {"wireguard": {}, "archives": {}}

    for name, repo, ref, package in (
        ("openwrt", OPENWRT_REPO, OPENWRT_REF, OPENWRT_WG_TOOLS_DIR),
        ("luci", LUCI_REPO, LUCI_REF, LUCI_WG_PROTO_DIR),
    ):
        with tempfile.TemporaryDirectory(prefix="awg-upstream-") as tmp:
            checkout = Path(tmp) / "checkout"
            sparse_checkout(checkout, repo, ref, package)
            commit = subprocess.check_output(
                ["git", "-C", str(checkout), "rev-parse", "HEAD"], text=True
            ).strip()
            shutil.copytree(checkout / package, directory / name)
        manifest["wireguard"][name] = {
            "repo": repo,
            "ref": ref,
            "commit": commit,
            "tree": tree_signature(directory / name),
        }
        print(f"Snapshot {name}: {ref} -> {commit}")

    for name, repo, version in (
        ("tools", AWG_TOOLS_REPO, AWG_TOOLS_VERSION),
        ("kernel", AWG_KERNEL_REPO, AWG_KERNEL_VERSION),
    ):
        data = archive_bytes(repo, version)
        (directory / f"{name}.tar.gz").write_bytes(data)
        manifest["archives"][name] = {
            "repo": repo,
            "version": version,
            "sha256": hashlib.sha256(data).hexdigest(),
        }

    # The manifest is written last: incomplete snapshots cannot be loaded.
    (directory / "manifest.json").write_text(
        json.dumps(manifest, indent=2, sort_keys=True) + "\n", encoding="utf-8"
    )


def tree_signature(root: Path) -> dict[str, list]:
    """Compare content, executable bits and symlinks, not timestamps."""

    if not root.is_dir():
        raise RuntimeError(f"Missing package tree: {root}")

    result = {}
    for path in sorted(root.rglob("*")):
        name = path.relative_to(root).as_posix()
        if path.is_symlink():
            result[name] = ["symlink", os.readlink(path)]
        elif path.is_file():
            result[name] = [
                "file",
                bool(path.stat().st_mode & 0o111),
                hashlib.sha256(path.read_bytes()).hexdigest(),
            ]
        elif not path.is_dir():
            raise RuntimeError(f"Unexpected file type: {path}")
    return result


def load_snapshot(directory: Path) -> None:
    """Load verified inputs for each stage without consulting moving refs."""

    global SOURCE_SNAPSHOT
    directory = directory.resolve()
    manifest = json.loads((directory / "manifest.json").read_text(encoding="utf-8"))

    for name, repo, ref in (
        ("openwrt", OPENWRT_REPO, OPENWRT_REF),
        ("luci", LUCI_REPO, LUCI_REF),
    ):
        meta = manifest["wireguard"][name]
        if (meta["repo"], meta["ref"]) != (repo, ref):
            raise RuntimeError(f"Snapshot upstream mismatch: {name}")
        if not re.fullmatch(r"(?:[a-f0-9]{40}|[a-f0-9]{64})", meta["commit"]):
            raise RuntimeError(f"Invalid snapshot commit: {name}")
        if tree_signature(directory / name) != meta["tree"]:
            raise RuntimeError(f"Snapshot package changed: {name}")
        print(f"Using {name} snapshot: {meta['commit']}")

    for name, repo, version in (
        ("tools", AWG_TOOLS_REPO, AWG_TOOLS_VERSION),
        ("kernel", AWG_KERNEL_REPO, AWG_KERNEL_VERSION),
    ):
        meta = manifest["archives"][name]
        if (meta["repo"], meta["version"]) != (repo, version):
            raise RuntimeError(f"Snapshot AWG version mismatch: {name}")
        data = (directory / f"{name}.tar.gz").read_bytes()
        if hashlib.sha256(data).hexdigest() != meta["sha256"]:
            raise RuntimeError(f"Snapshot archive changed: {name}")
        ARCHIVE_CACHE[f"{repo}@{version}"] = data

    SOURCE_SNAPSHOT = directory


def copy_baseline(
    name: str, dest: Path, checkout: Path, repo: str, ref: str, package: str
) -> None:
    if SOURCE_SNAPSHOT is not None:
        source = SOURCE_SNAPSHOT / name
        rm_rf(dest)
        shutil.copytree(source, dest, symlinks=True)
        return

    sparse_checkout(checkout, repo, ref, package)
    try:
        rm_rf(dest)
        shutil.copytree(checkout / package, dest)
    finally:
        rm_rf(checkout)


PACKAGE_DIRS = (AWG_KMOD_DIR, AWG_TOOLS_DIR, AWG_LUCI_DIR)
STAGE_CHANGED_PATHS = {
    "awg-kmod": {str(AWG_KMOD_MAKEFILE)},
    "awg-tools": {
        str(AWG_TOOLS_DIR / "Makefile"),
        str(AWG_TOOLS_PROTO_FILE),
        str(AWG_TOOLS_WATCHDOG_FILE),
        str(AWG_TOOLS_UP_ROUTE_FILE),
        str(AWG_TOOLS_DEFAULTS_FILE),
    },
    "awg-luci": {
        str(AWG_LUCI_DIR / "Makefile"),
        str(AWG_LUCI_PROTO_FILE),
        str(AWG_LUCI_STATUS_FILE),
        str(AWG_LUCI_RPCD_FILE),
    },
}


def validate_stage_changes(stage: str, changes: list[tuple[str, ...]]) -> None:
    """Reject cross-stage changes before creating a commit."""

    if not changes:
        raise RuntimeError(f"Empty stage: {stage}")

    def in_package(path: str) -> bool:
        return any(path.startswith(f"{directory}/") for directory in PACKAGE_DIRS)

    for change in changes:
        if not all(in_package(path) for path in change[1:]):
            raise RuntimeError(f"Unexpected path in {stage}: {change}")

    if stage == "vanilla":
        valid = all(c[0] == "A" and not c[1].startswith("amneziawg/") for c in changes)
    elif stage == "files":
        # All paths in this stage must be exact-content renames.
        valid = all(c[0] == "R100" and len(c) == 3 for c in changes)
    elif stage == "text":
        valid = all(c[0] == "M" and len(c) == 2 for c in changes)
    else:
        status = "A" if stage == "awg-kmod" else "M"
        valid = (
            all(c[0] == status and len(c) == 2 for c in changes)
            and {c[1] for c in changes} == STAGE_CHANGED_PATHS[stage]
        )
    if not valid:
        raise RuntimeError(f"Unexpected changes in {stage}: {changes}")


def check_stage(stage: str) -> None:
    raw = subprocess.check_output(
        ["git", "diff", "--cached", "--name-status", "-z", "-M100%"]
    )
    fields = raw.decode("utf-8").split("\0")
    changes = []
    i = 0
    while i < len(fields) and fields[i]:
        count = 3 if fields[i].startswith(("R", "C")) else 2
        changes.append(tuple(fields[i : i + count]))
        i += count
    validate_stage_changes(stage, changes)
    print(f"Stage {stage}: verified {len(changes)} path changes")


def check_generated(directory: Path | None) -> None:
    """Compare committed/generated packages with a clean one-pass generation."""

    with tempfile.TemporaryDirectory(prefix="awg-check-generated-") as tmp:
        tmp = Path(tmp)
        if directory is None:
            directory = tmp / "snapshot"
            snapshot_sources(directory)
        generated = tmp / "generated"
        generated.mkdir()
        subprocess.run(
            [
                sys.executable,
                str(Path(__file__).resolve()),
                "all",
                "--snapshot-dir",
                str(directory.resolve()),
            ],
            cwd=generated,
            check=True,
        )
        for package in PACKAGE_DIRS:
            expected = tree_signature(generated / package)
            actual = tree_signature(package)
            changed = sorted(
                key
                for key in expected.keys() | actual.keys()
                if expected.get(key) != actual.get(key)
            )
            if changed:
                raise RuntimeError(f"Generated tree differs: {package}: {changed}")
        print("Generated package contents and executable bits match")


def read_text(path: Path) -> str:
    return path.read_text(encoding="utf-8")


def write_text(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")


def add_copyright_after_existing(path: Path, *, prefix: str) -> None:
    text = read_text(path)
    copyright_line = f"{prefix} {PROJECT_COPYRIGHT}\n"

    if copyright_line in text:
        return

    lines = text.splitlines(keepends=True)
    pattern = re.compile(rf"^{re.escape(prefix)}\s*Copyright(?: \(C\))?\b")
    matches = [
        index
        for index, line in enumerate(lines[:20])
        if pattern.search(line.rstrip("\n"))
    ]

    if not matches:
        raise RuntimeError(f"copyright header not found in {path}")

    lines.insert(matches[-1] + 1, copyright_line)
    write_text(path, "".join(lines))


def add_modifications_copyright(path: Path, *, prefix: str) -> None:
    text = read_text(path)
    copyright_line = f"{prefix} AmneziaWG modifications: {PROJECT_COPYRIGHT}\n"

    if copyright_line in text:
        return

    lines = text.splitlines(keepends=True)
    lines.insert(0, copyright_line)
    write_text(path, "".join(lines))


def add_modifications_copyright_after_shebang(path: Path, *, prefix: str) -> None:
    text = read_text(path)
    copyright_line = f"{prefix} AmneziaWG modifications: {PROJECT_COPYRIGHT}\n"

    if copyright_line in text:
        return

    lines = text.splitlines(keepends=True)

    if not lines or not lines[0].startswith("#!"):
        raise RuntimeError(f"shebang not found in {path}")

    lines.insert(1, copyright_line)
    write_text(path, "".join(lines))


def normalize_tools_makefile_license(path: Path) -> None:
    text = read_text(path)
    spdx_line = "# SPDX-License-Identifier: GPL-2.0-only\n"

    if spdx_line in text:
        return

    old_boilerplate = (
        "# This is free software, licensed under the GNU General Public License v2.\n"
        "# See /LICENSE for more information.\n"
    )
    if old_boilerplate not in text:
        raise RuntimeError(f"expected GPL-2.0 boilerplate not found in {path}")

    if not text.startswith("#\n"):
        raise RuntimeError(f"expected leading comment delimiter in {path}")

    text = text[2:]
    text = text.replace(old_boilerplate, spdx_line, 1)
    write_text(path, text)


def normalize_watchdog_license(path: Path) -> None:
    text = read_text(path)

    if "SPDX-License-Identifier: GPL-2.0-only" in text:
        return

    old_header = "#!/bin/sh\n# SPDX-License-Identifier: GPL-2.0\n#\n"
    new_header = "#!/bin/sh\n#\n# SPDX-License-Identifier: GPL-2.0-only\n#\n"

    if old_header not in text:
        raise RuntimeError(f"expected watchdog license header not found in {path}")

    write_text(path, text.replace(old_header, new_header, 1))


def add_spdx_header(path: Path, *, prefix: str) -> None:
    text = read_text(path)
    spdx_line = f"{prefix} SPDX-License-Identifier: GPL-2.0-only\n"

    if spdx_line in text:
        return

    lines = text.splitlines(keepends=True)

    if not lines:
        raise RuntimeError(f"cannot add SPDX header to empty file: {path}")

    index = 1 if lines[0].startswith("#!") else 0
    lines.insert(index, spdx_line)
    write_text(path, "".join(lines))


def replace_literal_once(
    text: str,
    old: str,
    new: str,
    *,
    path: Path,
    label: str,
) -> str:
    count = text.count(old)

    if count != 1:
        raise RuntimeError(
            f"{label}: expected exactly one marker in {path}, found {count}"
        )

    return text.replace(old, new, 1)


def sub_regex_once(
    text: str,
    pattern: str,
    replacement: str,
    *,
    path: Path,
    label: str,
    flags: int = 0,
) -> str:
    new_text, count = re.subn(
        pattern,
        replacement,
        text,
        flags=flags,
    )

    if count != 1:
        raise RuntimeError(
            f"{label}: expected exactly one regex match in {path}, found {count}"
        )

    return new_text


def try_read_utf8(path: Path) -> str | None:
    try:
        return path.read_text(encoding="utf-8")
    except UnicodeDecodeError:
        return None


def is_svg(path: Path) -> bool:
    return path.suffix.lower() == ".svg"


WG_LEFTOVER_RE = re.compile(r"(?i)wireguard|(?<![A-Za-z])wg(?![a-z])")

# Intentional mentions of WireGuard/wg that must survive in the generated tree.
AWG_ALLOWED_LEFTOVERS = {
    ("amneziawg-tools/Makefile", "WireGuard-derived"),
    ("amneziawg-tools/Makefile", "src/wg "),
    ("amneziawg/Makefile", "WireGuard-derived"),
    ("amneziawg/Makefile", "WIREGUARD_VERSION"),
    (
        "luci-proto-amneziawg/htdocs/luci-static/resources/protocol/amneziawg.js",
        "amnezia-wg",
    ),
}


def assert_no_wg_leftovers(root: Path) -> None:
    """Fail if a WireGuard/wg mention outside the allowlist is left in root."""

    leftovers = []
    used = set()

    for path in sorted(root.rglob("*")):
        if not path.is_file():
            continue

        text = try_read_utf8(path)
        if text is None:
            continue

        name = path.as_posix()

        for number, line in enumerate(text.splitlines(), start=1):
            if not WG_LEFTOVER_RE.search(line):
                continue

            cleaned = line

            for allowed_path, marker in AWG_ALLOWED_LEFTOVERS:
                if marker not in cleaned:
                    continue

                if name == allowed_path or (
                    allowed_path.endswith("/") and name.startswith(allowed_path)
                ):
                    used.add((allowed_path, marker))
                    cleaned = cleaned.replace(marker, " " * len(marker))

            for match in WG_LEFTOVER_RE.finditer(cleaned):
                leftovers.append(
                    f"{name}:{number}: {match.group(0)!r} in {line.strip()}"
                )

    # Only entries that belong to the audited tree can become stale here.
    prefix = root.as_posix().rstrip("/") + "/"
    unused = sorted(
        entry
        for entry in AWG_ALLOWED_LEFTOVERS - used
        if entry[0].startswith(prefix)
        and (not entry[0].endswith("/") or Path(entry[0]).is_dir())
    )

    if leftovers:
        raise RuntimeError(
            "WireGuard/wg leftovers in the generated tree:\n  " + "\n  ".join(leftovers)
        )

    if unused:
        raise RuntimeError(
            "stale WireGuard/wg allowlist entries:\n  "
            + "\n  ".join(f"{path}: {marker!r}" for path, marker in unused)
        )

    print(f"Checked {root}: no WireGuard/wg leftovers")


def insert_after_line(path: Path, marker_regex: str, block: str) -> None:
    text = read_text(path)
    if not block.endswith("\n"):
        block += "\n"

    lines = text.splitlines(keepends=True)
    matches = [
        index for index, line in enumerate(lines) if re.search(marker_regex, line)
    ]

    if len(matches) != 1:
        raise RuntimeError(
            f"expected exactly one marker in {path}: {marker_regex}; "
            f"found {len(matches)}"
        )

    lines.insert(matches[0] + 1, block)
    write_text(path, "".join(lines))


def replace_call_block(path: Path, start_regex: str, block: str) -> None:
    text = read_text(path)
    if not block.endswith("\n"):
        block += "\n"

    lines = text.splitlines(keepends=True)
    start_matches = [
        index for index, line in enumerate(lines) if re.search(start_regex, line)
    ]

    if len(start_matches) != 1:
        raise RuntimeError(
            f"expected exactly one start marker in {path}: {start_regex}; "
            f"found {len(start_matches)}"
        )

    start_index = start_matches[0]
    end_index = None

    for index in range(start_index, len(lines)):
        if ");" in lines[index]:
            end_index = index
            break

    if end_index is None:
        raise RuntimeError(f"end of call not found in {path}: {start_regex}")

    new_lines = lines[:start_index] + [block] + lines[end_index + 1 :]
    write_text(path, "".join(new_lines))


def rewrite_text_tree(root: Path, transform, skip_path=None) -> None:
    for path in root.rglob("*"):
        if not path.is_file():
            continue

        if skip_path is not None and skip_path(path):
            continue

        text = try_read_utf8(path)
        if text is None:
            continue

        new_text = transform(text)

        if new_text != text:
            write_text(path, new_text)


def rename_path(old: Path, new: Path) -> None:
    if not old.exists() and not old.is_symlink():
        raise RuntimeError(f"path not found: {old}")

    if new.exists() or new.is_symlink():
        raise RuntimeError(f"destination already exists: {new}")

    new.parent.mkdir(parents=True, exist_ok=True)
    old.rename(new)


def rename_wg_to_awg_text(text: str) -> str:
    text = text.replace("Wg", "Awg")
    text = text.replace("WG", "AWG")
    # wg as a token: wg, wg_, wg0.conf, wgHost, wg-quick
    text = re.sub(r"(?<![A-Za-z])wg(?![a-z])", "awg", text)
    text = text.replace("wireguard", "amneziawg")
    text = text.replace("WireGuard", "AmneziaWG")
    text = text.replace("Wireguard", "AmneziaWG")

    return text


def update_tools_makefile(path: Path) -> None:
    version_lines, version_ref = make_version(AWG_TOOLS_VERSION)
    source_hash = archive_sha256(AWG_TOOLS_REPO, AWG_TOOLS_VERSION)
    source_url = f"{github_codeload_base(AWG_TOOLS_REPO)}v{version_ref}?"
    source_assignments = [
        f"PKG_SOURCE:=$(PKG_NAME)-{version_ref}.tar.gz",
        f"PKG_SOURCE_URL:={source_url}",
        f"PKG_HASH:={source_hash}",
    ]

    text = read_text(path)

    lines = text.splitlines()
    new_lines: list[str] = []
    version_count = 0
    release_count = 0
    skip_prefixes = (
        "PKG_SOURCE:=",
        "PKG_SOURCE_URL:=",
        "PKG_SOURCE_URL_FILE:=",
        "PKG_HASH:=",
        "PKG_MIRROR_HASH:=",
        "PKG_SOURCE_PROTO:=",
        "PKG_SOURCE_VERSION:=",
        "PKG_SOURCE_DATE:=",
    )

    for line in lines:
        if line.startswith("PKG_VERSION:="):
            version_count += 1
            new_lines.extend(version_lines)
            continue

        if line.startswith("PKG_RELEASE:="):
            release_count += 1
            new_lines.extend(
                [
                    f"PKG_RELEASE:={AWG_TOOLS_RELEASE}",
                    "",
                    *source_assignments,
                ]
            )
            if version_ref != "$(PKG_VERSION)":
                new_lines.append(
                    f"PKG_BUILD_DIR:=$(BUILD_DIR)/$(PKG_NAME)-{version_ref}"
                )
            continue

        if line.startswith(skip_prefixes):
            continue

        new_lines.append(line)

    if version_count != 1:
        raise RuntimeError(
            f"expected exactly one PKG_VERSION marker in {path}, found {version_count}"
        )

    if release_count != 1:
        raise RuntimeError(
            f"expected exactly one PKG_RELEASE marker in {path}, found {release_count}"
        )

    text = "\n".join(new_lines) + "\n"
    text = re.sub(r"\n{3,}", "\n\n", text)
    text = sub_regex_once(
        text,
        r"^(\s*URL:=).*$",
        r"\1https://amnezia.org/",
        path=path,
        label="package URL",
        flags=re.MULTILINE,
    )
    # The current WireGuard template uses the deprecated SPDX alias GPL-2.0.
    # Require that exact baseline value, then replace it with the license
    # metadata of the actual generated AmneziaWG tools package.
    text = sub_regex_once(
        text,
        r"^PKG_LICENSE:=GPL-2\.0$",
        f"PKG_LICENSE:={AWG_TOOLS_LICENSE}",
        path=path,
        label="tools package license",
        flags=re.MULTILINE,
    )

    text = sub_regex_once(
        text,
        r"^PKG_LICENSE_FILES:=COPYING$",
        (
            f"PKG_LICENSE_FILES:={AWG_TOOLS_LICENSE_FILES}\n"
            f"PKG_MAINTAINER:={AWG_MAINTAINER}"
        ),
        path=path,
        label="tools license files / maintainer",
        flags=re.MULTILINE,
    )

    # The older WireGuard template carries MAINTAINER inside define Package/.
    # Current OpenWrt metadata derives package MAINTAINER from PKG_MAINTAINER.
    text = sub_regex_once(
        text,
        r"^[ \t]*MAINTAINER:=.*\n",
        "",
        path=path,
        label="remove legacy tools MAINTAINER",
        flags=re.MULTILINE,
    )

    expected_metadata = [
        f"PKG_LICENSE:={AWG_TOOLS_LICENSE}",
        f"PKG_LICENSE_FILES:={AWG_TOOLS_LICENSE_FILES}",
        f"PKG_MAINTAINER:={AWG_MAINTAINER}",
    ]

    for metadata_line in expected_metadata:
        if text.count(metadata_line) != 1:
            raise RuntimeError(
                f"expected exactly one {metadata_line!r} marker in {path}"
            )

    if re.search(r"^[ \t]*MAINTAINER:=", text, flags=re.MULTILINE):
        raise RuntimeError(f"legacy tools MAINTAINER marker still present in {path}")

    actual_source_assignments = [
        line.strip()
        for line in text.splitlines()
        if re.match(r"^(?:PKG_SOURCE(?:_|\b)|PKG_(?:MIRROR_)?HASH\b)", line.strip())
    ]
    if actual_source_assignments != source_assignments:
        raise RuntimeError(
            f"unexpected package source assignments in {path}: "
            f"{actual_source_assignments!r}"
        )

    write_text(path, text)
    add_copyright_after_existing(path, prefix="#")
    normalize_tools_makefile_license(path)


def fix_tools_description(path: Path) -> None:
    text = read_text(path)
    old = (
        "define Package/amneziawg-tools/description\n"
        "  AmneziaWG is a novel VPN that runs inside the Linux Kernel and utilizes\n"
        "  state-of-the-art cryptography. It aims to be faster, simpler, leaner, and\n"
        "  more useful than IPSec, while avoiding the massive headache. It intends to\n"
        "  be considerably more performant than OpenVPN.  AmneziaWG is designed as a\n"
        "  general purpose VPN for running on embedded interfaces and super computers\n"
        "  alike, fit for many different circumstances. It uses UDP.\n"
    )
    new = (
        "define Package/amneziawg-tools/description\n"
        "  AmneziaWG is a WireGuard-derived VPN protocol with configurable traffic\n"
        "  obfuscation and DPI-evasion parameters.\n"
    )

    text = replace_literal_once(
        text,
        old,
        new,
        path=path,
        label="tools package description",
    )
    write_text(path, text)


def fix_tools_install_binary_name(path: Path) -> None:
    text = read_text(path)
    old = "\t$(INSTALL_BIN) $(PKG_BUILD_DIR)/src/awg $(1)/usr/bin/"
    new = "\t$(INSTALL_BIN) $(PKG_BUILD_DIR)/src/wg $(1)/usr/bin/awg"

    text = replace_literal_once(
        text,
        old,
        new,
        path=path,
        label="tools install binary",
    )
    write_text(path, text)


def rewrite_luci_mk_include(text: str, path: Path) -> str:
    old = "include ../../luci.mk"
    return replace_literal_once(
        text,
        old,
        AWG_LUCI_MK_INCLUDE,
        path=path,
        label="luci.mk include",
    )


def update_luci_makefile(path: Path) -> None:
    text = read_text(path)
    text = rewrite_luci_mk_include(text, path)

    # The local build copies the package into a directory whose name differs
    # from the package name, so luci.mk cannot derive the name from it.
    text = sub_regex_once(
        text,
        r"^LUCI_TITLE:=",
        f"PKG_NAME:={AWG_LUCI_NAME}\n\nLUCI_TITLE:=",
        path=path,
        label="LuCI package name",
        flags=re.MULTILINE,
    )

    # luci-proto-amneziawg is derived from the Apache-2.0 LuCI WireGuard code.
    # Keep the license explicit and fail if the selected LuCI baseline changes.
    text = sub_regex_once(
        text,
        r"^PKG_LICENSE:=Apache-2\.0$",
        f"PKG_LICENSE:={AWG_LUCI_LICENSE}",
        path=path,
        label="LuCI package license",
        flags=re.MULTILINE,
    )

    text = sub_regex_once(
        text,
        r"^PKG_MAINTAINER:=.*$",
        f"PKG_MAINTAINER:={AWG_MAINTAINER}",
        path=path,
        label="LuCI maintainer",
        flags=re.MULTILINE,
    )

    license_line = f"PKG_LICENSE:={AWG_LUCI_LICENSE}"
    if text.count(license_line) != 1:
        raise RuntimeError(f"PKG_LICENSE marker not present exactly once in {path}")

    maintainer_line = f"PKG_MAINTAINER:={AWG_MAINTAINER}"
    if text.count(maintainer_line) != 1:
        raise RuntimeError(f"PKG_MAINTAINER marker not added exactly once in {path}")
    name_line = f"PKG_NAME:={AWG_LUCI_NAME}"
    if text.count(name_line) != 1:
        raise RuntimeError(f"PKG_NAME marker not added exactly once in {path}")
    if text.count(AWG_LUCI_MK_INCLUDE) != 1:
        raise RuntimeError(f"luci.mk include not present exactly once in {path}")
    if "include ../../luci.mk" in text:
        raise RuntimeError(f"old luci.mk include still present in {path}")

    write_text(path, text)
    add_copyright_after_existing(path, prefix="#")


def js_quote(text: str) -> str:
    return text.replace("\\", "\\\\").replace("'", "\\'")


def js_string_list(values: list[str]) -> str:
    return "[" + ", ".join(f"'{js_quote(value)}'" for value in values) + "]"


def gen_tools_ucode_options() -> str:
    options = [opt for opt in AWG_OPTS if opt.kind != "bool"]
    booleans = [opt for opt in AWG_OPTS if opt.kind == "bool"]
    lines = [
        "",
        "\t// AmneziaWG specific parameters",
        "\tlet awg_options = {",
    ]

    for index, opt in enumerate(options):
        comma = "," if index + 1 < len(options) else ""
        lines.append(f"\t\t{opt.uci}: '{opt.name}'{comma}")

    lines.extend(
        [
            "\t};",
            "",
            "\tfor (let awg_key, awg_name in awg_options) {",
            "\t\tlet awg_value = config[awg_key];",
            "",
            "\t\tif (awg_value != null && awg_value != '')",
            "\t\t\tawg_config += sprintf('%s=%s\\n', awg_name, awg_value);",
            "\t}",
        ]
    )

    if booleans:
        lines.extend(
            [
                "",
                "\tlet awg_bool_options = {",
            ]
        )

        for index, opt in enumerate(booleans):
            comma = "," if index + 1 < len(booleans) else ""
            lines.append(f"\t\t{opt.uci}: '{opt.name}'{comma}")

        lines.extend(
            [
                "\t};",
                "",
                "\tfor (let awg_bool_key, awg_bool_name in awg_bool_options) {",
                "\t\tlet awg_bool_value = config[awg_bool_key];",
                "",
                "\t\tif (awg_bool_value == null || awg_bool_value == '')",
                "\t\t\tcontinue;",
                "",
                "\t\tawg_bool_value = lc(sprintf('%s', awg_bool_value));",
                "",
                (
                    "\t\tif (awg_bool_value == '1' || awg_bool_value == 'on' || "
                    "awg_bool_value == 'true' || awg_bool_value == 'yes' || "
                    "awg_bool_value == 'enabled')"
                ),
                "\t\t\tawg_config += sprintf('%s=1\\n', awg_bool_name);",
                (
                    "\t\telse if (awg_bool_value == '0' || awg_bool_value == 'off' || "
                    "awg_bool_value == 'false' || awg_bool_value == 'no' || "
                    "awg_bool_value == 'disabled')"
                ),
                "\t\t\tawg_config += sprintf('%s=0\\n', awg_bool_name);",
                "\t}",
            ]
        )

    return "\n".join(lines) + "\n"


def gen_luci_names() -> list[str]:
    items = [f"{opt.uci}: '{js_quote(opt.name)}'" for opt in AWG_OPTS]
    lines = ["\t\tvar awgNames = {"]

    for start in range(0, len(items), 4):
        chunk = ", ".join(items[start : start + 4])
        lines.append(f"\t\t\t{chunk},")

    lines.append("\t\t};")
    return lines


def gen_luci_range_helper() -> list[str]:
    return [
        "\t\tvar awgHeaderRange = function(value) {",
        "\t\t\tvar match = String(value || '').match(/^(\\d+)(?:-(\\d+))?$/);",
        "",
        "\t\t\tif (!match)",
        "\t\t\t\treturn null;",
        "",
        "\t\t\tvar lo = +match[1], hi = (match[2] === undefined) ? lo : +match[2];",
        "",
        "\t\t\tif (lo > hi || hi > 4294967295)",
        "\t\t\t\treturn null;",
        "",
        "\t\t\treturn [lo, hi];",
        "\t\t};",
    ]


def gen_luci_check_helpers() -> list[str]:
    min_padding = awg_header_protection_min_padding()
    max_size = awg_junk_max_packet_size()
    hex_tag = AWG_JUNK_HEX_TAG
    size_tags = "|".join(AWG_JUNK_SIZE_TAGS)
    flag_tags = "".join(AWG_JUNK_FLAG_TAGS)
    flag_size = AWG_JUNK_FLAG_SIZE
    u16_max = AWG_U16_MAX
    padding_base = ", ".join(
        f"{opt.uci}: {AWG_PADDING_BASE_SIZES[opt.name]}"
        for opt in AWG_OPTS
        if opt.check == "padding"
    )
    header_default = ", ".join(
        f"{opt.uci}: {AWG_HEADER_DEFAULTS[opt.name]}"
        for opt in AWG_OPTS
        if opt.check == "header"
    )

    return [
        f"\t\tvar awgPaddingBase = {{ {padding_base} }};",
        f"\t\tvar awgHeaderDefault = {{ {header_default} }};",
        "",
        "\t\t// LuCI uinteger accepts -0 (parseInteger('-0') >= 0); enforce digits here.",
        "\t\tvar awgCheckUint16 = function(value) {",
        "\t\t\tif (value && !/^\\d+$/.test(String(value)))",
        f"\t\t\t\treturn _('Expecting a decimal integer between 0 and %d').format({u16_max});",
        "",
        "\t\t\treturn true;",
        "\t\t};",
        "",
        "\t\tvar awgCheckJmin = function(name, other) {",
        "\t\t\treturn function(section_id, value) {",
        "\t\t\t\tvar check = awgCheckUint16(value);",
        "",
        "\t\t\t\tif (check !== true)",
        "\t\t\t\t\treturn check;",
        "",
        "\t\t\t\tvar othervalue = s.formvalue(s.section, other);",
        "\t\t\t\tvar limit = othervalue ? +othervalue : 0;",
        "",
        "\t\t\t\tif (value && +value > limit)",
        (
            "\t\t\t\t\treturn _('%s must not be greater than %s')"
            ".format(awgNames[name], awgNames[other]);"
        ),
        "",
        "\t\t\t\treturn true;",
        "\t\t\t};",
        "\t\t};",
        "",
        "\t\tvar awgCheckJmax = function(name, other, jc) {",
        "\t\t\treturn function(section_id, value) {",
        "\t\t\t\tvar check = awgCheckUint16(value);",
        "",
        "\t\t\t\tif (check !== true)",
        "\t\t\t\t\treturn check;",
        "",
        "\t\t\t\tvar othervalue = s.formvalue(s.section, other);",
        "\t\t\t\tvar limit = othervalue ? +othervalue : 0;",
        "\t\t\t\tvar jcvalue = s.formvalue(s.section, jc);",
        "",
        "\t\t\t\tif (value && +value < limit)",
        (
            "\t\t\t\t\treturn _('%s must not be less than %s')"
            ".format(awgNames[name], awgNames[other]);"
        ),
        "",
        "\t\t\t\tif (jcvalue && +jcvalue > 0 && (!value || +value <= 0))",
        (
            "\t\t\t\t\treturn _('%s requires a positive %s')"
            ".format(awgNames[jc], awgNames[name]);"
        ),
        "",
        "\t\t\t\treturn true;",
        "\t\t\t};",
        "\t\t};",
        "",
        "\t\tvar awgCheckJc = function(name, other) {",
        "\t\t\treturn function(section_id, value) {",
        "\t\t\t\tvar check = awgCheckUint16(value);",
        "",
        "\t\t\t\tif (check !== true)",
        "\t\t\t\t\treturn check;",
        "",
        "\t\t\t\tvar limit = s.formvalue(s.section, other);",
        "",
        "\t\t\t\tif (value && +value > 0 && (!limit || +limit <= 0))",
        (
            "\t\t\t\t\treturn _('%s requires a positive %s')"
            ".format(awgNames[name], awgNames[other]);"
        ),
        "",
        "\t\t\t\treturn true;",
        "\t\t\t};",
        "\t\t};",
        "",
        "\t\tvar awgCheckPadding = function(name, hpk, paddings) {",
        "\t\t\treturn function(section_id, value) {",
        "\t\t\t\tvar check = awgCheckUint16(value);",
        "",
        "\t\t\t\tif (check !== true)",
        "\t\t\t\t\treturn check;",
        "",
        f"\t\t\t\tif (s.formvalue(s.section, hpk) && (!value || +value < {min_padding}))",
        (
            "\t\t\t\t\treturn _('%s must be at least %d when %s is set')"
            f".format(awgNames[name], {min_padding}, awgNames[hpk]);"
        ),
        "",
        "\t\t\t\tvar sizes = {};",
        "",
        "\t\t\t\tfor (var i = 0; i < paddings.length; i++) {",
        "\t\t\t\t\tvar current = paddings[i];",
        "\t\t\t\t\tvar raw = (current === name) ? value : s.formvalue(s.section, current);",
        "\t\t\t\t\tsizes[current] = awgPaddingBase[current] + (raw ? +raw : 0);",
        "\t\t\t\t}",
        "",
        "\t\t\t\tfor (var a = 0; a < paddings.length; a++) {",
        "\t\t\t\t\tfor (var b = a + 1; b < paddings.length; b++) {",
        "\t\t\t\t\t\tif (sizes[paddings[a]] === sizes[paddings[b]])",
        (
            "\t\t\t\t\t\t\treturn _('%s and %s produce the same packet "
            "size (%d bytes)').format(awgNames[paddings[a]], "
            "awgNames[paddings[b]], sizes[paddings[a]]);"
        ),
        "\t\t\t\t\t}",
        "\t\t\t\t}",
        "",
        "\t\t\t\treturn true;",
        "\t\t\t};",
        "\t\t};",
        "",
        "\t\tvar awgCheckHpk = function(name, paddings) {",
        "\t\t\treturn function(section_id, value) {",
        "\t\t\t\tif (!value)",
        "\t\t\t\t\treturn true;",
        "",
        "\t\t\t\tif (validateBase64(section_id, value) !== true)",
        "\t\t\t\t\treturn _('Invalid Base64 key string');",
        "",
        "\t\t\t\tfor (var i = 0; i < paddings.length; i++) {",
        "\t\t\t\t\tvar size = s.formvalue(s.section, paddings[i]);",
        "",
        f"\t\t\t\t\tif (!size || +size < {min_padding})",
        (
            "\t\t\t\t\t\treturn _('%s must be at least %d when %s is set').format("
            f"awgNames[paddings[i]], {min_padding}, awgNames[name]);"
        ),
        "\t\t\t\t}",
        "",
        "\t\t\t\treturn true;",
        "\t\t\t};",
        "\t\t};",
        "",
        "\t\tvar awgCheckHeader = function(name, others) {",
        "\t\t\treturn function(section_id, value) {",
        "\t\t\t\tif (!value)",
        "\t\t\t\t\treturn true;",
        "",
        "\t\t\t\tvar range = awgHeaderRange(value);",
        "",
        "\t\t\t\tif (!range)",
        (
            "\t\t\t\t\treturn _('%s must be a number or a range, "
            "for example 100-200').format(awgNames[name]);"
        ),
        "",
        "\t\t\t\tfor (var i = 0; i < others.length; i++) {",
        "\t\t\t\t\tvar raw = s.formvalue(s.section, others[i]);",
        "\t\t\t\t\tvar other = raw ? awgHeaderRange(raw) : null;",
        "\t\t\t\t\tvar fallback = awgHeaderDefault[others[i]];",
        "",
        "\t\t\t\t\tif (!raw && fallback != null)",
        "\t\t\t\t\t\tother = [fallback, fallback];",
        "",
        "\t\t\t\t\tif (other && range[0] <= other[1] && other[0] <= range[1])",
        (
            "\t\t\t\t\t\treturn _('%s must not overlap with %s')"
            ".format(awgNames[name], awgNames[others[i]]);"
        ),
        "\t\t\t\t}",
        "",
        "\t\t\t\treturn true;",
        "\t\t\t};",
        "\t\t};",
        "",
        "\t\tvar awgCheckJunk = function(name) {",
        "\t\t\treturn function(section_id, value) {",
        "\t\t\t\tif (!value)",
        "\t\t\t\t\treturn true;",
        "",
        "\t\t\t\tvar rest = String(value), size = 0, seen = {};",
        "",
        "\t\t\t\twhile (rest.length) {",
        "\t\t\t\t\tvar match = rest.match(/^<([^<>]*)>/);",
        "",
        "\t\t\t\t\tif (!match)",
        (
            "\t\t\t\t\t\treturn _('%s must consist of <...> tags, "
            "for example <r 128> or <b 0x0102>').format(awgNames[name]);"
        ),
        "",
        (
            "\t\t\t\t\tvar tag = match[1], count, "
            f"hex = tag.match(/^{hex_tag} 0x([0-9a-fA-F]*)$/);"
        ),
        "",
        "\t\t\t\t\tif (hex) {",
        "\t\t\t\t\t\tif (!hex[1].length || hex[1].length % 2)",
        (
            "\t\t\t\t\t\t\treturn _('%s has an invalid tag: <%s>')"
            ".format(awgNames[name], tag);"
        ),
        "",
        "\t\t\t\t\t\tcount = hex[1].length / 2;",
        "\t\t\t\t\t}",
        f"\t\t\t\t\telse if (/^[{flag_tags}]$/.test(tag)) {{",
        "\t\t\t\t\t\tif (seen[tag])",
        (
            "\t\t\t\t\t\t\treturn _('%s has more than one <%s> tag')"
            ".format(awgNames[name], tag);"
        ),
        "\t\t\t\t\t\tseen[tag] = true;",
        f"\t\t\t\t\t\tcount = {flag_size};",
        "\t\t\t\t\t}",
        f"\t\t\t\t\telse if ((hex = tag.match(/^(?:{size_tags}) (\\d+)$/))) {{",
        "\t\t\t\t\t\tcount = +hex[1];",
        "\t\t\t\t\t}",
        "\t\t\t\t\telse {",
        (
            "\t\t\t\t\t\treturn _('%s has an invalid tag: <%s>')"
            ".format(awgNames[name], tag);"
        ),
        "\t\t\t\t\t}",
        "",
        "\t\t\t\t\tsize += count;",
        "",
        f"\t\t\t\t\tif (size > {max_size})",
        (
            f"\t\t\t\t\t\treturn _('%s is too long, the packet must not exceed "
            f"%d bytes').format(awgNames[name], {max_size});"
        ),
        "",
        "\t\t\t\t\trest = rest.slice(match[0].length);",
        "\t\t\t\t}",
        "",
        "\t\t\t\treturn true;",
        "\t\t\t};",
        "\t\t};",
        "",
        "\t\tvar awgCheckU16Range = function(section_id, value) {",
        "\t\t\tif (!value)",
        "\t\t\t\treturn true;",
        "",
        "\t\t\tvar match = String(value).match(/^(\\d+)(?:-(\\d+))?$/);",
        "",
        f"\t\t\tif (!match || +match[1] > {u16_max} ||",
        (
            f"\t\t\t    (match[2] != null && (+match[2] > {u16_max} || "
            "+match[2] < +match[1])))"
        ),
        (
            "\t\t\t\treturn _('Expecting a value or a range (e.g. 10-20) "
            "between 0 and %d').format("
            f"{u16_max});"
        ),
        "",
        "\t\t\treturn true;",
        "\t\t};",
    ]


def gen_luci_validator(opt: AwgOpt) -> list[str]:
    """Return the single o.validate line for an option that declares a check."""

    if opt.check is None:
        return []

    if opt.check == "jmin":
        other = next(o for o in AWG_OPTS if o.check == "jmax")
        return [f"\t\to.validate = awgCheckJmin('{opt.uci}', '{other.uci}');"]

    if opt.check == "jmax":
        other = next(o for o in AWG_OPTS if o.check == "jmin")
        jc = next(o for o in AWG_OPTS if o.check == "jc")
        return [
            f"\t\to.validate = awgCheckJmax('{opt.uci}', '{other.uci}', "
            f"'{jc.uci}');"
        ]

    if opt.check == "jc":
        jmax = next(o for o in AWG_OPTS if o.check == "jmax")
        return [f"\t\to.validate = awgCheckJc('{opt.uci}', '{jmax.uci}');"]

    if opt.check == "padding":
        hpk = next(o for o in AWG_OPTS if o.check == "hpk")
        paddings = [o.uci for o in AWG_OPTS if o.check == "padding"]
        return [
            f"\t\to.validate = awgCheckPadding('{opt.uci}', "
            f"'{hpk.uci}', {js_string_list(paddings)});"
        ]

    if opt.check == "hpk":
        paddings = [o.uci for o in AWG_OPTS if o.check == "padding"]
        return [
            f"\t\to.validate = awgCheckHpk('{opt.uci}', {js_string_list(paddings)});"
        ]

    if opt.check == "header":
        others = [o.uci for o in AWG_OPTS if o.check == "header" and o is not opt]
        return [
            f"\t\to.validate = awgCheckHeader('{opt.uci}', {js_string_list(others)});"
        ]

    if opt.check == "junk":
        return [f"\t\to.validate = awgCheckJunk('{opt.uci}');"]

    if opt.check == "u16range":
        return ["\t\to.validate = awgCheckU16Range;"]

    raise RuntimeError(f"{opt.name}: unknown AWG check class {opt.check!r}")


AWG_CHECKS = ("jc", "jmin", "jmax", "padding", "hpk", "header", "junk", "u16range")


def check_awg_checks() -> None:
    """Fail early when the check classes in AWG_OPTS are inconsistent."""

    for opt in AWG_OPTS:
        if opt.check is not None and opt.check not in AWG_CHECKS:
            raise RuntimeError(f"{opt.name}: unknown AWG check class {opt.check!r}")

    for kind in ("jc", "jmin", "jmax", "hpk"):
        count = sum(1 for opt in AWG_OPTS if opt.check == kind)
        if count != 1:
            raise RuntimeError(f"expected exactly one {kind} check, found {count}")

    for kind in ("padding", "header", "junk"):
        count = sum(1 for opt in AWG_OPTS if opt.check == kind)
        if not count:
            raise RuntimeError(f"no options with the {kind} check")

    padding_names = {opt.name for opt in AWG_OPTS if opt.check == "padding"}
    header_names = {opt.name for opt in AWG_OPTS if opt.check == "header"}

    if set(AWG_PADDING_BASE_SIZES) != padding_names:
        raise RuntimeError(
            "AWG_PADDING_BASE_SIZES must match the padding options: "
            f"{sorted(set(AWG_PADDING_BASE_SIZES) ^ padding_names)}"
        )

    if set(AWG_HEADER_DEFAULTS) != header_names:
        raise RuntimeError(
            "AWG_HEADER_DEFAULTS must match the header options: "
            f"{sorted(set(AWG_HEADER_DEFAULTS) ^ header_names)}"
        )

    names = {opt.name for opt in AWG_OPTS}

    if set(AWG_DUMP_FIELDS) != names:
        raise RuntimeError(
            "AWG_DUMP_FIELDS must list exactly the AWG_OPTS names: "
            f"missing {sorted(names - set(AWG_DUMP_FIELDS))}, "
            f"extra {sorted(set(AWG_DUMP_FIELDS) - names)}"
        )


def gen_luci_settings_tab() -> str:
    doc_html = (
        "_('Further information about AmneziaWG interfaces and peers at %s.')"
        ".format('<a href=\\'https://docs.amnezia.org/documentation/amnezia-wg\\'>"
        "amnezia.org</a>')"
    )

    lines = [
        "",
        "\t\t// AmneziaWG specific parameters",
        "\t\ttry {",
        ("\t\t\ts.tab('amneziawg', _('AmneziaWG Settings'), " f"{doc_html});"),
        "\t\t}",
        "\t\tcatch(e) {}",
        "",
        *gen_luci_names(),
        "",
        *gen_luci_range_helper(),
        "",
        *gen_luci_check_helpers(),
    ]

    for opt in AWG_OPTS:
        lines.append("")
        if opt.kind == "bool":
            lines.append(
                "\t\to = s.taboption('amneziawg', form.Flag, "
                f"'{opt.uci}', _('{js_quote(opt.name)}'), "
                f"_('{js_quote(opt.description)}'));"
            )
        else:
            lines.extend(
                [
                    (
                        "\t\to = s.taboption('amneziawg', form.Value, "
                        f"'{opt.uci}', _('{js_quote(opt.name)}'), "
                        f"_('{js_quote(opt.description)}'));"
                    ),
                    f"\t\to.datatype = '{opt.luci_datatype}';",
                ]
            )

            if opt.placeholder is not None:
                if opt.placeholder.startswith("e.g. "):
                    example = opt.placeholder.removeprefix("e.g. ")
                    lines.append(
                        "\t\to.placeholder = _('e.g. %s').format("
                        f"'{js_quote(example)}');"
                    )
                else:
                    lines.append(f"\t\to.placeholder = '{js_quote(opt.placeholder)}';")

        lines.append("\t\to.optional = true;")
        if opt.secret:
            lines.append("\t\to.password = true;")

        lines.extend(gen_luci_validator(opt))

    text = "\n".join(lines) + "\n"

    checked = sum(1 for opt in AWG_OPTS if opt.check is not None)
    emitted = text.count("o.validate = ")
    if emitted != checked:
        raise RuntimeError(
            f"generated {emitted} validators for {checked} checked options"
        )

    return text


def gen_luci_peers_tab() -> str:
    doc_html = (
        "_('Further information about AmneziaWG interfaces and peers at %s.')"
        ".format('<a href=\\'https://docs.amnezia.org/documentation/amnezia-wg\\'>"
        "amnezia.org</a>')"
    )

    lines = [
        f"\t\t\ts.tab('peers', _('Peers'), {doc_html});",
    ]

    return "\n".join(lines) + "\n"


def gen_luci_import_setters() -> str:
    lines = [
        "",
        "\t\t\t\t\t// AmneziaWG specific parameters",
    ]

    for opt in AWG_OPTS:
        if opt.kind == "bool":
            value = f"config.interface_{opt.lower} === '1' ? '1' : '0'"
        else:
            value = f"config.interface_{opt.lower} || ''"

        lines.append(
            f"\t\t\t\t\ts.getOption('{opt.uci}')"
            f".getUIElement(s.section).setValue({value});"
        )

    return "\n".join(lines) + "\n"


def fix_luci_import_flags(path: Path) -> None:
    # Validate each AWG flag before a later directive can overwrite it.
    flags = ", ".join(
        f"['{opt.lower}', '{opt.name}']" for opt in AWG_OPTS if opt.kind == "bool"
    )
    text = read_text(path)
    # Preserve explicitly empty AWG flags for validation; other empty
    # directives retain the inherited WireGuard parser behavior.
    text = replace_literal_once(
        text,
        r"line.match(/^(\w+)\s*=\s*(.+)$/)",
        r"line.match(/^(\w+)\s*=\s*(.*)$/)",
        path=path,
        label="AWG import empty directives",
    )
    old = "\t\t\t\t\tif (val.length) {"
    new = (
        "\t\t\t\t\t// Validate AWG booleans before a repeated directive can overwrite them.\n"
        f"\t\t\t\t\tconst flag = section == 'interface' && [{flags}]"
        ".find(entry => entry[0] == key.toLowerCase());\n"
        "\t\t\t\t\tif (flag) {\n"
        "\t\t\t\t\t\tif (!/^(?:on|off|0|1)$/i.test(val))\n"
        "\t\t\t\t\t\t\treturn _('%s setting is invalid').format(flag[1]);\n"
        "\t\t\t\t\t\tval = /^(?:on|1)$/i.test(val) ? '1' : '0';\n"
        "\t\t\t\t\t}\n\n" + old
    )
    write_text(
        path,
        replace_literal_once(text, old, new, path=path, label="AWG import booleans"),
    )


def fix_luci_import_feedback(path: Path) -> None:
    text = read_text(path)
    old = "\t\t\t\t}).then(function() {\n" "\t\t\t\t\tcancel.click();\n" "\t\t\t\t});"
    new = (
        "\t\t\t\t}).then(function() {\n"
        "\t\t\t\t\tcancel.click();\n"
        "\t\t\t\t}, function(err) {\n"
        "\t\t\t\t\terror.firstChild.data = _('Cannot parse configuration: %s')"
        ".format(err.message);\n"
        "\t\t\t\t\terror.style.display = 'block';\n"
        "\t\t\t\t});"
    )
    # Both full interface import and peer import save through the form.
    if text.count(old) != 2:
        raise RuntimeError(
            f"{path}: expected two configuration import completion handlers"
        )
    write_text(path, text.replace(old, new))


def fix_luci_articles(path: Path) -> None:
    text = read_text(path)
    if text.count("a AmneziaWG") != 3:
        raise RuntimeError(f"{path}: expected three AmneziaWG article corrections")
    write_text(path, text.replace("a AmneziaWG", "an AmneziaWG"))


def fix_tools_articles(path: Path) -> None:
    text = read_text(path)
    if text.count("a AmneziaWG") != 2:
        raise RuntimeError(f"{path}: expected two AmneziaWG article corrections")
    write_text(path, text.replace("a AmneziaWG", "an AmneziaWG"))


def fix_tools_keepalive_validation(path: Path) -> None:
    text = read_text(path)
    old = "\treturn match(v, /^[0-9]{1,5}$/) && int(v) <= 65535;\n"
    new = (
        "\tlet parts = split(v, '-');\n"
        "\n"
        "\tif (length(parts) > 2)\n"
        "\t\treturn false;\n"
        "\n"
        "\tfor (let part in parts)\n"
        "\t\tif (!match(part, /^0*[0-9]{1,5}$/))\n"
        "\t\t\treturn false;\n"
        "\n"
        "\tif (int(parts[0]) > 65535)\n"
        "\t\treturn false;\n"
        "\n"
        "\tif (length(parts) == 1)\n"
        "\t\treturn true;\n"
        "\n"
        "\treturn int(parts[1]) <= 65535 && int(parts[1]) >= int(parts[0]);\n"
    )
    text = replace_literal_once(
        text,
        old,
        new,
        path=path,
        label="tools keepalive validation",
    )
    write_text(path, text)


def fix_watchdog_keepalive(path: Path) -> None:
    text = read_text(path)
    old = (
        "\t\t# If persistent_keepalive is not a number, set it to 0.\n"
        "\t\techo \"$persistent_keepalive\" | grep -qv '^[0-9]*$' && persistent_keepalive=0\n"
        "\t\t# Strip leading zeros to ensure decimal interpretation in shell arithmetic.\n"
        '\t\tpersistent_keepalive=${persistent_keepalive#"${persistent_keepalive%%[!0]*}"}\n'
        "\t\tpersistent_keepalive=${persistent_keepalive:-0}\n"
    )
    new = (
        "\t\t# AWG accepts a decimal interval or an inclusive range N-M.\n"
        "\t\t# Use the maximum interval for the handshake expiry threshold.\n"
        "\t\t# Invalid values and disabled keepalive are treated as zero.\n"
        "\t\tpersistent_keepalive=$(printf '%s\\n' \"$persistent_keepalive\" | awk -F- '\n"
        "\t\t\tNR == 1 && /^[0-9]+(-[0-9]+)?$/ && $1 + 0 <= 65535 &&\n"
        "\t\t\t    $NF + 0 <= 65535 && $1 + 0 <= $NF + 0 { upper = $NF + 0 }\n"
        '\t\t\tEND { printf "%d\\n", NR == 1 ? upper + 0 : 0 }\')\n'
    )
    text = replace_literal_once(
        text, old, new, path=path, label="watchdog keepalive range"
    )
    write_text(path, text)


def gen_luci_export_vars() -> str:
    lines = [
        "",
        "\t\t\t// AmneziaWG specific parameters",
    ]

    for opt in AWG_OPTS:
        lines.append(
            f"\t\t\tconst {opt.lower} = " f"s.formvalue(s.section, '{opt.uci}');"
        )

    return "\n".join(lines) + "\n"


def gen_luci_export_lines() -> str:
    lines = [
        "\t\t\t\t// AmneziaWG specific parameters",
    ]

    for opt in AWG_OPTS:
        if opt.kind == "bool":
            active = f"{opt.lower} == '1'"
            value = f"'{opt.name} = 1'"
        else:
            active = opt.lower
            value = f"'{opt.name} = ' + {opt.lower}"

        lines.append(f"\t\t\t\t{active} ? {value} : '# {opt.name} not defined',")

    return "\n".join(lines) + "\n"


def make_qr_generation_defensive(path: Path) -> None:
    start_re = re.compile(r"const svg = uqr\.renderSVG\(data, options\);")
    end_re = re.compile(r"dom\.content\(code, Object\.assign\(E\(svg\)")

    text = read_text(path)
    lines = text.splitlines(keepends=True)
    start_matches = [index for index, line in enumerate(lines) if start_re.search(line)]
    end_matches = [index for index, line in enumerate(lines) if end_re.search(line)]

    if len(start_matches) != 1:
        raise RuntimeError(
            f"expected exactly one QR start marker in {path}, found {len(start_matches)}"
        )
    if len(end_matches) != 1:
        raise RuntimeError(
            f"expected exactly one QR end marker in {path}, found {len(end_matches)}"
        )

    start_index = start_matches[0]
    end_index = end_matches[0]
    if end_index < start_index:
        raise RuntimeError(f"QR end marker precedes start marker in {path}")

    before = lines[:start_index]
    body = ["\t" + line for line in lines[start_index : end_index + 1]]
    after = lines[end_index + 1 :]

    try_block = [
        "\n",
        "\t// Large configurations may exceed QR code size limits.\n",
        "\ttry {\n",
    ]

    qr_error = "QR code generation failed. The configuration may be too large."
    catch_block = [
        "\t} catch (e) {\n",
        "\t\tconsole.warn('QR generation failed:', e);\n",
        "\n",
        "\t\tcode.style.opacity = '';\n",
        (
            "\t\tdom.content(code, E('div', "
            "{'class': 'alert-message warning', "
            "'style': 'margin:0;text-align:center'}, "
            f"[_('{qr_error}')]));\n"
        ),
        "\t}\n",
    ]

    write_text(path, "".join(before + try_block + body + catch_block + after))


def fix_luci_base64_validation(path: Path) -> None:
    text = read_text(path)

    old = (
        "\tif (value.length != 44 || !value.match(/^(?:[A-Za-z0-9+/]{4})*"
        "(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$/))\n"
        "\t\treturn _('Invalid Base64 key string');\n"
        "\n"
        '\tif (value[43] != "=" )\n'
        "\t\treturn _('Invalid Base64 key string');\n"
    )
    new = (
        "\tif (value.length != 44 || !value.match(/^[A-Za-z0-9+/]{42}"
        "[AEIMQUYcgkosw048]=$/))\n"
        "\t\treturn _('Invalid Base64 key string');\n"
    )
    text = replace_literal_once(
        text,
        old,
        new,
        path=path,
        label="canonical 32-byte Base64 validator",
    )
    write_text(path, text)


def fix_luci_persistent_keepalive(path: Path) -> None:
    text = read_text(path)

    validator_old = (
        "\n\t\t\t\tif (!stubValidator.apply('port', "
        "pconf.peer_persistentkeepalive || '0'))\n"
        "\t\t\t\t\treturn _('PersistentKeepAlive setting is invalid');"
    )
    validator_new = (
        "\n\t\t\t\tif (awgCheckU16Range(null, "
        "pconf.peer_persistentkeepalive) !== true)\n"
        "\t\t\t\t\treturn _('PersistentKeepAlive setting is invalid');"
    )
    form_old = (
        "\t\to = ss.option(form.Value, 'persistent_keepalive', "
        "_('Persistent Keep Alive'), "
        "_('Optional. Seconds between keep alive messages. Default is 0 (disabled). "
        "Recommended value if this device is behind a NAT is 25.'));\n"
        "\t\to.modalonly = true;\n"
        "\t\to.datatype = 'range(0,65535)';"
    )
    form_new = (
        "\t\to = ss.option(form.Value, 'persistent_keepalive', "
        "_('Persistent Keep Alive'), "
        "_('Optional. Seconds between keep alive messages. Number or range, 0-65535 seconds. "
        "Default is 0 (disabled).'));\n"
        "\t\to.modalonly = true;\n"
        "\t\to.datatype = 'string';\n"
        "\t\to.validate = awgCheckU16Range;"
    )

    text = replace_literal_once(
        text,
        validator_old,
        validator_new,
        path=path,
        label="PersistentKeepalive validator",
    )
    text = replace_literal_once(
        text,
        form_old,
        form_new,
        path=path,
        label="PersistentKeepalive form",
    )

    write_text(path, text)


def fix_luci_status_persistent_keepalive(path: Path) -> None:
    text = read_text(path)
    old = "_('every %ds', 'AmneziaWG keep alive interval').format(+peer.persistent_keepalive)"
    new = "_('every %s seconds', 'AmneziaWG keep alive interval').format(peer.persistent_keepalive)"

    text = replace_literal_once(
        text,
        old,
        new,
        path=path,
        label="PersistentKeepalive status rendering",
    )
    write_text(path, text)


def gen_luci_rpcd_awg_fields() -> str:
    lines = []

    for index, opt in enumerate(AWG_OPTS, start=4):
        if opt.name == "HeaderProtectionKey":
            value = f"record[{index}] == '(none)' ? '(none)' : '(hidden)'"
        elif opt.check == "junk":
            value = f"record[{index}] != '(null)' ? record[{index}] : null"
        else:
            value = f"record[{index}]"

        lines.append(f"\t\t\t\t\t\t\t{opt.snake}: {value},")

    return "\n".join(lines)


def fix_luci_rpcd_dump(path: Path) -> None:
    text = read_text(path)
    old = "\t\t\t\t\t\t\tlisten_port: record[3],\n\t\t\t\t\t\t\tfwmark: record[4],"
    new = (
        "\t\t\t\t\t\t\tlisten_port: record[3],\n"
        + gen_luci_rpcd_awg_fields()
        + "\n\t\t\t\t\t\t\tfwmark: record[length(record) - 1],"
    )

    text = replace_literal_once(
        text,
        old,
        new,
        path=path,
        label="AWG interface dump fields",
    )
    write_text(path, text)


def gen_luci_status_awg_items() -> str:
    lines = []

    for opt in AWG_OPTS:
        if opt.name == "HeaderProtectionKey":
            value = (
                f"iface.{opt.snake} == '(hidden)' "
                "? E('em', _('configured')) : E('em', _('none'))"
            )
        else:
            value = f"iface.{opt.snake}"

        lines.append(f"\t\t\t_('{js_quote(opt.name)}'), {value},")

    return "\n".join(lines)


def fix_luci_status_interface_details(path: Path) -> None:
    text = read_text(path)

    old = (
        "\t\t\t_('Firewall Mark'), iface.fwmark != 'off' ? iface.fwmark : E('em', _('none'))\n"
        "\t\t]),\n"
        "\t\tE('div', { 'class': 'right' }, ["
    )
    new = (
        "\t\t\t_('Firewall Mark'), iface.fwmark != 'off' ? iface.fwmark : E('em', _('none')),\n"
        + gen_luci_status_awg_items()
        + "\n\t\t]),\n"
        "\t\tE('div', { 'class': 'right' }, ["
    )

    text = replace_literal_once(
        text,
        old,
        new,
        path=path,
        label="AWG interface status details",
    )
    write_text(path, text)


def gen_kmod_makefile() -> str:
    version_lines, version_ref = make_version(AWG_KERNEL_VERSION)
    source_hash = archive_sha256(AWG_KERNEL_REPO, AWG_KERNEL_VERSION)
    source_url = f"{github_codeload_base(AWG_KERNEL_REPO)}v{version_ref}?"
    module_dir = f"amneziawg-linux-kernel-module-{version_ref}"

    tab = "\t"
    continuation = "\\"
    lines = [
        "#",
        f"# {PROJECT_COPYRIGHT}",
        "#",
        "# SPDX-License-Identifier: GPL-2.0-only",
        "",
        "include $(TOPDIR)/rules.mk",
        "include $(INCLUDE_DIR)/kernel.mk",
        "",
        "PKG_NAME:=amneziawg",
        *version_lines,
        "PKG_RELEASE:=1",
        "",
        f"PKG_SOURCE:={module_dir}.tar.gz",
        f"PKG_SOURCE_URL:={source_url}",
        f"PKG_HASH:={source_hash}",
        f"PKG_BUILD_DIR:=$(KERNEL_BUILD_DIR)/{module_dir}",
        "",
        f"PKG_LICENSE:={AWG_KERNEL_LICENSE}",
        f"PKG_LICENSE_FILES:={AWG_KERNEL_LICENSE_FILES}",
        f"PKG_MAINTAINER:={AWG_MAINTAINER}",
        "",
        "PKG_BUILD_PARALLEL:=1",
        "",
        "MAKE_PATH:=src",
        "PKG_EXTMOD_SUBDIRS:=src",
        "",
        "include $(INCLUDE_DIR)/package.mk",
        "",
        "define KernelPackage/amneziawg",
        "  SUBMENU:=Network Support",
        "  TITLE:=AmneziaWG VPN Kernel Module",
        "  FILES:=$(PKG_BUILD_DIR)/$(MAKE_PATH)/amneziawg.ko",
        "  AUTOLOAD:=$(call AutoProbe,amneziawg)",
        f"  DEPENDS:= {continuation}",
        f"    +kmod-udptunnel4 {continuation}",
        f"    +IPV6:kmod-udptunnel6 {continuation}",
        f"    +kmod-crypto-lib-chacha20poly1305 {continuation}",
        "    +kmod-crypto-lib-curve25519",
        "endef",
        "",
        "define KernelPackage/amneziawg/description",
        "  AmneziaWG is a WireGuard-derived VPN protocol with configurable traffic",
        "  obfuscation. This package provides the AmneziaWG Linux kernel module.",
        "endef",
        "",
        f"MAKE_OPTS:= {continuation}",
        f'{tab}M="$(PKG_BUILD_DIR)/$(MAKE_PATH)" {continuation}',
        f'{tab}WIREGUARD_VERSION="{version_ref}"',
        "",
        "define Build/Compile",
        f"{tab}+$(KERNEL_MAKE) $(PKG_JOBS) {continuation}",
        f"{tab}{tab}$(MAKE_OPTS) {continuation}",
        f"{tab}{tab}modules",
        "endef",
        "",
        "$(eval $(call KernelPackage,amneziawg))",
    ]
    return "\n".join(lines) + "\n"


def update_kmod(*, stage: str) -> None:
    rm_rf(AWG_KMOD_DIR)

    if stage not in AWG_STAGES:
        print(f"Removed {AWG_KMOD_DIR}: no vanilla WireGuard source package exists")
        return

    write_text(AWG_KMOD_MAKEFILE, gen_kmod_makefile())
    assert_no_wg_leftovers(AWG_KMOD_DIR)

    print("Generated:")
    print(f"  {AWG_KMOD_MAKEFILE} (PKG_VERSION={AWG_KERNEL_VERSION})")


def update_tools(*, stage: str) -> None:
    print("Fetching WireGuard tools package from OpenWrt:")
    print(f"  repo: {OPENWRT_REPO}")
    print(f"  ref:  {OPENWRT_REF}")
    print(f"  dir:  {OPENWRT_WG_TOOLS_DIR}")

    copy_baseline(
        "openwrt",
        AWG_TOOLS_DIR,
        OPENWRT_SRC_DIR,
        OPENWRT_REPO,
        OPENWRT_REF,
        OPENWRT_WG_TOOLS_DIR,
    )

    if stage == "vanilla":
        print("Updated vanilla WireGuard tree:")
        print(f"  {AWG_TOOLS_DIR}")
        return

    rename_path(
        AWG_FILES_DIR / "wireguard_watchdog",
        AWG_TOOLS_WATCHDOG_FILE,
    )

    rename_path(
        AWG_FILES_DIR / "wireguard_up_route",
        AWG_TOOLS_UP_ROUTE_FILE,
    )

    rename_path(
        AWG_FILES_DIR / "wireguard-tools.defaults",
        AWG_TOOLS_DEFAULTS_FILE,
    )

    rename_path(
        AWG_FILES_DIR / "wireguard.uc",
        AWG_TOOLS_PROTO_FILE,
    )

    if stage == "files":
        print("Updated file/path rename tree:")
        print(f"  {AWG_TOOLS_DIR}")
        return

    rewrite_text_tree(
        AWG_TOOLS_DIR,
        rename_wg_to_awg_text,
        skip_path=is_svg,
    )

    if stage in ("text", "awg-kmod"):
        print("Updated textual rename tree:")
        print(f"  {AWG_TOOLS_DIR}")
        return

    update_tools_makefile(AWG_TOOLS_DIR / "Makefile")
    fix_tools_description(AWG_TOOLS_DIR / "Makefile")
    fix_tools_install_binary_name(AWG_TOOLS_DIR / "Makefile")

    insert_after_line(
        AWG_TOOLS_PROTO_FILE,
        r"awg_config \+= sprintf\('FwMark=%s\\n', config\.fwmark\);",
        gen_tools_ucode_options(),
    )

    fix_tools_articles(AWG_TOOLS_PROTO_FILE)
    fix_tools_keepalive_validation(AWG_TOOLS_PROTO_FILE)
    add_modifications_copyright_after_shebang(AWG_TOOLS_PROTO_FILE, prefix="//")
    add_spdx_header(AWG_TOOLS_PROTO_FILE, prefix="//")
    add_spdx_header(AWG_TOOLS_UP_ROUTE_FILE, prefix="#")
    add_spdx_header(AWG_TOOLS_DEFAULTS_FILE, prefix="#")
    normalize_watchdog_license(AWG_TOOLS_WATCHDOG_FILE)
    fix_watchdog_keepalive(AWG_TOOLS_WATCHDOG_FILE)
    add_modifications_copyright_after_shebang(AWG_TOOLS_WATCHDOG_FILE, prefix="#")
    assert_no_wg_leftovers(AWG_TOOLS_DIR)

    print("Updated:")
    print(f"  {AWG_TOOLS_DIR}")


def update_luci(*, stage: str) -> None:
    print("Fetching LuCI WireGuard protocol package from:")
    print(f"  repo: {LUCI_REPO}")
    print(f"  ref:  {LUCI_REF}")
    print(f"  dir:  {LUCI_WG_PROTO_DIR}")

    copy_baseline(
        "luci", AWG_LUCI_DIR, LUCI_SRC_DIR, LUCI_REPO, LUCI_REF, LUCI_WG_PROTO_DIR
    )

    if stage == "vanilla":
        print("Updated vanilla WireGuard tree:")
        print(f"  {AWG_LUCI_DIR}")
        return

    rename_path(
        AWG_LUCI_DIR / "htdocs/luci-static/resources/protocol/wireguard.js",
        AWG_LUCI_PROTO_FILE,
    )

    rename_path(
        AWG_LUCI_DIR / "htdocs/luci-static/resources/view/wireguard",
        AWG_LUCI_DIR / "htdocs/luci-static/resources/view/amneziawg",
    )

    rename_path(
        AWG_LUCI_DIR / "root/usr/share/luci/menu.d/luci-proto-wireguard.json",
        AWG_LUCI_DIR / "root/usr/share/luci/menu.d/luci-proto-amneziawg.json",
    )

    rename_path(
        AWG_LUCI_DIR / "root/usr/share/rpcd/ucode/luci.wireguard",
        AWG_LUCI_DIR / "root/usr/share/rpcd/ucode/luci.amneziawg",
    )

    rename_path(
        AWG_LUCI_DIR / "root/usr/share/rpcd/acl.d/luci-wireguard.json",
        AWG_LUCI_DIR / "root/usr/share/rpcd/acl.d/luci-amneziawg.json",
    )

    if stage == "files":
        print("Updated file/path rename tree:")
        print(f"  {AWG_LUCI_DIR}")
        return

    rewrite_text_tree(
        AWG_LUCI_DIR,
        rename_wg_to_awg_text,
        skip_path=is_svg,
    )

    if stage in ("text", "awg-kmod", "awg-tools"):
        print("Updated textual rename tree:")
        print(f"  {AWG_LUCI_DIR}")
        return

    update_luci_makefile(AWG_LUCI_DIR / "Makefile")
    fix_luci_base64_validation(AWG_LUCI_PROTO_FILE)
    fix_luci_persistent_keepalive(AWG_LUCI_PROTO_FILE)
    fix_luci_import_flags(AWG_LUCI_PROTO_FILE)
    fix_luci_import_feedback(AWG_LUCI_PROTO_FILE)
    fix_luci_articles(AWG_LUCI_PROTO_FILE)
    fix_luci_status_persistent_keepalive(AWG_LUCI_STATUS_FILE)
    fix_luci_status_interface_details(AWG_LUCI_STATUS_FILE)
    fix_luci_rpcd_dump(AWG_LUCI_RPCD_FILE)

    insert_after_line(
        AWG_LUCI_PROTO_FILE,
        r"o\.datatype = 'cidr6';",
        gen_luci_settings_tab(),
    )

    replace_call_block(
        AWG_LUCI_PROTO_FILE,
        r"s\.tab\('peers'",
        gen_luci_peers_tab(),
    )

    insert_after_line(
        AWG_LUCI_PROTO_FILE,
        r"s\.getOption\('addresses'\)\.getUIElement\(s\.section\)",
        gen_luci_import_setters(),
    )

    insert_after_line(
        AWG_LUCI_PROTO_FILE,
        r"s\.formvalue\(s\.section, 'listen_port'\) \|\| '51820';",
        gen_luci_export_vars(),
    )

    insert_after_line(
        AWG_LUCI_PROTO_FILE,
        r"dns && dns\.length .*'DNS = '.*'# DNS not defined',",
        gen_luci_export_lines(),
    )

    make_qr_generation_defensive(AWG_LUCI_PROTO_FILE)

    add_modifications_copyright(AWG_LUCI_PROTO_FILE, prefix="//")
    add_modifications_copyright(AWG_LUCI_STATUS_FILE, prefix="//")
    add_copyright_after_existing(AWG_LUCI_RPCD_FILE, prefix="//")
    assert_no_wg_leftovers(AWG_LUCI_DIR)

    print("Updated:")
    print(f"  {AWG_LUCI_DIR}")


STAGES = ("vanilla", "files", "text", "awg-kmod", "awg-tools", "awg-luci")
AWG_STAGES = ("awg-kmod", "awg-tools", "awg-luci")


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Generate AmneziaWG OpenWrt packages from upstream sources."
    )

    parser.add_argument(
        "target",
        nargs="?",
        choices=(
            "tools",
            "luci",
            "kmod",
            "all",
            "check",
            "snapshot",
            "check-stage",
            "check-generated",
        ),
        default="all",
        help="what to generate",
    )

    parser.add_argument(
        "--snapshot-dir",
        type=Path,
        help="snapshot output directory (snapshot) or existing frozen inputs",
    )

    stages = parser.add_mutually_exclusive_group()
    stages.add_argument(
        "--stage",
        choices=STAGES,
        help=(
            "generation stage: vanilla upstream, file/path renames, textual "
            "wg->awg renames, or the AmneziaWG kmod/tools/LuCI changes"
        ),
    )
    stages.add_argument(
        "--vanilla-only",
        dest="stage",
        action="store_const",
        const="vanilla",
        help="copy vanilla upstream WireGuard packages without renames",
    )
    stages.add_argument(
        "--rename-files-only",
        "--rename-only",
        dest="stage",
        action="store_const",
        const="files",
        help="copy upstream packages and rename paths/files only",
    )
    stages.add_argument(
        "--rename-text-only",
        dest="stage",
        action="store_const",
        const="text",
        help="also rename WireGuard/wg identifiers in file contents",
    )

    parser.set_defaults(stage="awg-luci")
    return parser.parse_args()


def main() -> None:
    args = parse_args()

    check_awg_checks()

    if args.target == "snapshot":
        if args.snapshot_dir is None:
            raise RuntimeError("snapshot requires --snapshot-dir")
        snapshot_sources(args.snapshot_dir)
        return
    if args.target == "check-stage":
        check_stage(args.stage)
        return
    if args.target == "check-generated":
        check_generated(args.snapshot_dir)
        return

    if args.snapshot_dir is not None:
        load_snapshot(args.snapshot_dir)

    if args.target == "check" or args.stage in AWG_STAGES:
        if args.snapshot_dir is None:
            check_awg_version()
        check_awg_upstream_contract()

    if args.target == "check":
        return

    if args.target in ("tools", "all"):
        update_tools(stage=args.stage)

    if args.target in ("luci", "all"):
        update_luci(stage=args.stage)

    if args.target in ("kmod", "all"):
        update_kmod(stage=args.stage)


if __name__ == "__main__":
    main()
