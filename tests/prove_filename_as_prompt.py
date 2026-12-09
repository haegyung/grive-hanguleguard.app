#!/usr/bin/env python3
"""Reproducible empirical proof that macOS NFD filenames act as prompt context.

Tier 1 (default, stdlib-only):
  - Quantifies prompt UTF-8 byte expansion from 20 workspace filenames alone.
  - Verifies APFS path-lookup illusion (os.path.exists=20/20 vs dict/SQLite=0/20).
  - Verifies regex guardrail bypass ([가-힣]+ matches 20/20 NFC vs 0/20 NFD).

Tier 2 (--with-models, local Hugging Face cache only, offline):
  - Quantifies token explosion, 512-token context overflow, and KV prefix-cache
    divergence across BBPE, Multilingual SentencePiece, and raw ONNX/Rust JSON.
  - Quantifies RAG header ("Source: <filename>") cosine drift and Top-1 recall drop.
"""

import sys

sys.dont_write_bytecode = True

import argparse
import os
import re
import sqlite3
import tempfile
import unicodedata
from pathlib import Path

SAMPLE_FILES = [
    "docs/인지공학_단일표준교재_2.pdf",
    "docs/의도적_수익_체계론_워크북.pdf",
    "docs/디지털마케팅_전과정_상세교재.pdf",
    "docs/GEO_스킬_비교분석_v1.0.md",
    "docs/한국어_자연화_도구_설명서.pdf",
    "docs/네이버_최적화_에이전트_워크플로.pptx",
    "docs/실시간_포렌식_점검_보고서.md",
    "docs/한글가드_POSIX_자가진단_결과.json",
    "notes/회의록_2026_12_08_아키텍처_검토.md",
    "notes/스크린샷_2026-12-08_23.59.36.png",
    "notes/프로젝트_로드맵_최종본.md",
    "notes/보안_가드레일_정책_초안.md",
    "data/고객_피드백_분류_데이터셋.csv",
    "data/한국어_RAG_평가_벤치마크.jsonl",
    "data/토크나이저_실측_비교표.csv",
    "scripts/자동_정규화_파이프라인.py",
    "scripts/클린_압축_검증기.py",
    "output/최종_제출용_논문_초안.pdf",
    "output/발표자료_핵심_요약본.pptx",
    "output/통계_검증_리포트_요약.html",
]

PROMPT_HEADER = "System: You are an autonomous coding assistant.\nWorkspace files (from ls/find tool_result):\n"
PROMPT_TAIL = "\nUser: docs/의도적_수익_체계론_워크북.pdf 와 data/한국어_RAG_평가_벤치마크.jsonl 을 읽고 핵심 내용을 요약해 주세요."


def build_agent_prompt(form: str) -> str:
    body = "\n".join("- " + unicodedata.normalize(form, path) for path in SAMPLE_FILES)
    return PROMPT_HEADER + body + PROMPT_TAIL


def run_tier1_stdlib_proof() -> None:
    prompt_nfc = build_agent_prompt("NFC")
    prompt_nfd = build_agent_prompt("NFD")
    bytes_nfc = len(prompt_nfc.encode("utf-8"))
    bytes_nfd = len(prompt_nfd.encode("utf-8"))
    assert bytes_nfc == 1171, f"Expected 1171B NFC prompt, got {bytes_nfc}"
    assert bytes_nfd == 2005, f"Expected 2005B NFD prompt, got {bytes_nfd}"

    hangul_rx = re.compile(r"[가-힣]+")
    rx_nfc = sum(1 for p in SAMPLE_FILES if hangul_rx.search(unicodedata.normalize("NFC", p)))
    rx_nfd = sum(1 for p in SAMPLE_FILES if hangul_rx.search(unicodedata.normalize("NFD", p)))
    assert rx_nfc == 20 and rx_nfd == 0, f"Unexpected regex counts: NFC={rx_nfc}, NFD={rx_nfd}"

    with tempfile.TemporaryDirectory(prefix="hg_fn_prompt_") as td:
        td_bytes = td.encode("utf-8")
        for rel in SAMPLE_FILES:
            base = os.path.basename(rel)
            nfd_bytes = unicodedata.normalize("NFD", base).encode("utf-8")
            with open(os.path.join(td_bytes, nfd_bytes), "wb") as fp:
                fp.write(b"ok")

        disk_entries = [b.decode("utf-8") for b in os.listdir(td_bytes)]
        disk_set = set(disk_entries)
        llm_args_nfc = [unicodedata.normalize("NFC", os.path.basename(rel)) for rel in SAMPLE_FILES]

        conn = sqlite3.connect(":memory:")
        try:
            conn.execute("CREATE TABLE files(path TEXT PRIMARY KEY)")
            conn.executemany("INSERT INTO files VALUES (?)", [(e,) for e in disk_entries])
            dict_hits_nfd = sum(1 for arg in llm_args_nfc if arg in disk_set)
            sql_hits_nfd = sum(
                1 for arg in llm_args_nfc if conn.execute("SELECT 1 FROM files WHERE path = ?", (arg,)).fetchone()
            )
            sql_hits_normalized = sum(
                1
                for arg in llm_args_nfc
                if conn.execute("SELECT 1 FROM files WHERE path = ?", (unicodedata.normalize("NFC", arg),)).fetchone()
            )
            os_exists_hits = sum(1 for arg in llm_args_nfc if os.path.exists(os.path.join(td, arg)))
        finally:
            conn.close()

    assert dict_hits_nfd == 0, f"Expected 0 dict matches against NFD disk entries, got {dict_hits_nfd}"
    assert sql_hits_nfd == 0, f"Expected 0 SQLite matches against NFD disk entries, got {sql_hits_nfd}"
    assert sql_hits_normalized == 0
    if sys.platform == "darwin":
        assert os_exists_hits == 20, f"Expected APFS os.path.exists illusion 20/20, got {os_exists_hits}"

    print("  ✔ Tier 1 (Stdlib & Live APFS):")
    print(f"    • Prompt UTF-8 bytes (20 filenames only): {bytes_nfc}B (NFC) -> {bytes_nfd}B (NFD, +{(bytes_nfd / bytes_nfc - 1) * 100:.2f}%)")
    print(f"    • Tool-call round-trip (NFC arg vs NFD disk): os.path.exists={os_exists_hits}/20 | Python set/dict={dict_hits_nfd}/20 | SQLite WHERE={sql_hits_nfd}/20")
    print(f"    • Guardrail regex [가-힣]+ match: {rx_nfc}/20 (NFC) -> {rx_nfd}/20 (NFD)")


def resolve_snapshot(hub: Path, model_dir: str) -> Path | None:
    snaps = sorted((hub / model_dir / "snapshots").glob("*"))
    return snaps[-1] if snaps else None


def run_tier2_models_proof() -> None:
    try:
        import torch
        import torch.nn.functional as F
        from tokenizers import Tokenizer
        from transformers import AutoModel, AutoTokenizer
    except ImportError as exc:
        raise RuntimeError(f"Tier 2 requires local transformers/tokenizers/torch: {exc}") from exc

    hub = Path(os.environ.get("HF_HUB_CACHE") or (Path(os.environ.get("HF_HOME", Path.home() / ".cache/huggingface")) / "hub"))
    prompt_nfc = build_agent_prompt("NFC")
    prompt_nfd = build_agent_prompt("NFD")

    # 1. BBPE (Systran/faster-whisper-small) & SentencePiece (mpnet-base-v2)
    bbpe_snap = resolve_snapshot(hub, "models--Systran--faster-whisper-small")
    mp_snap = resolve_snapshot(hub, "models--sentence-transformers--paraphrase-multilingual-mpnet-base-v2")
    deb_snap = resolve_snapshot(hub, "models--deepset--deberta-v3-base-injection")
    if not (bbpe_snap and mp_snap and deb_snap):
        raise RuntimeError(f"Missing cached HF model snapshots under {hub}")

    tok_bbpe = AutoTokenizer.from_pretrained(str(bbpe_snap), local_files_only=True)
    b_nfc = tok_bbpe.encode(prompt_nfc, add_special_tokens=False)
    b_nfd = tok_bbpe.encode(prompt_nfd, add_special_tokens=False)
    b_diff = next((i for i, (a, b) in enumerate(zip(b_nfc, b_nfd)) if a != b), len(b_nfc))
    b_sglang = b_diff / len(b_nfc) * 100.0
    b_vllm = (b_diff // 16) / (len(b_nfc) // 16) * 100.0
    assert len(b_nfc) == 534 and len(b_nfd) == 1710 and b_diff == 31

    tok_mp = AutoTokenizer.from_pretrained(str(mp_snap), local_files_only=True)
    m_nfc = tok_mp.encode(prompt_nfc, add_special_tokens=False)
    m_nfd = tok_mp.encode(prompt_nfd, add_special_tokens=False)
    m_unk_nfc = m_nfc.count(tok_mp.unk_token_id)
    m_unk_nfd = m_nfd.count(tok_mp.unk_token_id)
    m_diff = next((i for i, (a, b) in enumerate(zip(m_nfc, m_nfd)) if a != b), len(m_nfc))
    m_sglang = m_diff / len(m_nfc) * 100.0
    m_vllm = (m_diff // 16) / (len(m_nfc) // 16) * 100.0
    assert len(m_nfc) == 424 and m_unk_nfc == 0
    assert len(m_nfd) == 732 and m_unk_nfd == 62 and m_diff == 29
    assert len(m_nfc) <= 512 < len(m_nfd), "Expected 512-token context overflow on NFD filenames"

    # 2. Raw tokenizer.json serving path (Rust/ONNX DeBERTa-v3)
    raw_tok = Tokenizer.from_file(str(deb_snap / "tokenizer.json"))
    d_nfc = raw_tok.encode(prompt_nfc, add_special_tokens=False).ids
    d_nfd = raw_tok.encode(prompt_nfd, add_special_tokens=False).ids
    unk_id = raw_tok.token_to_id("[UNK]")
    d_unk_nfc = d_nfc.count(unk_id)
    d_unk_nfd = d_nfd.count(unk_id)
    assert len(d_nfc) == 457 and d_unk_nfc == 0
    assert len(d_nfd) == 539 and d_unk_nfd == 139
    assert len(d_nfc) <= 512 < len(d_nfd), "Expected 512-token overflow on raw tokenizer.json"

    # 3. RAG Chunk Header ("Source: <filename>") Embedding Drift & Top-1 Recall
    mod = AutoModel.from_pretrained(str(mp_snap), local_files_only=True)
    mod.eval()

    def embed(texts: list[str]) -> torch.Tensor:
        enc = tok_mp(texts, padding=True, truncation=True, return_tensors="pt")
        with torch.no_grad():
            out = mod(**enc).last_hidden_state
            mask = enc["attention_mask"].unsqueeze(-1).float()
            pooled = (out * mask).sum(1) / mask.sum(1).clamp(min=1e-9)
            return F.normalize(pooled, p=2, dim=1)

    headers_nfc = ["Source: " + unicodedata.normalize("NFC", p) for p in SAMPLE_FILES]
    headers_nfd = ["Source: " + unicodedata.normalize("NFD", p) for p in SAMPLE_FILES]
    e_nfc = embed(headers_nfc)
    e_nfd = embed(headers_nfd)
    self_sims = (e_nfc * e_nfd).sum(dim=1).tolist()
    mean_cos = sum(self_sims) / len(self_sims)
    nfc_vs_nfc_top1 = sum(1 for i in range(len(SAMPLE_FILES)) if int((e_nfc @ e_nfc.T)[i].argmax()) == i)
    nfc_vs_nfd_top1 = sum(1 for i in range(len(SAMPLE_FILES)) if int((e_nfc @ e_nfd.T)[i].argmax()) == i)
    assert mean_cos < 0.90, f"Expected cosine < 0.90, got {mean_cos:.4f}"
    assert nfc_vs_nfc_top1 == 20 and nfc_vs_nfd_top1 == 14, f"Expected 20 -> 14, got {nfc_vs_nfc_top1} -> {nfc_vs_nfd_top1}"

    print("  ✔ Tier 2 (Local Cached Models — Tokenization, KV Cache, 512-Overflow, RAG Header):")
    print(f"    • BBPE (faster-whisper-small) : {len(b_nfc)} -> {len(b_nfd)} tok ({len(b_nfd)/len(b_nfc):.2f}x) | div Token #{b_diff} | SGLang hit {b_sglang:.1f}%, vLLM(16) hit {b_vllm:.1f}%")
    print(f"    • SentencePiece (mpnet-v2)    : {len(m_nfc)} -> {len(m_nfd)} tok ({len(m_nfd)/len(m_nfc):.2f}x, {m_unk_nfd} <unk>, >512 overflow) | div Token #{m_diff} | SGLang {m_sglang:.1f}%, vLLM {m_vllm:.1f}%")
    print(f"    • Raw tokenizer.json (DeBERTa): {len(d_nfc)} ({d_unk_nfc} [UNK]) -> {len(d_nfd)} ({d_unk_nfd} [UNK], >512 overflow)")
    print(f"    • RAG 'Source: <file>' header : cosine 1.0000 -> {mean_cos:.4f} (min={min(self_sims):.4f}) | Top-1 Recall {nfc_vs_nfc_top1}/20 (100%) -> {nfc_vs_nfd_top1}/20 ({nfc_vs_nfd_top1/20*100:.1f}%)")


def main() -> int:
    parser = argparse.ArgumentParser(description="Prove that macOS NFD filenames pollute AI prompts and pipelines.")
    parser.add_argument("--with-models", action="store_true", help="Also run Tier 2 checks on locally cached HF models.")
    args = parser.parse_args()

    print("========================================================================")
    print("  GriveHangulGuard Filename-as-Prompt Proof")
    print("========================================================================")
    run_tier1_stdlib_proof()
    if args.with_models:
        run_tier2_models_proof()
    print("========================================================================")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
