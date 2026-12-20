#!/usr/bin/env python3
"""Inspect staged Git blobs, never files from untracked working directories."""
import re
from pathlib import Path
import subprocess
import sys
import unicodedata
from urllib.parse import unquote

def git(*args):
    return subprocess.check_output(["git", *args])

rules = {
    "home path": r"(?i)(?:/(?:users|home)/[^/\s]+|[a-z]:[\\/]users[\\/]|/var[/]folders/|/volumes[/][^/]+/)",
    "email": r"(?i)\b[\w.+%-]+@[a-z0-9-]+(?:\.[a-z0-9-]+)+\b",
    "private key": r"-----BEGIN (?:[A-Z0-9 ]+ )?PRIVATE KEY-----",
    "access token": r"\b(?:gh[pousr]_[A-Za-z0-9]{24,}|github_pat_[\w]{20,}|(?:AKIA|ASIA)[A-Z0-9]{16}|sk-[A-Za-z0-9_-]{18,}|xox[baprs]-[A-Za-z0-9-]{10,}|AIza[\w-]{30,})",
    "embedded credential": r"(?i)(?:https?|ssh)://[^/\s]+:[^/\s]+@|\b(?:api[_-]?key|access[_-]?token|client[_-]?secret|password)\s*[:=]\s*[\"'][^\"'\s]{6,}[\"']",
    "personal number": r"(?<![\w])(?:1[3-9]\d{9}|\d{17}[0-9Xx])(?![\w])",
    "private address": r"\b(?:10\.\d{1,3}|192\.168|172\.(?:1[6-9]|2\d|3[01]))\.\d{1,3}\.\d{1,3}\b",
    "invisible controls": r"[\u200b-\u200f\u202a-\u202e\u2066-\u2069]",
}
login = Path.home().name
if len(login) >= 5 and login.lower() not in {"runner", "admin", "guest", "build", "developer", "default"}:
    rules["local account"] = "(?i)"+re.escape(login)

allowed = re.compile(r"(?:[A-Za-z0-9_.-]+/)*[A-Za-z0-9_.-]+")
types = (".swift",".txt",".md",".sh",".py",".xml",".json",".sb",".yaml",".entitlements",".plist")
blocked = re.compile(r"(?i)(?:^|/)(?:\.env|\.git/|\.build/|dist/|\.DS_Store|\.ssh/|\.aws/|xcuserdata/|credentials\.|secrets?\.)")

def main():
    count = failures = 0
    for record in git("ls-files","--stage","-z").split(b"\0"):
        if not record:
            continue
        count += 1
        meta, path = record.split(b"\t",1)
        mode, oid, stage = meta.decode().split()
        name = path.decode("utf-8","replace")
        if (stage != "0" or mode not in ("100644","100755") or not allowed.fullmatch(name)
                or blocked.search(name) or not (name.endswith(types) or name.endswith("/bin/run")
                or name in ("LICENSE",".gitignore",".gitattributes"))):
            print(f"Entry {count}: unexpected path, type or mode")
            failures += 1
            continue
        raw = git("cat-file","blob",oid)
        try:
            text = raw.decode("utf-8")
        except UnicodeDecodeError:
            text = ""
        if not text or b"\0" in raw or len(raw)>1024*1024:
            print(f"Entry {count}: empty, binary or oversized blob")
            failures += 1
            continue
        decoded = unquote(unicodedata.normalize("NFKC", name+"\n"+text))
        for label, pattern in rules.items():
            hit = re.search(pattern,decoded)
            if hit:
                print(f"Entry {count}, line {decoded[:hit.start()].count(chr(10))}: {label}")
                failures += 1
    print(f"{count} entries checked, {failures} finding(s)")
    return 1 if failures or not count else 0

if __name__ == "__main__":
    sys.exit(main())
