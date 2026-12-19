"""Render notes for a tag, or sync explicitly versioned sections to published releases."""

import json
import os
from pathlib import Path
import re
import subprocess
import sys

START = "<!-- snowair-release:start -->"
END = "<!-- snowair-release:end -->"
TAG = re.compile(r"(?:release-|v)?(\d+\.\d+\.\d+(?:-[0-9A-Za-z][0-9A-Za-z.-]*)?)")


def release_title(tag):
    match = TAG.fullmatch(tag)
    if not match:
        raise ValueError(f"无效的版本标签 {tag}")
    return f"SnowAir Mac v{match[1]}"


def sections(markdown):
    result = {}
    for block in re.split(r"^##[ \t]+", markdown, flags=re.M)[1:]:
        title, _, text = block.partition("\n")
        key = title.split(" - ", 1)[0].strip().strip("[]")
        match = TAG.fullmatch(key)
        if match:
            key = match[1]
        if key in result:
            raise ValueError(f"重复的更新日志标题 {key}")
        result[key] = text.strip()
    return result


def tag_changes(tag, version):
    # Use the tagged tree even when a release is re-run after main has moved.
    ref = f"refs/tags/{tag}"
    source = subprocess.run(["git", "show", f"{ref}:CHANGELOG.md"], text=True,
                            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    notes = sections(source.stdout)
    # A later correction on main should survive rebuilding an older tag.
    published = sections(Path("CHANGELOG.md").read_text())
    changes = published.get(version) or notes.get(version) or notes.get("Unreleased")
    if changes:
        return changes

    history = subprocess.check_output(
        ["git", "tag", "--merged", ref, "--sort=-creatordate"], text=True)
    previous = next((name for name in history.splitlines()
                     if name != tag and TAG.fullmatch(name)), None)
    revisions = f"refs/tags/{previous}..{ref}" if previous else ref
    log = subprocess.check_output(
        ["git", "log", "--no-merges", "--format=- %s", revisions], text=True).strip()
    return log or "此版本与上一标签使用相同的代码。"


def render(repo, tag, changes, old=""):
    version = TAG.fullmatch(tag)[1]
    kind = "预发布版" if "-" in version else "正式版"
    base = f"https://github.com/{repo}"
    download = f"{base}/releases/download/{tag}/SnowAir-Mac.zip"
    block = f"""{START}
**{kind}** · macOS 15.0 及以上 · Apple 芯片和 Intel 通用版 · 简体中文

[下载 SnowAir-Mac.zip]({download}) · [SHA-256 校验文件]({download}.sha256) · [使用说明]({base}/blob/{tag}/README.md)

## 更新日志（Changelog）

{changes}

## 安装与使用

1. 更新前从菜单栏退出轻雪。解压后将 `SnowAir.app` 拖到「应用程序」。此构建使用临时签名，未经 Apple 公证。
2. 首次截图或录屏时，在「系统设置 → 隐私与安全性 → 屏幕与系统录音」中允许轻雪，按系统提示重新打开应用。
3. 默认快捷键为 `F1` 截图、`F2` 录屏、`F3` 白板、`Option + V` 剪贴板、`Option + C` 快捷翻译。如果功能键控制亮度等系统功能，请同时按住 `fn`。

[查看该版本的提交记录]({base}/commits/{tag})
{END}"""
    if START in changes or END in changes:
        raise ValueError("更新日志包含保留的 Release 标记")
    if START in old or END in old:
        if old.count(START) != 1 or old.count(END) != 1 or old.index(END) < old.index(START):
            raise ValueError("Release 标记不完整，已保留原文")
        return old.partition(START)[0] + block + old.partition(END)[2]
    if old.strip() == f"**Full Changelog**: {base}/commits/{tag}":
        return block
    return block + ("\n\n" + old if old.strip() else "")


def sync(repo):
    notes = sections(Path("CHANGELOG.md").read_text())
    endpoint = f"repos/{repo}/releases"
    pages = json.loads(subprocess.check_output(
        ["gh", "api", "--paginate", "--slurp", endpoint + "?per_page=100"]))
    for page in pages:
        for release in page:
            tag = release["tag_name"]
            match = TAG.fullmatch(tag)
            if release["draft"] or not match or not notes.get(match[1]):
                continue
            old = release["body"] or ""
            body = render(repo, tag, notes[match[1]], old)
            updates = {}
            if body != old:
                updates["body"] = body
            # Migrate only the former workflow's default title, preserving manual titles.
            if release.get("name") == f"SnowAir {tag}":
                updates["name"] = release_title(tag)
            if updates:
                subprocess.run(["gh", "api", "--silent", "--method", "PATCH",
                                f"{endpoint}/{release['id']}", "--input", "-"],
                               input=json.dumps(updates), text=True, check=True)
                print(f"已更新 {tag}")


if __name__ == "__main__":
    repo = os.environ["GITHUB_REPOSITORY"]
    arg = sys.argv[1]
    if arg == "--sync":
        sync(repo)
    elif arg == "--title":
        print(release_title(sys.argv[2]))
    else:
        version = TAG.fullmatch(arg)[1]
        old = (json.loads(Path(sys.argv[2]).read_text()).get("body") or "") if len(sys.argv) > 2 else ""
        sys.stdout.write(render(repo, arg, tag_changes(arg, version), old))
