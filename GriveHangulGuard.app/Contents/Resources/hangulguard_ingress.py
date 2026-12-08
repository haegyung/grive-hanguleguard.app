#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
hangulguard_ingress.py — Zero-Dependency macOS/Cross-Platform AI Ingress NFC Hygiene SDK & CLI.

Complements the native Swift daemon (`bin/nfc_watcher` / `GriveHangulGuard.app`) with an
embeddable Python Anti-Corruption Layer (ACL) for RAG pipelines, LLM gateways, MCP servers,
SQLite/Vector indices, and CI Train/Serve tokenizer parity gates.
"""

from __future__ import annotations

import argparse
import ctypes
import ctypes.util
from dataclasses import asdict, dataclass
import hashlib
import json
import os
import stat
import sys
import unicodedata
import uuid
import zipfile
from pathlib import Path
from typing import Callable, Iterable, Sequence

sys.dont_write_bytecode = True

F_GETPATH = 50
SF_DATALESS = 0x40000000
RENAME_EXCL = 0x00000004

# Apple QA1173 / UTF-8-MAC excluded ranges (preserves CJK Compatibility Ideographs e.g. U+F90A -> 金)
_QA1173_EXCLUDED_RANGES = (
    (0x2000, 0x2FFF),
    (0xF900, 0xFAFF),
    (0x2F800, 0x2FA1F),
)


def _is_qa1173_excluded(cp: int) -> bool:
    return any(lo <= cp <= hi for lo, hi in _QA1173_EXCLUDED_RANGES)


def strict_nfc(text: str, *, preserve_cjk_compat: bool = False) -> str:
    """
    Canonicalize text to UAX #15 Strict NFC (NEVER NFKC).
    - Preserves Hangul Compatibility Jamo ('ㅋㅋㅋ' U+314B, 'ㅎㅏㄴ'), math ('E=mc²'), circled ('①').
    - If preserve_cjk_compat=True, mirrors Apple UTF-8-MAC (QA1173) by keeping U+F900..U+FAFF etc. intact.
    """
    if not preserve_cjk_compat:
        return unicodedata.normalize("NFC", text)
    buf: list[str] = []
    chunk: list[str] = []
    for ch in text:
        if _is_qa1173_excluded(ord(ch)):
            if chunk:
                buf.append(unicodedata.normalize("NFC", "".join(chunk)))
                chunk.clear()
            buf.append(ch)
        else:
            chunk.append(ch)
    if chunk:
        buf.append(unicodedata.normalize("NFC", "".join(chunk)))
    return "".join(buf)


def canonical_sha256(text: str) -> str:
    """Compute SHA-256 over Strict-NFC UTF-8 bytes to prevent NFD/NFC duplicate deduplication keys."""
    return hashlib.sha256(strict_nfc(text).encode("utf-8")).hexdigest()


def count_conjoining_jamo(text: str) -> int:
    """Count Hangul Conjoining Jamo scalars (U+1100..U+11FF, U+A960..U+A97F, U+D7B0..U+D7FF)."""
    total = 0
    for ch in text:
        cp = ord(ch)
        if (0x1100 <= cp <= 0x11FF) or (0xA960 <= cp <= 0xA97F) or (0xD7B0 <= cp <= 0xD7FF):
            total += 1
    return total


def inspect_darwin_disk_path(path: str | os.PathLike[str]) -> str:
    """
    Return true on-disk VFS catalog path via Darwin fcntl(fd, F_GETPATH), bypassing APFS exists() illusion.
    Falls back cleanly to os.fspath(path) on non-Darwin platforms, permission boundaries, or virtual FUSE/SMB mounts.
    """
    raw = os.fspath(path)
    if sys.platform != "darwin":
        return raw
    import fcntl

    o_symlink = getattr(os, "O_SYMLINK", 0)
    try:
        fd = os.open(raw, os.O_RDONLY | o_symlink)
    except OSError:
        return raw
    try:
        # Darwin <sys/param.h> MAXPATHLEN == 1024 (CPython fcntl buffer ceiling)
        out = fcntl.fcntl(fd, F_GETPATH, b"\x00" * 1024)
        return out.split(b"\x00", 1)[0].decode("utf-8")
    except OSError:
        return raw
    finally:
        os.close(fd)


@dataclass(frozen=True)
class DualHandleEntry:
    canonical_nfc: str
    raw_os_path: str
    rel_canonical_nfc: str
    inode: int
    is_nfd_on_disk: bool
    sha256_canonical_path: str


def scan_dual_handle(root_dir: str | os.PathLike[str]) -> list[DualHandleEntry]:
    """
    Recursively scan directory using raw POSIX os.scandir() (immune to APFS exists() illusion),
    skipping cloud-evicted SF_DATALESS placeholders and symlinks.
    """
    root = os.fspath(root_dir).rstrip("/") or "/"
    entries: list[DualHandleEntry] = []
    stack = [root]
    exclude_dirs = {".git", "node_modules", ".venv", "venv", "__pycache__"}

    while stack:
        cur = stack.pop()
        with os.scandir(cur) as it:
            for item in it:
                if item.name in {".DS_Store"} or item.name.startswith(("._", ".__nfc_tmp_")):
                    continue
                st = item.stat(follow_symlinks=False)
                if getattr(st, "st_flags", 0) & SF_DATALESS:
                    continue
                if stat.S_ISLNK(st.st_mode):
                    continue
                if stat.S_ISDIR(st.st_mode):
                    if item.name not in exclude_dirs:
                        stack.append(item.path)
                    continue
                if not stat.S_ISREG(st.st_mode):
                    continue

                rel_raw = item.path[len(root) + 1 :] if item.path.startswith(root + "/") else item.name
                rel_nfc = strict_nfc(rel_raw)
                name_nfc = strict_nfc(item.name)
                entries.append(
                    DualHandleEntry(
                        canonical_nfc=name_nfc,
                        raw_os_path=item.path,
                        rel_canonical_nfc=rel_nfc,
                        inode=st.st_ino,
                        is_nfd_on_disk=(rel_raw.encode("utf-8") != rel_nfc.encode("utf-8")),
                        sha256_canonical_path=hashlib.sha256(rel_nfc.encode("utf-8")).hexdigest(),
                    )
                )
    entries.sort(key=lambda e: e.rel_canonical_nfc)
    return entries


def atomic_normalize_filename(path: str | os.PathLike[str]) -> tuple[bool, str]:
    """
    Atomically normalize an NFD filename on disk to Strict NFC without Foundation re-decomposition.
    Uses Darwin renamex_np(..., RENAME_EXCL) first, with 2-step temp swap fallback.
    Returns (changed, final_path).
    """
    raw_input = os.fspath(path)
    st = os.lstat(raw_input)
    if getattr(st, "st_flags", 0) & SF_DATALESS or stat.S_ISLNK(st.st_mode):
        return False, raw_input

    disk_path = inspect_darwin_disk_path(raw_input)
    parent, raw_name = os.path.split(disk_path)
    if parent and not os.access(parent, os.W_OK):
        return False, disk_path
    nfc_name = strict_nfc(raw_name)
    if raw_name.encode("utf-8") == nfc_name.encode("utf-8"):
        return False, disk_path

    target = os.path.join(parent, nfc_name)
    if sys.platform == "darwin":
        libc_path = ctypes.util.find_library("c")
        if libc_path:
            libc = ctypes.CDLL(libc_path, use_errno=True)
            rc = libc.renamex_np(disk_path.encode("utf-8"), target.encode("utf-8"), RENAME_EXCL)
            if rc == 0:
                return True, target
            err = ctypes.get_errno()
            if err == 17:  # EEXIST on distinct inode
                raise FileExistsError(f"Distinct inode collision for {target}")

    # Cross-filesystem 2-step crash-safe swap fallback
    tmp = os.path.join(parent, f".__nfc_tmp_{uuid.uuid4().hex[:8]}_{nfc_name}")
    os.rename(disk_path, tmp)
    try:
        os.rename(tmp, target)
    except Exception:
        os.rename(tmp, disk_path)
        raise
    return True, target


def write_clean_utf8_zip(source_dir: str | os.PathLike[str], output_zip: str | os.PathLike[str]) -> int:
    """
    Create a cross-OS/AI-safe ZIP archive from source_dir:
    - All archive entry paths are Strict NFC
    - PKWARE 0x0800 UTF-8 General Purpose Bit Flag set automatically for non-ASCII names
    - Strips .DS_Store, ._*, and __MACOSX junk
    """
    entries = scan_dual_handle(source_dir)
    with zipfile.ZipFile(output_zip, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        for item in entries:
            zf.write(item.raw_os_path, arcname=item.rel_canonical_nfc)
    return len(entries)


def verify_tokenizer_parity(
    encode_dev: Callable[[str], Sequence[int]],
    encode_serve: Callable[[str], Sequence[int]],
    probes: Iterable[str] = (
        "인공지능_데이터_정규화_보고서.pdf",
        "오늘 회의에서 인공지능 데이터 정규화 일정을 공유했습니다.",
        "초성 ㄱ, ㄴ, ㄷ / ㅋㅋㅋ / E = mc²",
    ),
    apply_ingress_nfc: bool = True,
) -> list[dict[str, object]]:
    """
    CI Fitness Gate for Train/Serve Tokenizer Skew (e.g., Python AutoTokenizer vs Rust/ONNX tokenizer.json).
    """
    mismatches: list[dict[str, object]] = []
    for text in probes:
        for form in ("NFC", "NFD"):
            raw = unicodedata.normalize(form, text)
            cooked = strict_nfc(raw) if apply_ingress_nfc else raw
            ids_dev = list(encode_dev(cooked))
            ids_serve = list(encode_serve(cooked))
            if ids_dev != ids_serve:
                mismatches.append(
                    {"probe": text, "input_form": form, "dev_len": len(ids_dev), "serve_len": len(ids_serve)}
                )
    return mismatches


def _cli() -> int:
    p = argparse.ArgumentParser(description="HangulGuard Python AI Ingress Hygiene CLI")
    sub = p.add_subparsers(dest="cmd", required=True)

    p_man = sub.add_parser("manifest", help="Emit Dual-Handle JSON manifest for directory")
    p_man.add_argument("dir")

    p_norm = sub.add_parser("nfc-stdin", help="Normalize stdin UTF-8 stream to Strict NFC on stdout")
    p_norm.add_argument("--preserve-cjk-compat", action="store_true")

    p_fix = sub.add_parser("fix", help="Atomically normalize NFD filenames/trees on disk to Strict NFC")
    p_fix.add_argument("paths", nargs="+")

    p_zip = sub.add_parser("zip", help="Create clean NFC + 0x0800 UTF-8 ZIP archive from directory")
    p_zip.add_argument("source_dir")
    p_zip.add_argument("output_zip")

    args = p.parse_args()
    if args.cmd == "manifest":
        items = [asdict(e) for e in scan_dual_handle(args.dir)]
        print(json.dumps({"entries": items, "total": len(items)}, ensure_ascii=False, indent=2))
        return 0
    if args.cmd == "nfc-stdin":
        data = sys.stdin.read()
        sys.stdout.write(strict_nfc(data, preserve_cjk_compat=args.preserve_cjk_compat))
        return 0
    if args.cmd == "fix":
        fixed = 0
        for raw_p in args.paths:
            if os.path.isdir(raw_p) and not os.path.islink(raw_p):
                for root, dirs, files in os.walk(raw_p, topdown=False):
                    for fn in files:
                        ch, _ = atomic_normalize_filename(os.path.join(root, fn))
                        fixed += int(ch)
                    for dn in dirs:
                        ch, _ = atomic_normalize_filename(os.path.join(root, dn))
                        fixed += int(ch)
            ch, _ = atomic_normalize_filename(raw_p)
            fixed += int(ch)
        print(json.dumps({"normalized_count": fixed}, ensure_ascii=False))
        return 0
    if args.cmd == "zip":
        cnt = write_clean_utf8_zip(args.source_dir, args.output_zip)
        print(json.dumps({"archived_files": cnt, "output_zip": args.output_zip}, ensure_ascii=False))
        return 0
    return 1


if __name__ == "__main__":
    raise SystemExit(_cli())
