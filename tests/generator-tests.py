#!/usr/bin/env python3
"""Offline tests for snapshot integrity and the seven-commit stage contract."""

import hashlib
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import generate  # noqa: E402


def git(repo, *args):
    return subprocess.check_output(
        ["git", "-C", str(repo), *args], text=True, stderr=subprocess.STDOUT
    ).strip()


def init_repo(repo, path, text):
    repo.mkdir()
    git(repo, "init", "-q", "-b", "master")
    git(repo, "config", "user.name", "Fixture")
    git(repo, "config", "user.email", "fixture@example.invalid")
    p = repo / path
    p.parent.mkdir(parents=True)
    p.write_text(text)
    git(repo, "add", ".")
    git(repo, "commit", "-qm", "Initial")


class SnapshotTest(unittest.TestCase):
    def test_snapshot_is_frozen_and_integrity_checked(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            openwrt = root / "openwrt"
            luci = root / "luci"
            ow_path = Path(generate.OPENWRT_WG_TOOLS_DIR) / "Makefile"
            lu_path = Path(generate.LUCI_WG_PROTO_DIR) / "Makefile"
            init_repo(openwrt, ow_path, "original tools\n")
            init_repo(luci, lu_path, "original luci\n")
            snapshot = root / "snapshot"

            # Only AWG tag checks/downloads are mocked; the branch checkouts
            # below use real git against local moving repositories.
            old_cache = generate.ARCHIVE_CACHE.copy()
            old_snapshot = generate.SOURCE_SNAPSHOT
            try:
                with (
                    patch.object(generate, "OPENWRT_REPO", str(openwrt)),
                    patch.object(generate, "OPENWRT_REF", "master"),
                    patch.object(generate, "LUCI_REPO", str(luci)),
                    patch.object(generate, "LUCI_REF", "master"),
                    patch.object(generate, "check_awg_version"),
                    patch.object(generate, "check_awg_upstream_contract"),
                    patch.object(generate, "archive_bytes", return_value=b"fixture"),
                ):
                    generate.snapshot_sources(snapshot)
                    manifest = json.loads((snapshot / "manifest.json").read_text())
                    self.assertEqual(
                        manifest["wireguard"]["openwrt"]["commit"],
                        git(openwrt, "rev-parse", "HEAD"),
                    )
                    self.assertEqual(
                        manifest["archives"]["tools"]["sha256"],
                        hashlib.sha256(b"fixture").hexdigest(),
                    )
                    # Upstream moves between stages; the copy must stay fixed.
                    (openwrt / ow_path).write_text("new tools\n")
                    git(openwrt, "add", ".")
                    git(openwrt, "commit", "-qm", "Move reference")
                    generate.load_snapshot(snapshot)
                    with patch.object(
                        generate,
                        "sparse_checkout",
                        side_effect=AssertionError("network/fetch in stage"),
                    ):
                        generate.copy_baseline(
                            "openwrt",
                            root / "out",
                            root / "unused",
                            str(openwrt),
                            "master",
                            generate.OPENWRT_WG_TOOLS_DIR,
                        )
                    self.assertEqual(
                        (root / "out" / "Makefile").read_text(), "original tools\n"
                    )
                    # Loading a partially written or modified snapshot must fail.
                    (snapshot / "tools.tar.gz").write_bytes(b"changed")
                    with self.assertRaisesRegex(RuntimeError, "archive changed"):
                        generate.load_snapshot(snapshot)
                    (snapshot / "tools.tar.gz").write_bytes(b"fixture")
                    (snapshot / "openwrt" / "Makefile").write_text("modified")
                    with self.assertRaisesRegex(RuntimeError, "package changed"):
                        generate.load_snapshot(snapshot)
            finally:
                generate.SOURCE_SNAPSHOT = old_snapshot
                generate.ARCHIVE_CACHE.clear()
                generate.ARCHIVE_CACHE.update(old_cache)

    def test_independent_generated_tree_comparison_rejects_drift(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for package in generate.PACKAGE_DIRS:
                (root / package).mkdir()
                (root / package / "Makefile").write_text("expected")

            # Exercise the comparison without fetching any upstream or
            # executing generation: the child supplies the expected tree.
            def build_fixture(_cmd, *, cwd, check):
                self.assertTrue(check)
                for package in generate.PACKAGE_DIRS:
                    (cwd / package).mkdir()
                    (cwd / package / "Makefile").write_text("expected")

            old = Path.cwd()
            try:
                os.chdir(root)
                with patch.object(
                    generate.subprocess, "run", side_effect=build_fixture
                ):
                    generate.check_generated(root / "unused-snapshot")
                    (root / generate.AWG_TOOLS_DIR / "Makefile").write_text("drift")
                    with self.assertRaisesRegex(RuntimeError, "Generated tree differs"):
                        generate.check_generated(root / "unused-snapshot")
            finally:
                os.chdir(old)

    def test_signature_includes_executable_bits_and_symlinks(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            p = root / "script"
            p.write_text("test")
            original = generate.tree_signature(root)
            os.chmod(p, 0o755)
            self.assertNotEqual(original, generate.tree_signature(root))
            (root / "link").symlink_to("script")
            self.assertEqual(
                generate.tree_signature(root)["link"], ["symlink", "script"]
            )


class LuCIReviewTest(unittest.TestCase):
    def test_import_feedback_requires_both_upstream_handlers(self):
        handler = (
            "\t\t\t\t}).then(function() {\n" "\t\t\t\t\tcancel.click();\n" "\t\t\t\t});"
        )
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "protocol.js"
            path.write_text(handler + "\n" + handler)
            generate.fix_luci_import_feedback(path)
            self.assertEqual(
                path.read_text().count("error.style.display = 'block';"), 2
            )
            for count in (0, 1, 3):
                path.write_text((handler + "\n") * count)
                with self.assertRaisesRegex(RuntimeError, "expected two"):
                    generate.fix_luci_import_feedback(path)

    def test_article_correction_requires_expected_upstream_phrases(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "protocol.js"
            path.write_text(
                "a AmneziaWG configuration\na AmneziaWG peer\na AmneziaWG client"
            )
            generate.fix_luci_articles(path)
            self.assertEqual(path.read_text().count("an AmneziaWG"), 3)
            with self.assertRaisesRegex(RuntimeError, "expected three"):
                generate.fix_luci_articles(path)


class WatchdogReviewTest(unittest.TestCase):
    def test_keepalive_patch_is_exact_and_fails_closed(self):
        old = (
            "\t\t# If persistent_keepalive is not a number, set it to 0.\n"
            "\t\techo \"$persistent_keepalive\" | grep -qv '^[0-9]*$' && persistent_keepalive=0\n"
            "\t\t# Strip leading zeros to ensure decimal interpretation in shell arithmetic.\n"
            '\t\tpersistent_keepalive=${persistent_keepalive#"${persistent_keepalive%%[!0]*}"}\n'
            "\t\tpersistent_keepalive=${persistent_keepalive:-0}\n"
        )
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "amneziawg_watchdog"
            prefix = "#!/bin/sh\n# unchanged header\n"
            suffix = '\t\tif [ "$persistent_keepalive" != 0 ]; then\n'
            path.write_text(prefix + old + suffix)
            generate.fix_watchdog_keepalive(path)
            patched = path.read_text()
            self.assertTrue(patched.startswith(prefix))
            self.assertTrue(patched.endswith(suffix))
            self.assertNotIn(old, patched)
            self.assertIn("maximum interval", patched)
            for body in ("", old * 2, old.replace("grep -qv", "grep -q")):
                path.write_text(prefix + body + suffix)
                before = path.read_bytes()
                with self.assertRaisesRegex(
                    RuntimeError, "expected exactly one marker"
                ):
                    generate.fix_watchdog_keepalive(path)
                self.assertEqual(path.read_bytes(), before)


class StageTest(unittest.TestCase):
    def test_final_stages_require_exact_paths(self):
        for stage, paths in generate.STAGE_CHANGED_PATHS.items():
            status = "A" if stage == "awg-kmod" else "M"
            changes = [(status, p) for p in paths]
            generate.validate_stage_changes(stage, changes)
            with self.assertRaises(RuntimeError):
                generate.validate_stage_changes(
                    stage, changes + [("M", "amneziawg-tools/extra")]
                )
            with self.assertRaises(RuntimeError):
                generate.validate_stage_changes(stage, changes[:-1])

    def test_early_stages_reject_wrong_kind_of_change(self):
        generate.validate_stage_changes("vanilla", [("A", "amneziawg-tools/Makefile")])
        generate.validate_stage_changes("text", [("M", "amneziawg-tools/Makefile")])
        generate.validate_stage_changes(
            "files",
            [
                (
                    "R100",
                    "amneziawg-tools/files/wireguard.uc",
                    "amneziawg-tools/files/amneziawg.uc",
                )
            ],
        )
        for stage, changes in (
            ("vanilla", [("A", "amneziawg/Makefile")]),
            ("text", [("A", "amneziawg-tools/extra")]),
            ("files", [("R90", "amneziawg-tools/old", "amneziawg-tools/new")]),
            ("text", [("M", "README.md")]),
        ):
            with self.assertRaises(RuntimeError):
                generate.validate_stage_changes(stage, changes)

    def test_stage_parser_with_real_git_index(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp) / "repo"
            init_repo(repo, "amneziawg-tools/files/wireguard.uc", "contents\n")
            git(
                repo,
                "mv",
                "amneziawg-tools/files/wireguard.uc",
                "amneziawg-tools/files/amneziawg.uc",
            )
            old = Path.cwd()
            try:
                os.chdir(repo)
                generate.check_stage("files")
                Path("amneziawg-tools/files/amneziawg.uc").write_text("changed\n")
                git(repo, "add", ".")
                with self.assertRaises(RuntimeError):
                    generate.check_stage("files")
            finally:
                os.chdir(old)


if __name__ == "__main__":
    unittest.main(verbosity=2)
