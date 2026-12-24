"""Validate a private skills catalog and update only the generated README block."""
import argparse
import re
from pathlib import Path

START = "<!-- skills:start -->"
END = "<!-- skills:end -->"
SECRET = re.compile(r"(?i)github_pat_\w{20,}|gh[pousr]_\w{20,}|sk-[\w-]{20,}|-----BEGIN [A-Z ]*PRIVATE KEY-----|(?:password|api[_-]?key|token)\s*[:=]\s*['\"]?[\w./+-]{12,}|https?://[^\s/]+:[^\s/]+@")

def audit(path):
    if path.is_symlink() or getattr(path.lstat(), "st_file_attributes", 0) & 1024:
        raise ValueError(f"链接或联接 {path}")
    if path.name.lower() in {".git", ".system", "__pycache__", "node_modules", ".ssh"}:
        raise ValueError(f"非技能内容 {path}")
    if path.is_dir():
        for child in path.iterdir():
            audit(child)
        return
    if not path.is_file() or path.name.lower().startswith(".env") or path.suffix.lower() in {".pem",".key",".pfx",".p12",".pyc"}:
        raise ValueError(f"需人工检查 {path}")
    text = path.read_text(encoding="utf-8-sig")
    if "\0" in text or SECRET.search(text):
        raise ValueError(f"疑似敏感或二进制文件 {path}")

def catalog(root, write):
    rows = [START, "## 技能目录", ""]
    for item in sorted(root.iterdir()):
        if item.name == ".git":
            continue
        audit(item)
        if not item.is_dir():
            continue
        if not re.fullmatch(r"[a-z0-9]+(?:-[a-z0-9]+)*", item.name):
            raise ValueError(item.name)
        doc = (item / "SKILL.md").read_text(encoding="utf-8-sig")
        head = re.match(r"^---\n(.*?)\n---\n", doc, re.S)
        if not head or not re.search(r"^name:\s*" + re.escape(item.name) + r"\s*$", head[1], re.M):
            raise ValueError(f"技能名称不符 {item.name}")
        title = re.search(r"^# (.+)$", doc, re.M)
        rows.append(f"- [{item.name}]({item.name}/SKILL.md) — {title[1] if title else item.name}")
    if len(rows) == 3:
        raise ValueError("未找到技能")
    block = "\n".join(rows + [END])
    print(block)
    if write:
        path = root / "README.md"
        old = path.read_text(encoding="utf-8-sig") if path.exists() else "# My Codex Skills\n"
        if START not in old and END not in old:
            new = old.rstrip() + "\n\n" + block + "\n"
        elif old.count(START) == old.count(END) == 1 and old.index(START) < old.index(END):
            new = old.split(START)[0] + block + old.split(END)[1]
        else:
            raise ValueError("README 目录标记异常")
        if new != old:
            path.write_text(new, encoding="utf-8")

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("--write", action="store_true")
    args = parser.parse_args()
    catalog(args.root, args.write)
