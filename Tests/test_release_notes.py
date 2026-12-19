import json
import subprocess
import unittest
from unittest.mock import patch

from Scripts import release_notes as notes


REPO = "example/SnowAir-Mac"
LOG = """# 更新日志

## [Unreleased]

下一版的功能

## [1.2.3-rc.1] - 2026-12-19

### 新增
- 新增录屏。

## [1.2.2]

旧版本
"""


class ReleaseNotesTests(unittest.TestCase):
    def test_release_title_has_one_version_prefix(self):
        for tag in ["0.0.1", "v0.0.1", "release-0.0.1"]:
            self.assertEqual(notes.release_title(tag), "SnowAir Mac v0.0.1")
        self.assertEqual(notes.release_title("v0.0.1-rc.1"), "SnowAir Mac v0.0.1-rc.1")
        with self.assertRaises(ValueError):
            notes.release_title("vv0.0.1")

    def test_changelog_uses_only_the_published_section(self):
        changes = notes.sections(LOG)
        body = notes.render(REPO, "v1.2.3-rc.1", changes["1.2.3-rc.1"])
        self.assertIn("## 更新日志（Changelog）\n\n### 新增\n- 新增录屏。", body)
        self.assertNotIn("下一版的功能", body)
        self.assertNotIn("旧版本", body)

    def test_version_boundaries(self):
        changes = notes.sections(LOG)
        self.assertEqual(changes["1.2.3-rc.1"], "### 新增\n- 新增录屏。")
        self.assertEqual(changes["Unreleased"], "下一版的功能")
        with self.assertRaises(ValueError):
            notes.sections(LOG + "\n## [v1.2.2]\n重复标题")

    def test_tag_prefix_does_not_affect_download_or_channel(self):
        for tag in ["v1.2.3", "1.2.3", "release-1.2.3", "release-1.2.3-rc.1"]:
            body = notes.render(REPO, tag, "更新")
            self.assertIn("预发布版" if "rc.1" in tag else "正式版", body)
            self.assertIn(f"/download/{tag}/SnowAir-Mac.zip.sha256", body)

    def test_merge_preserves_manual_notes_and_is_idempotent(self):
        def render(changes, old):
            return notes.render(REPO, "v1.2.3", changes, old)

        old = "手写前言\n" + render("旧内容", "补充说明")
        new = render("修正说明", old)
        self.assertTrue(new.startswith("手写前言\n"))
        self.assertTrue(new.endswith("补充说明"))
        self.assertNotIn("旧内容", new)
        self.assertEqual(render("修正说明", new), new)
        with self.assertRaises(ValueError):
            render("更新", old.replace(notes.END, ""))

    @patch.object(notes.Path, "read_text", return_value=LOG)
    @patch.object(notes.subprocess, "run")
    def test_exact_version_first_then_unreleased_from_tag(self, run, read):
        run.return_value = subprocess.CompletedProcess([], 0, "## [Unreleased]\n标签上的改动")
        self.assertEqual(notes.tag_changes("v1.2.2", "1.2.2"), "旧版本")
        self.assertEqual(notes.tag_changes("v2.0.0", "2.0.0"), "标签上的改动")

    @patch.object(notes.Path, "read_text", return_value=LOG)
    @patch.object(notes.subprocess, "check_output")
    @patch.object(notes.subprocess, "run")
    def test_sync_only_patches_body_for_matching_published_versions(self, run, fetch, read):
        release = dict(id=1, name="手写标题", tag_name="v1.2.2", draft=False, body="手写说明")
        unchanged = notes.render(REPO, "v1.2.2", "旧版本", "手写说明")
        fetch.return_value = json.dumps([
            [dict(release, id=2, draft=True), dict(release, id=3, tag_name="2.0.0")],
            [release, dict(release, id=4, body=unchanged)],
        ])
        notes.sync(REPO)
        run.assert_called_once()
        self.assertIn("PATCH", run.call_args.args[0])
        self.assertIn(f"repos/{REPO}/releases/1", run.call_args.args[0])
        self.assertEqual(json.loads(run.call_args.kwargs["input"]), {"body": unchanged})

    @patch.object(notes.Path, "read_text", return_value=LOG)
    @patch.object(notes.subprocess, "check_output")
    @patch.object(notes.subprocess, "run")
    def test_sync_migrates_old_generated_title(self, run, fetch, read):
        tag = "1.2.3-rc.1"
        body = notes.render(REPO, tag, notes.sections(LOG)[tag])
        release = dict(id=1, name=f"SnowAir {tag}", tag_name=tag, draft=False, body=body)
        fetch.return_value = json.dumps([[release]])
        notes.sync(REPO)
        run.assert_called_once()
        self.assertEqual(json.loads(run.call_args.kwargs["input"]), {"name": "SnowAir Mac v1.2.3-rc.1"})
