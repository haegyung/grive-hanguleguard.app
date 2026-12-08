#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Live daemon + POSIX readdir() smoke verification (immune to APFS exists() illusion)."""

import os
import sys
import time
import subprocess
import tempfile
import unicodedata
from pathlib import Path

sys.dont_write_bytecode = True


def main() -> int:
    repo = Path(__file__).resolve().parent.parent
    binary = repo / "bin" / "nfc_watcher"

    desktop = Path.home() / "Desktop"
    nfc_name = unicodedata.normalize("NFC", "테스트_메이크_검증.txt")
    nfd_name = unicodedata.normalize("NFD", "테스트_메이크_검증.txt")
    tfile = desktop / nfd_name
    try:
        tfile.write_text("test", encoding="utf-8")
        converted = False
        for _ in range(25):
            time.sleep(0.1)
            raw_entries = os.listdir(desktop)
            if nfc_name in raw_entries and nfd_name not in raw_entries:
                converted = True
                break
        assert converted, (
            "APFS raw os.listdir() is still NFD (daemon inactive or Full Disk Access missing?)"
        )
        print("  ✔ 실시간 FSEvents 데몬 POSIX readdir() 자동 수복 통과")
    finally:
        for cand in (desktop / nfc_name, desktop / nfd_name):
            if cand.exists():
                cand.unlink(missing_ok=True)

    with tempfile.TemporaryDirectory(prefix="hangul_make_test_") as td:
        tdir = Path(td).resolve()
        s_nfc = unicodedata.normalize("NFC", "스캔_테스트.txt")
        s_nfd = unicodedata.normalize("NFD", "스캔_테스트.txt")
        (tdir / s_nfd).write_text("scan test", encoding="utf-8")
        res = subprocess.run([str(binary), "scan", str(tdir)], capture_output=True, text=True)
        assert res.returncode == 0, res.stderr
        raw_scan = os.listdir(tdir)
        assert s_nfc in raw_scan and s_nfd not in raw_scan, "Scan failed raw readdir() NFC check"
        print("  ✔ 기존 파일 전수 스캔(nfc_watcher scan) POSIX readdir() 복구 통과")

    print("🎉 모든 기능 테스트 100% 통과!")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
