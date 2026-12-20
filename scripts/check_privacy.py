"""Offline privacy checks. Print categories and locations, never matched text."""
import argparse
import os
from pathlib import Path
import re
import subprocess
import sys
from urllib.parse import unquote

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_TERMS = Path.home() / "Library/Application Support/Narwal Status/privacy-terms.txt"
RULES = {
    "personal path": r"(?i)/(?:users|home|volumes|private/var/folders)/+[^/\s]+",
    "private host": r"(?i)\b[\w-]+\.(?:local|lan|internal|ts\.net|home\.arpa)\b",
    "private address": (r"(?<![\d.])(?:10\.\d{1,3}|192\.168|172\.(?:1[6-9]|2\d|3[01])|100\.(?:6[4-9]|[78]\d|9\d|1[01]\d|12[0-7]))"
                        r"(?:\.\d{1,3}){2}(?![\d.])"),
    "private key": r"-----BEGIN (?:RSA |EC |OPENSSH |ENCRYPTED |DSA )?PRIVATE KEY-----",
    "credential": (r"(?i)(?:https?://[^/\s:]+:[^/@\s]+@|(?:bearer|basic)\s+[a-z0-9+_.=-]{12,}"
                   r"|gh[pousr]_[a-z0-9]{25,}|github_pat_[a-z0-9_]{35,}|tskey-[\w-]{20,}"
                   r"|sk-[a-z0-9_-]{28,}|eyJ[\w-]{12,}\.[\w-]{10,}\.[\w-]{8,}|(?:AKIA|ASIA)[A-Z0-9]{16})"),
    "private service": r"(?i)(?:\blocal\.(?!narwal-status\.(?:remote|reader|live)\b)[a-z][\w-]*\.[\w.-]+|\bbase_sha256\s*=)",
    "unexpected service route": (r"(?i)/(?!(?:narwal|example|app|consumables-management-app-server|"
                                  r"user-authentication-server)/)[a-z0-9_.-]+/v\d+/"),
    "hardware address": r"(?i)(?<!\w)(?:[0-9a-f]{2}:){5}[0-9a-f]{2}(?!\w)",
    "non-synthetic timestamp": r"\b(?!(?:1970|2000)-01-01T)\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d",
    "inline secret": r"""(?i)\b(?:api[_-]?key|password|token|client[_-]?secret)['"]?\s*[:=]\s*['"][\w./+=-]{17,}['"]""",
}
EMAIL = re.compile(r"(?i)[\w.+-]+@([\w.-]+\.[a-z]{2,})")
SAMPLE_DOMAINS = {".example", ".invalid", ".test", "example.com", "example.org", "example.net"}
PRIVATE_FILES = re.compile(r"(?i)(?:^|/)(?:\.env(?:\..*)?|privacy-terms\.txt|id_(?:rsa|ed25519)|"
                           r".*\.(?:p12|key|pem|pfx|bundle|log|sqlite3?))$")


def terms_from(path):
    return tuple(line.strip().casefold() for line in path.read_text(encoding="utf-8").splitlines()
                 if line.strip() and not line.lstrip().startswith("#"))


def findings(text, terms=()):
    normalized = unquote(text).replace("\\", "/")
    for label, pattern in RULES.items():
        if re.search(pattern, normalized):
            yield label
    for domain in EMAIL.findall(normalized.casefold()):
        if not any(domain == item or domain.endswith("." + item.lstrip(".")) for item in SAMPLE_DOMAINS):
            yield "email"
            break
    if any(term in normalized.casefold() for term in terms):
        yield "local exclusion"


def inspect(name, data, terms=(), *, binary=False):
    if PRIVATE_FILES.search(name) or not name.isprintable() or list(findings(name, terms)):
        yield "redacted filename: private path or file"
        return
    if not binary and b"\0" in data:
        yield f"{name}: unexpected binary"
        return
    for n, line in enumerate(data.decode("utf-8", errors="replace").splitlines(), 1):
        for label in findings(line, terms):
            yield f"{name}:{n}: {label}"


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT, stderr=subprocess.PIPE)


def entries(data):
    return (os.fsdecode(entry) for entry in data.split(b"\0") if entry)


def worktree():
    if (ROOT / ".git").exists():
        paths = entries(git("ls-files", "--cached", "--others", "--exclude-standard", "-z"))
    else:  # Extracted source archive.
        paths = (str(p.relative_to(ROOT)) for p in ROOT.rglob("*")
                 if not {".build", "bin", "__pycache__"}.intersection(p.relative_to(ROOT).parts))
    for name in paths:
        p = ROOT / name
        if p.is_symlink() or not p.resolve().is_relative_to(ROOT):
            yield name, b"\0"  # Do not follow a link to local data.
        elif p.is_file():
            yield name, p.read_bytes()


def snapshots(revision=None):
    # Use Git objects, not worktree files, so deleted content and staged-only changes are covered.
    commits = [None]
    if revision is not None:
        tip = git("rev-parse", "--verify", "--end-of-options", revision + "^{commit}").strip().decode()
        if git("rev-parse", "--is-shallow-repository").strip() != b"false":
            raise ValueError("incomplete history")
        commits = git("rev-list", tip).decode().splitlines()
    seen = set()
    for commit in commits:
        if commit:
            yield "commit " + commit[:10], git("cat-file", "commit", commit)
            records = git("ls-tree", "-rz", commit)
        else:
            records = git("ls-files", "--stage", "-z")
        for record in entries(records):
            meta, path = record.split("\t", 1)
            mode, second, third = meta.split()
            if not commit and third != "0":
                raise ValueError("unmerged index")
            oid = third if commit else second
            if (path, oid, mode) in seen:
                continue
            seen.add((path, oid, mode))
            yield path, git("cat-file", "blob", oid) if mode.startswith("100") else b"\0"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--staged", action="store_true", help="scan the entire Git index")
    source.add_argument("--history", metavar="REV", help="scan every reachable commit, including metadata")
    source.add_argument("--artifacts", type=Path, nargs="+", help="scan individual build outputs for strings")
    parser.add_argument("--terms-file", type=Path, help="local exclusions, one literal per line")
    args = parser.parse_args()
    path = args.terms_file or DEFAULT_TERMS
    terms = terms_from(path) if args.terms_file or path.exists() else ()
    if args.artifacts:
        items = (("artifact " + str(i), p.read_bytes()) for i, p in enumerate(args.artifacts, 1))
    elif args.staged or args.history is not None:
        items = snapshots(args.history)
    else:
        items = worktree()
    count = errors = 0
    for name, data in items:
        count += 1
        for error in inspect(name, data, terms, binary=bool(args.artifacts)):
            errors += 1
            print(error, file=sys.stderr)
    print(f"Checked {count} entries. Findings: {errors}.")
    return int(errors != 0 or count == 0)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, subprocess.CalledProcessError):
        sys.exit("Privacy check incomplete. Check source and file permissions.")
