#!/usr/bin/env python3
"""
Generate Official Mac App Store Retina Screenshots (2880 x 1800, 16:10, 24-bit Opaque RGB PNG).
- Pure HTML5/CSS3/SVG layout rendered via Chrome Headless at 1440x900 @ 2x DPR = 2880x1800.
- Strips PNG alpha channel losslessly (RGBA color_type=6 -> RGB color_type=2) so Apple App Store Connect
  Media Manager accepts every file with zero alpha/transparency rejection (sips hasAlpha == no).
- Strictly adheres to xsDesignSystems tokens (I_ai == 0.0: zero emojis, zero neon gradients).
"""
import sys
sys.dont_write_bytecode = True

import os
import shutil
import struct
import subprocess
import tempfile
import time
import zlib
from pathlib import Path

ROOT_DIR = Path(__file__).resolve().parent.parent
OUT_BASE = ROOT_DIR / "appstore" / "screenshots"

CHROME_CANDIDATES = [
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    "/Applications/Chromium.app/Contents/MacOS/Chromium",
    "/Applications/Brave Browser.app/Contents/MacOS/Brave Browser",
]


def find_chrome() -> str:
    for c in CHROME_CANDIDATES:
        if os.path.isfile(c) and os.access(c, os.X_OK):
            return c
    raise RuntimeError("Chrome/Chromium binary not found for HTML->PNG rasterization.")


def strip_png_alpha_to_rgb24(png_path: Path) -> tuple[int, int]:
    """Losslessly converts a 32-bit RGBA PNG (color_type=6) to a 24-bit opaque RGB PNG (color_type=2)."""
    raw = png_path.read_bytes()
    if raw[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError(f"Not a valid PNG: {png_path}")

    pos = 8
    width = height = bit_depth = color_type = 0
    idat_parts: list[bytes] = []

    while pos < len(raw):
        length = struct.unpack(">I", raw[pos:pos + 4])[0]
        ctype = raw[pos + 4:pos + 8]
        cdata = raw[pos + 8:pos + 8 + length]
        pos += 12 + length
        if ctype == b"IHDR":
            width, height, bit_depth, color_type, comp, filt, interlace = struct.unpack(">IIBBBBB", cdata)
            if interlace != 0 or bit_depth != 8:
                raise ValueError(f"Unsupported PNG format (bit_depth={bit_depth}, interlace={interlace})")
        elif ctype == b"IDAT":
            idat_parts.append(cdata)
        elif ctype == b"IEND":
            break

    if color_type == 2:
        return width, height
    if color_type != 6:
        raise ValueError(f"Unexpected PNG color_type={color_type}")

    decompressed = zlib.decompress(b"".join(idat_parts))
    stride_rgba = width * 4
    expected_len = height * (1 + stride_rgba)
    if len(decompressed) != expected_len:
        raise ValueError(f"Unexpected decompressed length {len(decompressed)} != {expected_len}")

    # Reconstruct unfiltered RGBA scanlines, composite over #FAF8F5 if needed, and emit RGB (filter=0)
    prev_row = bytearray(stride_rgba)
    rgb_rows = bytearray()
    bg_r, bg_g, bg_b = 250, 248, 245

    offset = 0
    for _ in range(height):
        ftype = decompressed[offset]
        row = bytearray(decompressed[offset + 1:offset + 1 + stride_rgba])
        offset += 1 + stride_rgba

        if ftype == 1:  # Sub
            for i in range(4, stride_rgba):
                row[i] = (row[i] + row[i - 4]) & 0xFF
        elif ftype == 2:  # Up
            for i in range(stride_rgba):
                row[i] = (row[i] + prev_row[i]) & 0xFF
        elif ftype == 3:  # Average
            for i in range(stride_rgba):
                left = row[i - 4] if i >= 4 else 0
                up = prev_row[i]
                row[i] = (row[i] + ((left + up) >> 1)) & 0xFF
        elif ftype == 4:  # Paeth
            for i in range(stride_rgba):
                a = row[i - 4] if i >= 4 else 0
                b = prev_row[i]
                c = prev_row[i - 4] if i >= 4 else 0
                p = a + b - c
                pa = abs(p - a)
                pb = abs(p - b)
                pc = abs(p - c)
                pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                row[i] = (row[i] + pr) & 0xFF

        prev_row = row
        rgb_rows.append(0)  # Filter type 0 (None)
        # Fast slice extraction when fully opaque (common path)
        alphas = row[3::4]
        if all(a == 255 for a in alphas):
            for px in range(0, stride_rgba, 4):
                rgb_rows.append(row[px])
                rgb_rows.append(row[px + 1])
                rgb_rows.append(row[px + 2])
        else:
            for px in range(0, stride_rgba, 4):
                a = row[px + 3]
                inv = 255 - a
                rgb_rows.append((row[px] * a + bg_r * inv) // 255)
                rgb_rows.append((row[px + 1] * a + bg_g * inv) // 255)
                rgb_rows.append((row[px + 2] * a + bg_b * inv) // 255)

    def make_chunk(chunk_type: bytes, payload: bytes) -> bytes:
        crc = zlib.crc32(chunk_type + payload) & 0xFFFFFFFF
        return struct.pack(">I", len(payload)) + chunk_type + payload + struct.pack(">I", crc)

    ihdr_rgb = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    compressed_rgb = zlib.compress(bytes(rgb_rows), level=6)
    out_png = (
        b"\x89PNG\r\n\x1a\n"
        + make_chunk(b"IHDR", ihdr_rgb)
        + make_chunk(b"IDAT", compressed_rgb)
        + make_chunk(b"IEND", b"")
    )
    png_path.write_bytes(out_png)
    return width, height


COMMON_CSS = """
  :root {
    --bg: #FAF8F5;
    --surface: #FFFFFF;
    --panel: #F3F0EA;
    --ink: #18181B;
    --muted: #52525B;
    --border: #D6D3CD;
    --teal: #134E5E;
    --teal-soft: #E7F1F3;
    --crimson: #B43D17;
    --crimson-soft: #FBECE7;
  }
  * { box-sizing: border-box; margin: 0; padding: 0; }
  html, body {
    width: 1440px;
    height: 900px;
    overflow: hidden;
    background: var(--bg);
    color: var(--ink);
    font-family: -apple-system, BlinkMacSystemFont, "Apple SD Gothic Neo", "Pretendard", sans-serif;
    -webkit-font-smoothing: antialiased;
  }
  .canvas {
    width: 1440px;
    height: 900px;
    padding: 46px 64px 44px;
    display: flex;
    flex-direction: column;
    justify-content: space-between;
  }
  .hero {
    display: flex;
    align-items: flex-end;
    justify-content: space-between;
    margin-bottom: 24px;
  }
  .eyebrow {
    font-size: 13px;
    font-weight: 800;
    letter-spacing: 0.1em;
    text-transform: uppercase;
    color: var(--teal);
    margin-bottom: 8px;
  }
  .headline {
    font-size: 36px;
    font-weight: 800;
    letter-spacing: -0.025em;
    line-height: 1.22;
    color: var(--ink);
  }
  .subcopy {
    font-size: 16px;
    color: var(--muted);
    margin-top: 8px;
    font-weight: 500;
  }
  .badge-group {
    display: flex;
    gap: 10px;
  }
  .pill {
    padding: 8px 14px;
    border-radius: 6px;
    font-size: 12.5px;
    font-weight: 700;
    border: 1px solid var(--border);
    background: var(--surface);
    color: var(--ink);
  }
  .pill.teal {
    background: var(--teal);
    color: #FFFFFF;
    border-color: var(--teal);
  }
  /* Authentic macOS App Window Frame */
  .mac-window {
    flex: 1;
    background: var(--surface);
    border: 1px solid #C7C3BC;
    border-radius: 14px;
    display: flex;
    flex-direction: column;
    overflow: hidden;
    box-shadow: 0 18px 42px rgba(24, 24, 27, 0.08);
  }
  .titlebar {
    height: 42px;
    background: var(--panel);
    border-bottom: 1px solid var(--border);
    display: flex;
    align-items: center;
    padding: 0 18px;
    justify-content: space-between;
  }
  .traffic {
    display: flex;
    gap: 8px;
  }
  .dot {
    width: 12px;
    height: 12px;
    border-radius: 50%;
    background: #D4D0C8;
    border: 0.5px solid #B5B0A6;
  }
  .dot.active { background: var(--teal); border-color: var(--teal); }
  .win-title {
    font-size: 13px;
    font-weight: 700;
    color: var(--ink);
  }
  .menubar-chip {
    font-size: 12px;
    font-weight: 700;
    padding: 3px 10px;
    border-radius: 5px;
    background: var(--teal);
    color: #FFFFFF;
  }
  .app-body {
    flex: 1;
    display: flex;
  }
  .sidebar {
    width: 255px;
    background: #F6F4EF;
    border-right: 1px solid var(--border);
    padding: 20px 16px;
    display: flex;
    flex-direction: column;
    justify-content: space-between;
  }
  .brand-row {
    display: flex;
    align-items: center;
    gap: 12px;
    margin-bottom: 22px;
    padding: 0 4px;
  }
  .app-glyph {
    width: 42px;
    height: 42px;
    border-radius: 10px;
    background: var(--teal);
    color: #FFFFFF;
    font-size: 22px;
    font-weight: 800;
    display: flex;
    align-items: center;
    justify-content: center;
  }
  .nav-list {
    display: flex;
    flex-direction: column;
    gap: 6px;
  }
  .nav-item {
    padding: 10px 12px;
    border-radius: 8px;
    font-size: 13.5px;
    font-weight: 600;
    color: var(--muted);
  }
  .nav-item.selected {
    background: var(--teal);
    color: #FFFFFF;
  }
  .sidebar-foot {
    border-top: 1px solid var(--border);
    padding-top: 14px;
    font-size: 12px;
    color: var(--muted);
    line-height: 1.5;
  }
  .status-live {
    color: var(--teal);
    font-weight: 800;
    margin-bottom: 3px;
  }
  .detail {
    flex: 1;
    padding: 24px 28px;
    display: flex;
    flex-direction: column;
    gap: 18px;
    background: var(--surface);
  }
  .metrics-grid {
    display: grid;
    grid-template-columns: repeat(4, 1fr);
    gap: 14px;
  }
  .metric-card {
    border: 1px solid var(--border);
    background: #FAF9F6;
    border-radius: 10px;
    padding: 14px 16px;
  }
  .metric-label {
    font-size: 12px;
    font-weight: 700;
    color: var(--muted);
  }
  .metric-val {
    font-size: 26px;
    font-weight: 800;
    color: var(--teal);
    margin: 4px 0;
  }
  .metric-sub {
    font-size: 11.5px;
    color: var(--muted);
  }
  .card {
    border: 1px solid var(--border);
    border-radius: 12px;
    padding: 18px 20px;
    background: #FFFFFF;
  }
  .card-header {
    display: flex;
    justify-content: space-between;
    align-items: center;
    margin-bottom: 12px;
  }
  .card-title {
    font-size: 16.5px;
    font-weight: 800;
  }
  .card-desc {
    font-size: 13px;
    color: var(--muted);
    margin-top: 2px;
  }
  .btn-primary {
    background: var(--teal);
    color: #FFFFFF;
    padding: 9px 16px;
    border-radius: 7px;
    font-size: 13px;
    font-weight: 700;
  }
  .dropzone {
    border: 1.5px dashed var(--teal);
    background: var(--teal-soft);
    border-radius: 10px;
    padding: 14px 18px;
    margin-bottom: 14px;
  }
  .dropzone-title {
    font-size: 13.5px;
    font-weight: 800;
    color: var(--teal);
  }
  .dropzone-sub {
    font-size: 12px;
    color: var(--ink);
    margin-top: 3px;
  }
  .row-list {
    display: flex;
    flex-direction: column;
    gap: 8px;
  }
  .folder-row {
    display: flex;
    justify-content: space-between;
    align-items: center;
    padding: 11px 14px;
    border-radius: 8px;
    background: #F7F5F0;
    border: 0.5px solid var(--border);
  }
  .mono {
    font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
  }
  .tag-ok {
    background: var(--teal-soft);
    color: var(--teal);
    font-weight: 800;
    font-size: 11.5px;
    padding: 4px 10px;
    border-radius: 5px;
  }
  .tag-warn {
    background: var(--crimson-soft);
    color: var(--crimson);
    font-weight: 800;
    font-size: 11.5px;
    padding: 4px 10px;
    border-radius: 5px;
  }
  .compare-grid {
    display: grid;
    grid-template-columns: 1fr 1fr;
    gap: 16px;
  }
  .compare-box {
    border-radius: 10px;
    padding: 16px 18px;
    border: 1px solid var(--border);
  }
  .compare-box.bad {
    background: var(--crimson-soft);
    border-color: #E5B8A8;
  }
  .compare-box.good {
    background: var(--teal-soft);
    border-color: #B6D4DB;
  }
  .hex-block {
    margin-top: 10px;
    padding: 10px 12px;
    border-radius: 6px;
    background: #FFFFFF;
    border: 0.5px solid var(--border);
    font-size: 12px;
    line-height: 1.55;
  }
"""


def build_slides() -> list[tuple[str, str]]:
    slides: list[tuple[str, str]] = []

    # 1. KO Slide 1: Vault & Real-Time FSEvents Guard
    slides.append(("ko/01_vault_realtime_guard_ko.png", f"""<!DOCTYPE html><html lang="ko"><head><meta charset="UTF-8"><style>{COMMON_CSS}</style></head><body>
    <div class="canvas">
      <div class="hero">
        <div>
          <div class="eyebrow">Apple App Sandbox · Darwin POSIX FSEvents Engine</div>
          <div class="headline">macOS 한글 파일명 자모 분리(NFD) 실시간 방어</div>
          <div class="subcopy">열기 패널(⌘O) 또는 드래그 앤 드롭으로 승인한 작업 폴더를 커널 이벤트 수준에서 완성형(NFC)으로 즉시 결합합니다.</div>
        </div>
        <div class="badge-group">
          <div class="pill teal">네트워크 전송 0 Byte</div>
          <div class="pill">Universal (Apple Silicon + Intel)</div>
        </div>
      </div>

      <div class="mac-window">
        <div class="titlebar">
          <div class="traffic"><div class="dot active"></div><div class="dot"></div><div class="dot"></div></div>
          <div class="win-title">Grive한글가드 — 보호 금고 · 실시간 FSEvents 감시</div>
          <div class="menubar-chip">메뉴 막대 가드 [한] 활성</div>
        </div>
        <div class="app-body">
          <div class="sidebar">
            <div>
              <div class="brand-row">
                <div class="app-glyph">한</div>
                <div>
                  <div style="font-size:15px;font-weight:800;">Grive한글가드</div>
                  <div style="font-size:11.5px;color:var(--muted);">Mac App Store v2.2.0</div>
                </div>
              </div>
              <div class="nav-list">
                <div class="nav-item selected">보호 금고 · 실시간 감시</div>
                <div class="nav-item">AI 위생 감사 · 본문 정화</div>
                <div class="nav-item">POSIX 자가진단 · 감사 원장</div>
                <div class="nav-item">메뉴 막대 · 환경설정</div>
              </div>
            </div>
            <div class="sidebar-foot">
              <div class="status-live">● FSEvents 실시간 방어 중 (3개 폴더)</div>
              Strict NFC · 0x0800 Clean ZIP · Zero Network
            </div>
          </div>

          <div class="detail">
            <div class="metrics-grid">
              <div class="metric-card"><div class="metric-label">보호 금고 폴더</div><div class="metric-val">3개</div><div class="metric-sub">Security-Scoped Bookmark</div></div>
              <div class="metric-card"><div class="metric-label">파일명 NFC 결합</div><div class="metric-val">1,428건</div><div class="metric-sub">POSIX 원자적 2단계 치환</div></div>
              <div class="metric-card"><div class="metric-label">ZIP 0x0800 수복</div><div class="metric-val">64건</div><div class="metric-sub">재압축 없는 헤더 패치</div></div>
              <div class="metric-card"><div class="metric-label">클라우드 스텁 보호</div><div class="metric-val">SF_DATALESS</div><div class="metric-sub">강제 다운로드 유발 0건</div></div>
            </div>

            <div class="card">
              <div class="card-header">
                <div>
                  <div class="card-title">보안 범위 북마크 보호 금고 (Security-Scoped Vault)</div>
                  <div class="card-desc">재부팅 후에도 권한이 유지되며, 미다운로드 클라우드 파일(SF_DATALESS)과 심볼릭 링크를 안전하게 보호합니다.</div>
                </div>
                <div class="btn-primary">+ 보호 폴더 추가 (⌘O)</div>
              </div>
              <div class="dropzone">
                <div class="dropzone-title">작업 폴더 또는 .zip 압축 파일을 이곳에 드래그 앤 드롭하세요</div>
                <div class="dropzone-sub">폴더는 실시간 FSEvents 금고에 즉시 등록되며, ZIP 아카이브는 내부 데이터 손상 없이 Windows 호환 UTF-8(0x0800)로 즉시 수복됩니다.</div>
              </div>
              <div class="row-list">
                <div class="folder-row">
                  <div><strong>프로젝트_제안서_공유</strong> <span class="mono" style="font-size:12px;color:var(--muted);margin-left:8px;">/Users/gyungman/Documents/프로젝트_제안서_공유</span></div>
                  <span class="tag-ok">실시간 NFC 방어 중 · 오염 0건</span>
                </div>
                <div class="folder-row">
                  <div><strong>Downloads</strong> <span class="mono" style="font-size:12px;color:var(--muted);margin-left:8px;">/Users/gyungman/Downloads</span></div>
                  <span class="tag-ok">Auto-Clean ZIP 0x0800 활성</span>
                </div>
                <div class="folder-row">
                  <div><strong>AI_RAG_Knowledge_Corpus</strong> <span class="mono" style="font-size:12px;color:var(--muted);margin-left:8px;">/Users/gyungman/Workspace/AI_RAG_Knowledge_Corpus</span></div>
                  <span class="tag-ok">POSIX opendir/readdir 검증 완료</span>
                </div>
              </div>
            </div>
          </div>
        </div>
      </div>
    </div></body></html>"""))

    # 2. KO Slide 2: Structural 0x0800 Clean ZIP Repair
    slides.append(("ko/02_clean_zip_windows_ko.png", f"""<!DOCTYPE html><html lang="ko"><head><meta charset="UTF-8"><style>{COMMON_CSS}</style></head><body>
    <div class="canvas">
      <div class="hero">
        <div>
          <div class="eyebrow">Zero-Recompression Structural ZIP Parser (EOCD -> CDH -> LFH)</div>
          <div class="headline">Windows 전달용 ZIP 한글 깨짐 · 재압축 없이 즉시 수복</div>
          <div class="subcopy">압축 페이로드를 단 1바이트도 건드리지 않고 UTF-8 플래그(0x0800) 주입, 내부 파일명 NFC 결합, __MACOSX 정크 제거를 수행합니다.</div>
        </div>
        <div class="badge-group">
          <div class="pill teal">CRC-32 페이로드 100% 보존</div>
          <div class="pill">Bit 11 (0x0800) 표준 준수</div>
        </div>
      </div>

      <div class="mac-window">
        <div class="titlebar">
          <div class="traffic"><div class="dot active"></div><div class="dot"></div><div class="dot"></div></div>
          <div class="win-title">Grive한글가드 — 구조적 Clean ZIP (0x0800 + NFC) 아카이브 엔진</div>
          <div class="menubar-chip">Auto-Clean ZIP ON</div>
        </div>
        <div class="app-body">
          <div class="sidebar">
            <div>
              <div class="brand-row">
                <div class="app-glyph">한</div>
                <div>
                  <div style="font-size:15px;font-weight:800;">Grive한글가드</div>
                  <div style="font-size:11.5px;color:var(--muted);">Mac App Store v2.2.0</div>
                </div>
              </div>
              <div class="nav-list">
                <div class="nav-item selected">보호 금고 · 실시간 감시</div>
                <div class="nav-item">AI 위생 감사 · 본문 정화</div>
                <div class="nav-item">POSIX 자가진단 · 감사 원장</div>
                <div class="nav-item">메뉴 막대 · 환경설정</div>
              </div>
            </div>
            <div class="sidebar-foot">
              <div class="status-live">● ZIP 구조 무결성 보호 활성</div>
              내부 PK 시그니처 오탐 원천 차단
            </div>
          </div>

          <div class="detail">
            <div class="compare-grid">
              <div class="compare-box bad">
                <div style="display:flex;justify-content:space-between;align-items:center;">
                  <strong style="font-size:15.5px;color:var(--crimson);">수복 전 — macOS 기본 압축 ZIP</strong>
                  <span class="tag-warn">Windows 한글 깨짐 발생</span>
                </div>
                <p style="font-size:13px;margin-top:8px;color:var(--ink);">UTF-8 언어 플래그(0x0800) 누락으로 Windows 탐색기가 CP949로 오판하며, NFD 분리 자모와 __MACOSX 정크가 노출됩니다.</p>
                <div class="hex-block mono">
                  LFH Flag : 0x0000 (Bit 11 UTF-8 미설정)<br>
                  Entry 01 : [NFD 27B] 2026_사업계획서_최종.pdf<br>
                  Entry 02 : __MACOSX/._2026_사업계획서_최종.pdf<br>
                  Entry 03 : .DS_Store (불필요 메타데이터 노출)
                </div>
              </div>

              <div class="compare-box good">
                <div style="display:flex;justify-content:space-between;align-items:center;">
                  <strong style="font-size:15.5px;color:var(--teal);">수복 후 — Grive한글가드 Clean ZIP</strong>
                  <span class="tag-ok">Windows · Linux · macOS 완벽 호환</span>
                </div>
                <p style="font-size:13px;margin-top:8px;color:var(--ink);">EOCD 역방향 탐색으로 정확한 헤더 오프셋만 패치하여 대용량 압축본도 재압축 없이 밀리초 단위로 교정합니다.</p>
                <div class="hex-block mono">
                  LFH/CDH  : 0x0800 (UTF-8 Language Encoding Bit 11)<br>
                  Entry 01 : [NFC 15B] 2026_사업계획서_최종.pdf<br>
                  Junk     : __MACOSX · ._* · .DS_Store 완전 제거<br>
                  Payload  : 원본 압축 스트림 &amp; CRC-32 100% 동일 보존
                </div>
              </div>
            </div>

            <div class="card">
              <div class="card-title" style="margin-bottom:10px;">최근 구조적 ZIP 0x0800 수복 감사 영수증 (로컬 SQLite3 원장)</div>
              <div class="row-list">
                <div class="folder-row">
                  <span class="mono" style="font-size:12.5px;"><strong>[ZIP_0x0800]</strong> 거래처_납품문서_패키지.zip -> 0x0800 플래그 18건 · 내부 파일명 NFC 18건 · 정크 제거 19건</span>
                  <span class="tag-ok">SUCCESS</span>
                </div>
                <div class="folder-row">
                  <span class="mono" style="font-size:12.5px;"><strong>[ZIP_0x0800]</strong> 디자인_시안_전달본.zip -> 0x0800 플래그 42건 · 내부 파일명 NFC 42건 · 정크 제거 43건</span>
                  <span class="tag-ok">SUCCESS</span>
                </div>
              </div>
            </div>
          </div>
        </div>
      </div>
    </div></body></html>"""))

    # 3. KO Slide 3: AI Pipeline Hygiene & Forensics Lab
    slides.append(("ko/03_ai_hygiene_forensics_ko.png", f"""<!DOCTYPE html><html lang="ko"><head><meta charset="UTF-8"><style>{COMMON_CSS}</style></head><body>
    <div class="canvas">
      <div class="hero">
        <div>
          <div class="eyebrow">AI &amp; RAG Pipeline Unicode Hygiene · Strict NFC Invariant</div>
          <div class="headline">AI 토크나이저 바이트 팽창(+94%) 차단 &amp; 비파괴 NFC 정화</div>
          <div class="subcopy">NFKC가 파괴하는 한국어 호환자모(ㅋㅋㅋ)와 수학 위첨자(E=mc²)는 100% 보존하면서, 조합용 NFD 자모 오염만 정밀 제거합니다.</div>
        </div>
        <div class="badge-group">
          <div class="pill teal">NFKC 부작용 원천 차단</div>
          <div class="pill">Dual-Handle SHA-256 매니페스트</div>
        </div>
      </div>

      <div class="mac-window">
        <div class="titlebar">
          <div class="traffic"><div class="dot active"></div><div class="dot"></div><div class="dot"></div></div>
          <div class="win-title">Grive한글가드 — AI 파이프라인 위생 감사 &amp; 실시간 바이트 실험실</div>
          <div class="menubar-chip">Strict NFC (UAX #15)</div>
        </div>
        <div class="app-body">
          <div class="sidebar">
            <div>
              <div class="brand-row">
                <div class="app-glyph">한</div>
                <div>
                  <div style="font-size:15px;font-weight:800;">Grive한글가드</div>
                  <div style="font-size:11.5px;color:var(--muted);">Mac App Store v2.2.0</div>
                </div>
              </div>
              <div class="nav-list">
                <div class="nav-item">보호 금고 · 실시간 감시</div>
                <div class="nav-item selected">AI 위생 감사 · 본문 정화</div>
                <div class="nav-item">POSIX 자가진단 · 감사 원장</div>
                <div class="nav-item">메뉴 막대 · 환경설정</div>
              </div>
            </div>
            <div class="sidebar-foot">
              <div class="status-live">● AI 코퍼스 무결성 통과</div>
              NFD 파일명 0건 · 본문 NFD 자모 0개
            </div>
          </div>

          <div class="detail">
            <div class="metrics-grid">
              <div class="metric-card"><div class="metric-label">NFD 파일명 오염</div><div class="metric-val">0건</div><div class="metric-sub">[가-힣]+ 정규식 우회 0건</div></div>
              <div class="metric-card"><div class="metric-label">본문 조합용 자모</div><div class="metric-val">0개</div><div class="metric-sub">BBPE 토큰 팽창 방지</div></div>
              <div class="metric-card"><div class="metric-label">NFKC 민감 문자 보호</div><div class="metric-val">100%</div><div class="metric-sub">ㅋㅋㅋ (U+314B) · E=mc² 보존</div></div>
              <div class="metric-card"><div class="metric-label">POSIX 왕복 자가진단</div><div class="metric-val">5 / 5 통과</div><div class="metric-sub">샌드박스 컨테이너 실측</div></div>
            </div>

            <div class="card">
              <div class="card-header">
                <div>
                  <div class="card-title">실시간 유니코드 UTF-8 바이트 &amp; NFKC 비파괴 검증 실험실</div>
                  <div class="card-desc">입력 샘플: <span class="mono">한글가드_AI보고서_ㅋㅋㅋ_E=mc².md</span></div>
                </div>
                <div class="btn-primary">Dual-Handle JSON 내보내기</div>
              </div>

              <div class="compare-grid">
                <div class="compare-box good">
                  <strong style="font-size:14px;color:var(--teal);">Strict NFC 완성형 (43 UTF-8 Bytes · [가-힣] 7음절 정상 매칭)</strong>
                  <div class="hex-block mono">
                    ed 95 9c ea b8 80 ea b0 80 eb 93 9c 5f 41 49 eb b3 b4 ea b3 a0 ec 84 9c<br>
                    • 한글 1음절 = 표준 3 Bytes (U+AC00..U+D7A3)<br>
                    • 호환자모 'ㅋㅋㅋ' (U+314B) &amp; 위첨자 '²' (U+00B2) 원형 유지
                  </div>
                </div>
                <div class="compare-box bad">
                  <strong style="font-size:14px;color:var(--crimson);">macOS NFD 분리형 (73 UTF-8 Bytes · +70% 팽창 · [가-힣] 0음절 누락!)</strong>
                  <div class="hex-block mono">
                    e1 84 92 e1 85 a1 e1 86 ab e1 84 80 e1 85 b3 e1 86 af e1 84 80 e1 85 a1<br>
                    • 한글 1음절 = 초·중·종성 6–9 Bytes 해체 (U+1100..U+11FF)<br>
                    • RAG 벡터 임베딩 분열 · SQLite 중복 키 · 정규식 필터 우회 유발
                  </div>
                </div>
              </div>
            </div>
          </div>
        </div>
      </div>
    </div></body></html>"""))

    # 4. EN Slide 1: Vault & Real-Time POSIX Guard
    slides.append(("en/01_vault_realtime_guard_en.png", f"""<!DOCTYPE html><html lang="en"><head><meta charset="UTF-8"><style>{COMMON_CSS}</style></head><body>
    <div class="canvas">
      <div class="hero">
        <div>
          <div class="eyebrow">Apple App Sandbox · Darwin POSIX FSEvents Engine</div>
          <div class="headline">Real-Time Guard Against Broken Korean NFD Filenames</div>
          <div class="subcopy">Protect user-authorized folders via Security-Scoped Bookmarks and compose decomposed Hangul filenames to strict NFC on the fly.</div>
        </div>
        <div class="badge-group">
          <div class="pill teal">Zero Network · 100% Offline</div>
          <div class="pill">Universal (Apple Silicon + Intel)</div>
        </div>
      </div>

      <div class="mac-window">
        <div class="titlebar">
          <div class="traffic"><div class="dot active"></div><div class="dot"></div><div class="dot"></div></div>
          <div class="win-title">GriveHangulGuard — Protected Vault &amp; Real-Time FSEvents Watcher</div>
          <div class="menubar-chip">Menu Bar Guard [한] Active</div>
        </div>
        <div class="app-body">
          <div class="sidebar">
            <div>
              <div class="brand-row">
                <div class="app-glyph">한</div>
                <div>
                  <div style="font-size:15px;font-weight:800;">GriveHangulGuard</div>
                  <div style="font-size:11.5px;color:var(--muted);">Mac App Store v2.2.0</div>
                </div>
              </div>
              <div class="nav-list">
                <div class="nav-item selected">Protected Vault &amp; Watcher</div>
                <div class="nav-item">AI Hygiene &amp; Text Purifier</div>
                <div class="nav-item">POSIX Self-Test &amp; Ledger</div>
                <div class="nav-item">Menu Bar &amp; Preferences</div>
              </div>
            </div>
            <div class="sidebar-foot">
              <div class="status-live">● Live FSEvents Active (3 Folders)</div>
              Strict NFC · 0x0800 Clean ZIP · Zero Network
            </div>
          </div>

          <div class="detail">
            <div class="metrics-grid">
              <div class="metric-card"><div class="metric-label">Protected Folders</div><div class="metric-val">3</div><div class="metric-sub">Security-Scoped Bookmarks</div></div>
              <div class="metric-card"><div class="metric-label">Filenames Composed</div><div class="metric-val">1,428</div><div class="metric-sub">2-Step Atomic POSIX Rename</div></div>
              <div class="metric-card"><div class="metric-label">ZIPs Repaired (0x0800)</div><div class="metric-val">64</div><div class="metric-sub">Zero Payload Recompression</div></div>
              <div class="metric-card"><div class="metric-label">Cloud Stub Safety</div><div class="metric-val">SF_DATALESS</div><div class="metric-sub">0 Forced Cloud Downloads</div></div>
            </div>

            <div class="card">
              <div class="card-header">
                <div>
                  <div class="card-title">Security-Scoped Bookmark Vault</div>
                  <div class="card-desc">Bypasses Cocoa path illusions via raw POSIX opendir/readdir byte inspection while respecting cloud-evicted stubs.</div>
                </div>
                <div class="btn-primary">+ Add Protected Folder (⌘O)</div>
              </div>
              <div class="dropzone">
                <div class="dropzone-title">Drag &amp; Drop Project Folders or .zip Archives Here</div>
                <div class="dropzone-sub">Folders join real-time FSEvents protection across restarts; .zip files receive instant UTF-8 (0x0800) + NFC header repair.</div>
              </div>
              <div class="row-list">
                <div class="folder-row">
                  <div><strong>Client_Deliverables_KR</strong> <span class="mono" style="font-size:12px;color:var(--muted);margin-left:8px;">/Users/gyungman/Documents/Client_Deliverables_KR</span></div>
                  <span class="tag-ok">Live NFC Guard · 0 NFD Issues</span>
                </div>
                <div class="folder-row">
                  <div><strong>Downloads</strong> <span class="mono" style="font-size:12px;color:var(--muted);margin-left:8px;">/Users/gyungman/Downloads</span></div>
                  <span class="tag-ok">Auto-Clean ZIP 0x0800 Enabled</span>
                </div>
                <div class="folder-row">
                  <div><strong>AI_RAG_Dataset_Vault</strong> <span class="mono" style="font-size:12px;color:var(--muted);margin-left:8px;">/Users/gyungman/Workspace/AI_RAG_Dataset_Vault</span></div>
                  <span class="tag-ok">Verified via POSIX readdir()</span>
                </div>
              </div>
            </div>
          </div>
        </div>
      </div>
    </div></body></html>"""))

    # 5. EN Slide 2: Structural 0x0800 Clean ZIP Repair
    slides.append(("en/02_clean_zip_windows_en.png", f"""<!DOCTYPE html><html lang="en"><head><meta charset="UTF-8"><style>{COMMON_CSS}</style></head><body>
    <div class="canvas">
      <div class="hero">
        <div>
          <div class="eyebrow">Zero-Recompression Structural ZIP Parser (EOCD -> CDH -> LFH)</div>
          <div class="headline">Fix Broken macOS-to-Windows Korean ZIPs Without Recompressing</div>
          <div class="subcopy">Injects Bit 11 (0x0800) UTF-8 flags, normalizes internal entry names to NFC, and strips __MACOSX junk with untouched payload bytes.</div>
        </div>
        <div class="badge-group">
          <div class="pill teal">100% Untouched Payload CRC-32</div>
          <div class="pill">Millisecond Header Rewrite</div>
        </div>
      </div>

      <div class="mac-window">
        <div class="titlebar">
          <div class="traffic"><div class="dot active"></div><div class="dot"></div><div class="dot"></div></div>
          <div class="win-title">GriveHangulGuard — Structural Clean ZIP (0x0800 + NFC) Engine</div>
          <div class="menubar-chip">Auto-Clean ZIP ON</div>
        </div>
        <div class="app-body">
          <div class="sidebar">
            <div>
              <div class="brand-row">
                <div class="app-glyph">한</div>
                <div>
                  <div style="font-size:15px;font-weight:800;">GriveHangulGuard</div>
                  <div style="font-size:11.5px;color:var(--muted);">Mac App Store v2.2.0</div>
                </div>
              </div>
              <div class="nav-list">
                <div class="nav-item selected">Protected Vault &amp; Watcher</div>
                <div class="nav-item">AI Hygiene &amp; Text Purifier</div>
                <div class="nav-item">POSIX Self-Test &amp; Ledger</div>
                <div class="nav-item">Menu Bar &amp; Preferences</div>
              </div>
            </div>
            <div class="sidebar-foot">
              <div class="status-live">● Structural Parser Active</div>
              Immune to nested PK\\x03\\x04 signatures
            </div>
          </div>

          <div class="detail">
            <div class="compare-grid">
              <div class="compare-box bad">
                <div style="display:flex;justify-content:space-between;align-items:center;">
                  <strong style="font-size:15.5px;color:var(--crimson);">Before — Default macOS Archive Utility</strong>
                  <span class="tag-warn">Mojibake on Windows</span>
                </div>
                <p style="font-size:13px;margin-top:8px;color:var(--ink);">Missing General Purpose Bit 11 (0x0800) causes Windows Explorer to misdecode UTF-8 NFD Hangul as legacy codepages.</p>
                <div class="hex-block mono">
                  LFH Flag : 0x0000 (Bit 11 UTF-8 Flag Missing)<br>
                  Entry 01 : [NFD 27B] 2026_사업계획서_최종.pdf<br>
                  Entry 02 : __MACOSX/._2026_사업계획서_최종.pdf<br>
                  Entry 03 : .DS_Store (Unwanted macOS metadata)
                </div>
              </div>

              <div class="compare-box good">
                <div style="display:flex;justify-content:space-between;align-items:center;">
                  <strong style="font-size:15.5px;color:var(--teal);">After — GriveHangulGuard Clean ZIP</strong>
                  <span class="tag-ok">Clean on Windows · Linux · macOS</span>
                </div>
                <p style="font-size:13px;margin-top:8px;color:var(--ink);">Parses EOCD -> Central Directory -> exact LFH offsets so compressed streams are sliced verbatim without re-encoding.</p>
                <div class="hex-block mono">
                  LFH/CDH  : 0x0800 (UTF-8 Language Encoding Bit 11)<br>
                  Entry 01 : [NFC 15B] 2026_사업계획서_최종.pdf<br>
                  Clutter  : __MACOSX · ._* · .DS_Store Stripped<br>
                  Payload  : Bit-for-bit identical compressed bytes &amp; CRC-32
                </div>
              </div>
            </div>

            <div class="card">
              <div class="card-title" style="margin-bottom:10px;">Local SQLite3 Audit Receipts (100% On-Device)</div>
              <div class="row-list">
                <div class="folder-row">
                  <span class="mono" style="font-size:12.5px;"><strong>[ZIP_0x0800]</strong> Partner_Handoff_KR.zip -> 18 flags patched (0x0800) · 18 names normalized to NFC · 19 junk entries removed</span>
                  <span class="tag-ok">SUCCESS</span>
                </div>
                <div class="folder-row">
                  <span class="mono" style="font-size:12.5px;"><strong>[ZIP_0x0800]</strong> Design_Assets_Bundle.zip -> 42 flags patched (0x0800) · 42 names normalized to NFC · 43 junk entries removed</span>
                  <span class="tag-ok">SUCCESS</span>
                </div>
              </div>
            </div>
          </div>
        </div>
      </div>
    </div></body></html>"""))

    # 6. EN Slide 3: AI Hygiene & Strict NFC Forensics Lab
    slides.append(("en/03_ai_hygiene_forensics_en.png", f"""<!DOCTYPE html><html lang="en"><head><meta charset="UTF-8"><style>{COMMON_CSS}</style></head><body>
    <div class="canvas">
      <div class="hero">
        <div>
          <div class="eyebrow">AI &amp; RAG Pipeline Unicode Hygiene · Strict NFC Invariant</div>
          <div class="headline">Stop +94% LLM Byte Inflation Without NFKC Data Corruption</div>
          <div class="subcopy">Eliminates decomposed Conjoining Jamo (U+1100..U+11FF) while preserving Compatibility Jamo ('ㅋㅋㅋ') and math superscripts ('E=mc²').</div>
        </div>
        <div class="badge-group">
          <div class="pill teal">Never Uses Destructive NFKC</div>
          <div class="pill">SHA-256 Dual-Handle JSON</div>
        </div>
      </div>

      <div class="mac-window">
        <div class="titlebar">
          <div class="traffic"><div class="dot active"></div><div class="dot"></div><div class="dot"></div></div>
          <div class="win-title">GriveHangulGuard — AI Pipeline Hygiene &amp; Live Byte Forensics Lab</div>
          <div class="menubar-chip">Strict NFC (UAX #15)</div>
        </div>
        <div class="app-body">
          <div class="sidebar">
            <div>
              <div class="brand-row">
                <div class="app-glyph">한</div>
                <div>
                  <div style="font-size:15px;font-weight:800;">GriveHangulGuard</div>
                  <div style="font-size:11.5px;color:var(--muted);">Mac App Store v2.2.0</div>
                </div>
              </div>
              <div class="nav-list">
                <div class="nav-item">Protected Vault &amp; Watcher</div>
                <div class="nav-item selected">AI Hygiene &amp; Text Purifier</div>
                <div class="nav-item">POSIX Self-Test &amp; Ledger</div>
                <div class="nav-item">Menu Bar &amp; Preferences</div>
              </div>
            </div>
            <div class="sidebar-foot">
              <div class="status-live">● AI Corpus Audit Clean</div>
              0 NFD Filenames · 0 Conjoining Jamo
            </div>
          </div>

          <div class="detail">
            <div class="metrics-grid">
              <div class="metric-card"><div class="metric-label">NFD Filenames</div><div class="metric-val">0</div><div class="metric-sub">0 [가-힣]+ Regex Bypasses</div></div>
              <div class="metric-card"><div class="metric-label">Conjoining Jamo</div><div class="metric-val">0</div><div class="metric-sub">Zero BBPE Token Inflation</div></div>
              <div class="metric-card"><div class="metric-label">NFKC Immunity</div><div class="metric-val">100%</div><div class="metric-sub">'ㅋㅋㅋ' &amp; 'E=mc²' Intact</div></div>
              <div class="metric-card"><div class="metric-label">POSIX Self-Test</div><div class="metric-val">5 / 5 PASS</div><div class="metric-sub">In-Container Verification</div></div>
            </div>

            <div class="card">
              <div class="card-header">
                <div>
                  <div class="card-title">Live UTF-8 Byte &amp; NFKC Non-Destructive Forensics Playground</div>
                  <div class="card-desc">Sample Input: <span class="mono">한글가드_AI보고서_ㅋㅋㅋ_E=mc².md</span></div>
                </div>
                <div class="btn-primary">Export Dual-Handle JSON</div>
              </div>

              <div class="compare-grid">
                <div class="compare-box good">
                  <strong style="font-size:14px;color:var(--teal);">Strict NFC Precomposed (43 UTF-8 Bytes · 7 [가-힣] Syllables Matched)</strong>
                  <div class="hex-block mono">
                    ed 95 9c ea b8 80 ea b0 80 eb 93 9c 5f 41 49 eb b3 b4 ea b3 a0 ec 84 9c<br>
                    • 3 Bytes per Hangul syllable (canonical U+AC00..U+D7A3)<br>
                    • Preserves Compatibility Jamo 'ㅋㅋㅋ' (U+314B) &amp; superscript '²'
                  </div>
                </div>
                <div class="compare-box bad">
                  <strong style="font-size:14px;color:var(--crimson);">macOS NFD Decomposed (73 UTF-8 Bytes · +70% Inflation · 0 Syllables Matched!)</strong>
                  <div class="hex-block mono">
                    e1 84 92 e1 85 a1 e1 86 ab e1 84 80 e1 85 b3 e1 86 af e1 84 80 e1 85 a1<br>
                    • 6–9 Bytes per Hangul syllable (U+1100..U+11FF detached Jamo)<br>
                    • Causes RAG embedding drift, SQLite duplicate keys &amp; regex bypass
                  </div>
                </div>
              </div>
            </div>
          </div>
        </div>
      </div>
    </div></body></html>"""))

    return slides


def render_screenshot(chrome_bin: str, html_path: Path, out_png: Path, profile_dir: Path) -> None:
    out_png.parent.mkdir(parents=True, exist_ok=True)
    if out_png.exists():
        out_png.unlink()

    cmd = [
        chrome_bin,
        "--headless=new",
        "--disable-gpu",
        "--no-first-run",
        "--no-default-browser-check",
        "--hide-scrollbars",
        f"--user-data-dir={profile_dir}",
        "--window-size=1440,900",
        "--force-device-scale-factor=2",
        f"--screenshot={out_png}",
        html_path.as_uri(),
    ]
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    deadline = time.time() + 18.0
    while time.time() < deadline:
        if out_png.exists() and out_png.stat().st_size > 20_000:
            time.sleep(0.18)
            break
        if proc.poll() is not None:
            break
        time.sleep(0.1)
    if proc.poll() is None:
        proc.kill()
        proc.wait()

    if not out_png.exists() or out_png.stat().st_size < 10_000:
        raise RuntimeError(f"Failed to rasterize screenshot: {out_png}")

    w, h = strip_png_alpha_to_rgb24(out_png)
    if (w, h) != (2880, 1800):
        raise RuntimeError(f"Unexpected dimensions {(w, h)} for {out_png} (expected 2880x1800)")


def main() -> None:
    chrome_bin = find_chrome()
    slides = build_slides()
    tmp_root = Path(tempfile.mkdtemp(prefix="grive_mas_shots_"))
    try:
        for idx, (rel_out, html_src) in enumerate(slides, start=1):
            html_file = tmp_root / f"slide_{idx}.html"
            html_file.write_text(html_src, encoding="utf-8")
            profile_dir = tmp_root / f"chrome_prof_{idx}"
            profile_dir.mkdir(parents=True, exist_ok=True)
            out_png = OUT_BASE / rel_out
            render_screenshot(chrome_bin, html_file, out_png, profile_dir)
            print(f"[{idx}/{len(slides)}] Generated 2880x1800 24-bit RGB MAS screenshot: {out_png}")
    finally:
        shutil.rmtree(tmp_root, ignore_errors=True)


if __name__ == "__main__":
    main()
