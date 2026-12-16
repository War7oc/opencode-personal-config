#!/usr/bin/env python3
"""Escáner de secretos e información sensible para opencode-personal-config.

Uso:
  secret_scan.py --staged            # contenido staged en el índice de Git
  secret_scan.py --worktree-changes  # tracked modificados + untracked no ignorados
  secret_scan.py --repo DIR --staged

Sale con 0 si no encuentra problemas, 1 si bloquea el commit y 2 ante error de uso.
Nunca imprime los valores detectados.
"""
from __future__ import annotations

import argparse
import re
import subprocess
import sys
from pathlib import Path

ALLOWED_EXAMPLE_SUFFIXES = (".example", ".sample", ".template")

BLOCKED_BASENAMES = {
    ".env",
    "auth.json",
    "service.json",
    "credentials.json",
    "known_hosts",
    "authorized_keys",
    "id_rsa",
    "id_ed25519",
    "prompt-history.jsonl",
}
BLOCKED_SUFFIXES = (
    ".pem",
    ".key",
    ".p12",
    ".pfx",
    ".kdbx",
    ".db",
    ".db-shm",
    ".db-wal",
    ".sqlite",
    ".sqlite3",
    ".log",
    ".swp",
    ".swo",
)
BLOCKED_PATH_PARTS = (
    "/node_modules/",
    "/.git/",
    "/.cache/",
    "/.ssh/",
    "/.local/share/opencode/",
    "/.local/state/opencode/",
)
BLOCKED_PATH_PATTERNS = (
    re.compile(r"^\.env(\..+)?$"),
    re.compile(r"^id_(rsa|ed25519|ecdsa)(\..+)?$"),
)

CONTENT_RULES: list[tuple[str, re.Pattern[str]]] = [
    ("clave privada PEM", re.compile(r"-----BEGIN (?:[A-Z0-9 ]+ )?PRIVATE KEY-----")),
    ("token de GitHub", re.compile(r"\b(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})\b")),
    ("token de OpenRouter/OpenAI/Anthropic", re.compile(r"\bsk-(?:or-v1-|ant-|proj-)?[A-Za-z0-9_-]{20,}\b")),
    ("token de AWS", re.compile(r"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b")),
    ("token de Slack", re.compile(r"\bxox[baprs]-[A-Za-z0-9-]{10,}\b")),
    ("token de Google", re.compile(r"\bAIza[0-9A-Za-z_-]{30,}\b")),
    ("token de Stripe", re.compile(r"\bsk_live_[0-9A-Za-z]{16,}\b")),
    ("token de npm", re.compile(r"\bnpm_[A-Za-z0-9]{30,}\b")),
    ("token de Telegram", re.compile(r"\b\d{8,10}:[A-Za-z0-9_-]{30,}\b")),
    ("Bearer token", re.compile(r"(?i)\bBearer\s+(?!\{env:)(?!<)[A-Za-z0-9._~+/-]{20,}")),
]

GENERIC_ASSIGNMENT = re.compile(
    r"""(?ix)
    ["']?
    (api[_-]?key|secret(?:[_-]?key)?|token|password|passwd|authorization|
     credentials?|access[_-]?key|private[_-]?key|client[_-]?secret)
    ["']?\s*[:=]\s*["']([^"'\n]{4,})["']
    """
)

MACHINE_PATH_PATTERNS = (
    re.compile(r"(?<![A-Za-z0-9._-])/" + "root/"),
    re.compile(r"(?<![A-Za-z0-9._-])/home/(?!(?:user|usuario|username|youruser|example|me|tu_usuario)(?:/|$))[A-Za-z0-9._-]+/"),
    re.compile(r"(?i)\b[A-Z]:\\Users\\(?!(?:user|usuario|username|youruser|example|me)(?:\\|$))[^\\\s\"']+\\"),
)

PLACEHOLDER_TOKENS = (
    "replace",
    "example",
    "placeholder",
    "redacted",
    "changeme",
    "change-me",
    "change_me",
    "your-",
    "your_",
    "generated-locally",
    "todo",
    "xxx",
    "***",
    "<",
    ">",
    "${",
    "{env:",
    "{file:",
    "tu_",
    "dummy",
    "fake_",
)

DOC_PATH_PREFIXES = ("docs/", "templates/", "tests/")
DOC_BASENAMES = {"readme.md", "agents.md"}


def is_placeholder(value: str) -> bool:
    value = value.strip()
    if len(value) < 8:
        return True
    low = value.lower()
    if low in {"", "null", "none", "true", "false"}:
        return True
    return any(token in low for token in PLACEHOLDER_TOKENS)


def path_problem(path: str) -> str | None:
    norm = path.replace("\\", "/")
    low = norm.lower()
    base = low.rsplit("/", 1)[-1]
    if low.endswith(ALLOWED_EXAMPLE_SUFFIXES):
        return None
    if base in BLOCKED_BASENAMES:
        return f"archivo sensible bloqueado por nombre ({basename_for_msg(path)})"
    if any(base.endswith(sfx) for sfx in BLOCKED_SUFFIXES):
        return f"extensión sensible bloqueada ({basename_for_msg(path)})"
    if any(pat.search(base) for pat in BLOCKED_PATH_PATTERNS):
        return f"nombre de archivo sensible bloqueado ({basename_for_msg(path)})"
    padded = "/" + low.lstrip("/")
    for part in BLOCKED_PATH_PARTS:
        if part in padded:
            return f"ruta excluida/sensible bloqueada ({part.strip('/')})"
    return None


def basename_for_msg(path: str) -> str:
    # No exponer rutas absolutas de la máquina en la salida.
    return path.replace("\\", "/").rsplit("/", 1)[-1]


def scan_content(path: str, text: str) -> list[tuple[int, str]]:
    findings: list[tuple[int, str]] = []
    norm = path.replace("\\", "/")
    low = norm.lower()
    is_template_or_doc = low.startswith(DOC_PATH_PREFIXES) or low.rsplit("/", 1)[-1] in DOC_BASENAMES

    for lineno, line in enumerate(text.splitlines(), 1):
        if "\x00" in line:
            findings.append((lineno, "archivo binario no permitido en configuración"))
            return findings
        for label, rx in CONTENT_RULES:
            if rx.search(line):
                findings.append((lineno, f"posible {label}"))
        for match in GENERIC_ASSIGNMENT.finditer(line):
            value = match.group(2)
            if not is_placeholder(value):
                findings.append((lineno, f"posible credencial en asignación ({match.group(1).lower()})"))
        # URLs con usuario:password embebidos
        for m in re.finditer(r"https?://[^/\s:@]+:([^/\s@]+)@", line):
            if not is_placeholder(m.group(1)):
                findings.append((lineno, "URL con credenciales embebidas"))
        if not is_template_or_doc:
            for rx in MACHINE_PATH_PATTERNS:
                if rx.search(line):
                    findings.append((lineno, "ruta específica de la máquina/usuario"))
                    break
    return findings


def git(repo: Path, *args: str, binary: bool = False) -> subprocess.CompletedProcess:
    return subprocess.run(
        ["git", "-C", str(repo), *args],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=not binary,
        check=False,
    )


def split_z(data: bytes) -> list[str]:
    return [p.decode("utf-8", "replace") for p in data.split(b"\0") if p]


def staged_paths(repo: Path) -> list[str]:
    res = git(repo, "diff", "--cached", "--name-only", "-z", "--diff-filter=ACMR", binary=True)
    if res.returncode != 0:
        raise RuntimeError(res.stderr.decode("utf-8", "replace").strip())
    return split_z(res.stdout)


def worktree_paths(repo: Path) -> list[str]:
    paths: set[str] = set()
    for args in (
        ("diff", "--name-only", "-z", "--diff-filter=ACMR"),
        ("diff", "--cached", "--name-only", "-z", "--diff-filter=ACMR"),
        ("ls-files", "--others", "--exclude-standard", "-z"),
    ):
        res = git(repo, *args, binary=True)
        if res.returncode != 0:
            raise RuntimeError(res.stderr.decode("utf-8", "replace").strip())
        paths.update(split_z(res.stdout))
    return sorted(paths)


def staged_content(repo: Path, path: str) -> str:
    res = git(repo, "show", f":{path}", binary=True)
    if res.returncode != 0:
        return ""
    return res.stdout.decode("utf-8", "replace")


def worktree_content(repo: Path, path: str) -> str:
    file_path = repo / path
    if not file_path.is_file():
        return ""
    try:
        return file_path.read_bytes().decode("utf-8", "replace")
    except OSError:
        return ""


def run_scan(repo: Path, paths: list[str], staged: bool) -> int:
    count = 0
    for path in paths:
        reason = path_problem(path)
        if reason:
            print(f"BLOQUEADO {path}: {reason}", file=sys.stderr)
            count += 1
            continue
        content = staged_content(repo, path) if staged else worktree_content(repo, path)
        if not content:
            continue
        for lineno, msg in scan_content(path, content):
            print(f"BLOQUEADO {path}:{lineno}: {msg}", file=sys.stderr)
            count += 1
    if count:
        print(
            f"\nEscaneo de secretos: {count} hallazgo(s). Commit/push abortado. "
            "Quitá el secreto del archivo o agregalo a .gitignore/.git/info/exclude y reintentá.",
            file=sys.stderr,
        )
        return 1
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Escáner de secretos de opencode-personal-config")
    parser.add_argument("--repo", default=None, help="Ruta del repositorio (por defecto, dos niveles arriba del script)")
    parser.add_argument("--staged", action="store_true", help="Escanear contenido staged")
    parser.add_argument("--tracked", action="store_true", help="Escanear todo el contenido versionado en el índice")
    parser.add_argument("--worktree-changes", action="store_true", help="Escanear cambios locales y archivos nuevos no ignorados")
    parser.add_argument("--paths", nargs="*", default=None, help="Escanear rutas relativas al repo (para pruebas)")
    args = parser.parse_args()

    repo = Path(args.repo).resolve() if args.repo else Path(__file__).resolve().parent.parent
    try:
        if args.paths is not None:
            return run_scan(repo, args.paths, staged=False)
        if args.staged:
            return run_scan(repo, staged_paths(repo), staged=True)
        if args.tracked:
            res = git(repo, "ls-files", "-z", binary=True)
            if res.returncode != 0:
                raise RuntimeError(res.stderr.decode("utf-8", "replace").strip())
            return run_scan(repo, split_z(res.stdout), staged=True)
        if args.worktree_changes:
            return run_scan(repo, worktree_paths(repo), staged=False)
        parser.print_help(sys.stderr)
        return 2
    except Exception as exc:  # noqa: BLE001
        print(f"Error del escáner de secretos: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
