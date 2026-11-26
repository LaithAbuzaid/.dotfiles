#!/usr/bin/env python3
"""Incremental, mtime+size-keyed 16:9 JPEG thumbnail cache for Rofi wallpaper picker."""

from __future__ import annotations

import argparse
import concurrent.futures
import hashlib
import json
import os
import sys
import tempfile
import time
from pathlib import Path
from typing import Any

VALID_EXTS = {".jpg", ".jpeg", ".png", ".webp"}
THUMB_SIZE = (360, 202)
JPEG_QUALITY = 85

HOME = Path.home()
CACHE_HOME = Path(os.environ.get("XDG_CACHE_HOME") or (HOME / ".cache"))
DEFAULT_ROOT = HOME / "Desktop/Wallpaper"
DEFAULT_CACHE_DIR = CACHE_HOME / "hypr-thumbs"


def atomic_write_json(dest: Path, data: Any) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=f".{dest.name}.", suffix=".tmp", dir=str(dest.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(data, fh, separators=(",", ":"), ensure_ascii=False)
        os.chmod(tmp_name, 0o644)
        os.replace(tmp_name, dest)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def load_index(index_path: Path) -> dict[str, dict[str, Any]]:
    if not index_path.is_file():
        return {}
    try:
        data = json.loads(index_path.read_text(encoding="utf-8"))
        entries = data.get("entries") if isinstance(data, dict) else None
        return entries if isinstance(entries, dict) else {}
    except Exception:
        return {}


def collect_images(root: Path, scope: str) -> list[tuple[str, str, Path]]:
    """Return list of (group, label, path) without mutating root."""
    if not root.is_dir():
        return []
    items: list[tuple[str, str, Path]] = []
    if scope != "all":
        tdir = root / scope
        if tdir.is_dir():
            files = sorted(
                (p for p in tdir.iterdir() if p.is_file() and p.suffix.lower() in VALID_EXTS),
                key=lambda x: x.name.lower(),
            )
            for p in files:
                items.append((scope, p.name, p))
        return items

    subdirs = sorted(
        (d for d in root.iterdir() if d.is_dir()),
        key=lambda x: x.name.lower(),
    )
    for sub in subdirs:
        files = sorted(
            (p for p in sub.iterdir() if p.is_file() and p.suffix.lower() in VALID_EXTS),
            key=lambda x: x.name.lower(),
        )
        for p in files:
            items.append((sub.name, f"[{sub.name}] {p.name}", p))
    return items


def build_thumb(src: Path, dest: Path) -> Path:
    from PIL import Image, ImageOps  # lazy import so warm checks skip Pillow import overhead

    fd, tmp_name = tempfile.mkstemp(prefix=f".{dest.stem}.", suffix=".tmp", dir=str(dest.parent))
    os.close(fd)
    tmp_path = Path(tmp_name)
    try:
        with Image.open(src) as raw_im:
            im = ImageOps.exif_transpose(raw_im)
            has_alpha = im.mode in ("RGBA", "LA") or (im.mode == "P" and "transparency" in im.info)
            if has_alpha:
                rgba = im.convert("RGBA")
                bg = Image.new("RGB", rgba.size, (0, 0, 0))
                bg.paste(rgba, mask=rgba.getchannel("A"))
                rgb = bg
            elif im.mode != "RGB":
                rgb = im.convert("RGB")
            else:
                rgb = im
            fitted = ImageOps.fit(rgb, THUMB_SIZE, method=Image.Resampling.LANCZOS)
            fitted.save(
                tmp_path,
                format="JPEG",
                quality=JPEG_QUALITY,
                optimize=True,
                progressive=False,
            )
        os.chmod(tmp_path, 0o644)
        os.replace(tmp_path, dest)
        return dest
    except Exception:
        try:
            tmp_path.unlink()
        except OSError:
            pass
        raise


def sync_cache(root: Path, cache_dir: Path, scope: str) -> dict[str, Any]:
    t0 = time.monotonic()
    cache_dir.mkdir(parents=True, exist_ok=True)
    index_path = cache_dir / "index.json"
    entries = load_index(index_path)
    items = collect_images(root, scope)

    resolved_records: list[tuple[str, str, str, int, int, Path, Path]] = []
    todo: list[tuple[str, Path, Path, int, int]] = []
    valid_keys_for_prune: set[str] = set()
    active_paths_for_prune: set[str] = set()

    for group, label, raw_path in items:
        try:
            resolved = str(raw_path.resolve())
            st = raw_path.stat()
        except OSError:
            continue
        size = int(st.st_size)
        mtime_ns = int(st.st_mtime_ns)
        cached = entries.get(resolved)
        if (
            isinstance(cached, dict)
            and cached.get("size") == size
            and cached.get("mtime_ns") == mtime_ns
            and isinstance(cached.get("thumb"), str)
        ):
            thumb_name = cached["thumb"]
        else:
            digest = hashlib.sha1(f"{resolved}:{size}:{mtime_ns}".encode("utf-8")).hexdigest()
            thumb_name = f"{digest}.jpg"

        thumb_path = cache_dir / thumb_name
        resolved_records.append((group, label, resolved, size, mtime_ns, raw_path, thumb_path))
        if scope == "all":
            valid_keys_for_prune.add(thumb_name)
            active_paths_for_prune.add(resolved)

        if not (
            isinstance(cached, dict)
            and cached.get("size") == size
            and cached.get("mtime_ns") == mtime_ns
            and cached.get("thumb") == thumb_name
            and thumb_path.is_file()
        ):
            if thumb_path.is_file():
                entries[resolved] = {"size": size, "mtime_ns": mtime_ns, "thumb": thumb_name}
                index_dirty = True
            else:
                todo.append((resolved, raw_path, thumb_path, size, mtime_ns))

    index_dirty = any(
        (not isinstance(entries.get(rec[2]), dict))
        or entries[rec[2]].get("size") != rec[3]
        or entries[rec[2]].get("mtime_ns") != rec[4]
        or entries[rec[2]].get("thumb") != rec[6].name
        for rec in resolved_records
    )

    generated = 0
    if todo:
        workers = min(8, os.cpu_count() or 4)
        with concurrent.futures.ThreadPoolExecutor(max_workers=workers) as pool:
            fut_map = {
                pool.submit(build_thumb, raw_p, thumb_p): (res_p, thumb_p.name, sz, mt)
                for res_p, raw_p, thumb_p, sz, mt in todo
            }
            for fut in concurrent.futures.as_completed(fut_map):
                res_p, thumb_name, sz, mt = fut_map[fut]
                try:
                    fut.result()
                    entries[res_p] = {"size": sz, "mtime_ns": mt, "thumb": thumb_name}
                    generated += 1
                    index_dirty = True
                except Exception:
                    pass

    pruned = 0
    if scope == "all":
        stale_keys = [k for k in entries if k not in active_paths_for_prune]
        for k in stale_keys:
            entries.pop(k, None)
            index_dirty = True

        try:
            for existing in cache_dir.iterdir():
                if existing.is_file() and existing.suffix.lower() in {".jpg", ".jpeg", ".png"}:
                    if existing.name not in valid_keys_for_prune:
                        try:
                            existing.unlink()
                            pruned += 1
                        except OSError:
                            pass
        except OSError:
            pass

    if index_dirty:
        atomic_write_json(index_path, {"version": 1, "entries": entries})

    out_items = [
        {
            "group": group,
            "label": label,
            "path": resolved,
            "thumb": str(thumb_path if thumb_path.is_file() else raw_path),
        }
        for group, label, resolved, _sz, _mt, raw_path, thumb_path in resolved_records
    ]

    elapsed_ms = round((time.monotonic() - t0) * 1000.0, 2)
    return {
        "scope": scope,
        "cache_dir": str(cache_dir),
        "total": len(out_items),
        "generated": generated,
        "pruned": pruned,
        "elapsed_ms": elapsed_ms,
        "items": out_items,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="Pre-cache 16:9 JPEG wallpaper thumbnails.")
    parser.add_argument("--warm", action="store_true", help="Warm full thumbnail cache and prune stale entries")
    parser.add_argument("--scope", default="all", help="Theme folder ID or 'all'")
    parser.add_argument("--root", default=str(DEFAULT_ROOT), help="Wallpaper root directory")
    parser.add_argument("--cache-dir", default=str(DEFAULT_CACHE_DIR), help="Thumbnail cache directory")
    parser.add_argument("--json", action="store_true", help="Emit JSON result to stdout")
    args = parser.parse_args()

    scope = "all" if args.warm else args.scope
    result = sync_cache(Path(args.root).expanduser(), Path(args.cache_dir).expanduser(), scope)

    if args.json:
        print(json.dumps(result, ensure_ascii=False))
    else:
        print(
            f"hypr-thumbs: scope={result['scope']} total={result['total']} "
            f"generated={result['generated']} pruned={result['pruned']} "
            f"in {result['elapsed_ms']} ms ({result['cache_dir']})"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
