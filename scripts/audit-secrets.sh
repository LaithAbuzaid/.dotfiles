#!/usr/bin/env bash
# Audits ~/dotfiles for accidental secrets, forbidden runtime/backup files,
# and hardcoded /home/oj user paths before committing or pushing.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

python3 - "$REPO_DIR" <<'PY'
import fnmatch
import os
import re
import sys

repo_dir = sys.argv[1]
failures = []

secret_patterns = [
    ("GitHub classic PAT", re.compile(r"ghp_[A-Za-z0-9]{20,}")),
    ("GitHub OAuth token", re.compile(r"gho_[A-Za-z0-9]{20,}")),
    ("GitHub fine-grained PAT", re.compile(r"github_pat_[A-Za-z0-9_]{20,}")),
    ("OpenAI/Stripe secret key", re.compile(r"\bsk-(?:proj-|live-|test-)?[A-Za-z0-9_-]{20,}")),
    ("AWS Access Key ID", re.compile(r"\bAKIA[0-9A-Z]{16}\b")),
    ("Private Key block", re.compile(r"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----")),
    ("API key assignment", re.compile(r"(?i)\b(?:api_key|apikey|client_secret|access_token)\b\s*[:=]\s*['\"]?[A-Za-z0-9._-]{8,}")),
    ("Bearer token", re.compile(r"(?i)\bbearer\s+[A-Za-z0-9._-]{16,}")),
    ("Password assignment", re.compile(r"(?i)\bpassword\b\s*[:=]\s*['\"]?(?!None\b)(?!['\"]?\s*$)\S+")),
]

benign_password_files = {
    "system/usr/share/sddm/themes/sddm-astronaut-theme/Themes/noir_crimson.conf",
    "config/hypr/hyprlock.conf",
    "scripts/audit-secrets.sh",
}

forbidden_name_globs = [
    "*.sqlite",
    "*.sqlite-*",
    "*.db",
    "cookies*",
    "logins.json",
    "key4.db",
    "places.sqlite",
    "id_rsa*",
    "id_ed25519*",
    "*.pem",
    "*.key",
    "*.bak",
    "*.bak.*",
    "*~",
    ".env",
    ".env.*",
]

forbidden_dirs = {"__pycache__", ".config-backup-*", ".dotfiles-backup-*"}

for root, dirs, files in os.walk(repo_dir):
    # Skip .git metadata and Rust target build directories
    if ".git" in dirs:
        dirs.remove(".git")
    if "target" in dirs:
        dirs.remove("target")

    rel_root = os.path.relpath(root, repo_dir)
    for d in list(dirs):
        for pat in forbidden_dirs:
            if fnmatch.fnmatch(d, pat):
                rel = os.path.normpath(os.path.join(rel_root, d))
                failures.append(f"Forbidden directory: {rel}")

    for fname in files:
        fpath = os.path.join(root, fname)
        rel = os.path.normpath(os.path.join(rel_root, fname))

        for pat in forbidden_name_globs:
            if fnmatch.fnmatch(fname, pat):
                failures.append(f"Forbidden file: {rel} (matched {pat})")

        # Skip binary files for text pattern scans
        try:
            with open(fpath, "rb") as bf:
                chunk = bf.read(8192)
                if b"\x00" in chunk:
                    continue
            with open(fpath, encoding="utf-8", errors="replace") as tf:
                lines = tf.readlines()
        except OSError as exc:
            failures.append(f"Unreadable file {rel}: {exc}")
            continue

        top_dir = rel.split(os.sep, 1)[0]
        for lineno, line in enumerate(lines, start=1):
            if top_dir in {"config", "local", "system", "hosts"} and "/home/oj" in line:
                failures.append(f"Hardcoded /home/oj in {rel}:{lineno}: {line.strip()}")

            if rel == "scripts/audit-secrets.sh":
                continue

            for label, regex in secret_patterns:
                if label == "Password assignment" and rel in benign_password_files:
                    continue
                if regex.search(line):
                    failures.append(f"Potential secret ({label}) in {rel}:{lineno}")

if failures:
    print("AUDIT FAILED:")
    for item in failures:
        print(f"  - {item}")
    sys.exit(1)

print("AUDIT PASSED: 0 secrets, 0 forbidden files, 0 hardcoded /home/oj paths.")
PY
