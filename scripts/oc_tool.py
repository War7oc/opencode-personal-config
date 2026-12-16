#!/usr/bin/env python3
"""Utilidades internas de opencode-personal-config (manifiesto, backups, adopción)."""
from __future__ import annotations

import json
import os
import shutil
import sys
from datetime import datetime, timezone
from pathlib import Path

IGNORED_DIRS = {".git", "node_modules", ".cache", "__pycache__", ".venv", "venv"}
IGNORED_NAMES = {".DS_Store", "Thumbs.db"}
SECRET_FILE_NAMES = {"auth.json", "service.json", "known_hosts", "authorized_keys", "id_rsa", "id_ed25519"}
SECRET_SUFFIXES = (".pem", ".key", ".p12", ".pfx", ".kdbx", ".db", ".db-shm", ".db-wal", ".log", ".swp", ".swo")


def is_excluded_name(name: str) -> bool:
    if name in IGNORED_DIRS or name in IGNORED_NAMES:
        return True
    if name == ".env" or (name.startswith(".env.") and not name.endswith((".example", ".sample", ".template"))):
        return True
    if name in SECRET_FILE_NAMES:
        return True
    if any(name.endswith(sfx) for sfx in SECRET_SUFFIXES):
        return True
    if name.startswith("id_") and name.split(".")[0] in {"id_rsa", "id_ed25519", "id_ecdsa"}:
        return True
    return False


def iter_live_files(root: Path):
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = sorted(d for d in dirnames if not is_excluded_name(d))
        for filename in sorted(filenames):
            if is_excluded_name(filename):
                continue
            full = Path(dirpath) / filename
            if full.is_symlink() and not full.exists():
                continue
            if full.is_file():
                yield full


def rel_files(root: Path, *, filtered: bool = True):
    result: dict[str, Path] = {}
    for full in iter_live_files(root):
        rel = full.relative_to(root).as_posix()
        result[rel] = full
    return result


def cmd_mappings(repo: Path) -> int:
    manifest = json.loads((repo / "manifest.json").read_text(encoding="utf-8"))
    for item in manifest.get("mappings", []):
        print("\t".join([
            str(item["source"]),
            str(item["target"]),
            str(item["kind"]),
            "1" if item.get("required") else "0",
        ]))
    return 0


def cmd_same(a: Path, b: Path) -> int:
    if a.is_file() and b.is_file():
        try:
            return 0 if a.read_bytes() == b.read_bytes() else 1
        except OSError:
            return 1
    return 1


def cmd_dir_state(src: Path, live: Path) -> int:
    """Imprime conflictos/archivos nuevos y devuelve 0 si no hay conflictos."""
    src_files = rel_files(src) if src.exists() else {}
    live_files = rel_files(live) if live.exists() else {}
    conflicts: list[str] = []
    for rel, live_file in live_files.items():
        if rel in src_files:
            if src_files[rel].read_bytes() != live_file.read_bytes():
                conflicts.append(f"C\t{rel}")
        else:
            print(f"N\t{rel}")
    for rel in sorted(set(src_files) - set(live_files)):
        print(f"M\t{rel}")
    for line in conflicts:
        print(line)
    return 1 if conflicts else 0


def cmd_adopt_dir(live: Path, repo_src: Path) -> int:
    repo_src.mkdir(parents=True, exist_ok=True)
    live_files = rel_files(live)
    skipped: list[str] = []
    for dirpath, dirnames, filenames in os.walk(live):
        for name in list(dirnames) + list(filenames):
            if is_excluded_name(name):
                full = Path(dirpath) / name
                try:
                    skipped.append(full.relative_to(live).as_posix())
                except ValueError:
                    skipped.append(name)
        dirnames[:] = sorted(d for d in dirnames if not is_excluded_name(d))
    for rel, live_file in live_files.items():
        dest = repo_src / rel
        dest.parent.mkdir(parents=True, exist_ok=True)
        tmp = dest.with_name(dest.name + ".oc-tmp")
        shutil.copy2(live_file, tmp)
        os.replace(tmp, dest)
    for rel in skipped:
        print(f"SKIP\t{rel}")
    return 0


def cmd_backup(home: Path, backup_dir: Path, targets: list[str]) -> int:
    files_root = backup_dir / "files"
    files_root.mkdir(parents=True, exist_ok=True)
    os.chmod(backup_dir, 0o700)
    entries = []
    for raw in targets:
        target = Path(raw)
        if not target.exists() and not target.is_symlink():
            continue
        # Resolver symlinks para respaldar el contenido real.
        if target.is_symlink() and not target.exists():
            continue
        resolved = target.resolve()
        try:
            rel = target.relative_to(home).as_posix()
        except ValueError:
            rel = "external/" + target.name
        dest = files_root / rel
        dest.parent.mkdir(parents=True, exist_ok=True)
        if resolved.is_dir():
            if dest.exists():
                shutil.rmtree(dest)
            shutil.copytree(
                resolved,
                dest,
                symlinks=False,
                ignore=shutil.ignore_patterns(".git", ".cache", "__pycache__"),
            )
            entries.append({"path": rel, "type": "dir"})
        elif resolved.is_file():
            shutil.copy2(resolved, dest)
            entries.append({"path": rel, "type": "file"})
    if not entries:
        shutil.rmtree(backup_dir, ignore_errors=True)
        return 1
    metadata = {
        "created": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "home": str(home),
        "entries": entries,
    }
    (backup_dir / "metadata.json").write_text(json.dumps(metadata, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    return 0


def cmd_restore(home: Path, backup_dir: Path) -> int:
    files_root = backup_dir / "files"
    meta_path = backup_dir / "metadata.json"
    if not meta_path.is_file() or not files_root.is_dir():
        print(f"Backup inválido: {backup_dir}", file=sys.stderr)
        return 1
    meta = json.loads(meta_path.read_text(encoding="utf-8"))
    restored = 0
    for entry in meta.get("entries", []):
        rel = entry["path"]
        if rel.startswith("external/"):
            print(f"AVISO: entrada externa a HOME omitida en restauración automática: {rel}", file=sys.stderr)
            continue
        src = files_root / rel
        dest = home / rel
        if not src.exists():
            continue
        if dest.is_symlink() or dest.is_file():
            dest.unlink()
        elif dest.is_dir():
            shutil.rmtree(dest)
        dest.parent.mkdir(parents=True, exist_ok=True)
        if src.is_dir():
            shutil.copytree(src, dest, symlinks=False)
        else:
            shutil.copy2(src, dest)
        restored += 1
    print(f"Entradas restauradas: {restored}")
    return 0 if restored else 1


def cmd_prune(backup_root: Path, keep: int) -> int:
    if not backup_root.is_dir() or keep < 0:
        return 0
    dirs = sorted([p for p in backup_root.iterdir() if p.is_dir()], key=lambda p: p.name)
    for old in dirs[: max(0, len(dirs) - keep)]:
        shutil.rmtree(old, ignore_errors=True)
    return 0


def main() -> int:
    if len(sys.argv) < 2:
        print(__doc__, file=sys.stderr)
        return 2
    cmd = sys.argv[1]
    try:
        if cmd == "mappings":
            return cmd_mappings(Path(sys.argv[2]))
        if cmd == "same":
            return cmd_same(Path(sys.argv[2]), Path(sys.argv[3]))
        if cmd == "dir-state":
            return cmd_dir_state(Path(sys.argv[2]), Path(sys.argv[3]))
        if cmd == "adopt-dir":
            return cmd_adopt_dir(Path(sys.argv[2]), Path(sys.argv[3]))
        if cmd == "backup":
            home, backup_dir = Path(sys.argv[2]), Path(sys.argv[3])
            return cmd_backup(home, backup_dir, sys.argv[4:])
        if cmd == "restore":
            return cmd_restore(Path(sys.argv[2]), Path(sys.argv[3]))
        if cmd == "prune":
            return cmd_prune(Path(sys.argv[2]), int(sys.argv[3]))
    except Exception as exc:  # noqa: BLE001
        print(f"oc_tool: {exc}", file=sys.stderr)
        return 2
    print(f"Comando desconocido: {cmd}", file=sys.stderr)
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
