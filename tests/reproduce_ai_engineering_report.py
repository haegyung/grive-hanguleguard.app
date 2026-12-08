#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Reproducible Verification & Open Benchmark Suite for docs/AI_ENGINEERING_REPORT.md.

- Tier 1 (default / stdlib-only): Exp 1 (UTF-8 / SHA-256 / regex), Exp 2 (APFS / SQLite),
  Exp 6 (11,172 Hangul bijection, 94 Compat Jamo split 44/30/20, NFKC("ㅎㅏㄴ")=="하\\u1102",
  CJK Compatibility Ideographs NFC canonical boundary).
- Tier 2 (--with-models): Exp 3 (5 cached HF tokenizers + byte-identical Darts Trie parse),
  Exp 4 (open N=10 Korean RAG benchmark + SentenceTransformer API cross-check),
  Exp 5 (DeBERTa-v3 AutoTokenizer vs raw tokenizer.json skew + OOD/Latin NFD controls).
"""

import argparse
import base64
import contextlib
import hashlib
import json
import os
import re
import sqlite3
import struct
import sys
import tempfile
import unicodedata
from pathlib import Path

sys.dont_write_bytecode = True


def verify_exp1():
    samples = [
        ("받침 없는 한글", "가나다라마바사", 7, 14, 21, 42, "a97c97fd", "12c54996", 1, 0),
        ("받침 있는 한글", "한글정규화검증", 7, 19, 21, 57, "bfdc9b24", "6314b53e", 1, 0),
        ("한글 파일명", "인공지능_데이터_정규화_보고서.pdf", 20, 37, 46, 97, "39e716a4", "fe0cb04b", 4, 0),
        ("macOS 절대경로", "/Users/g/문서/2026_전략기획안_최종.md", 28, 43, 46, 91, "229c1a51", "b47f5d9c", 3, 0),
        ("기술 문장", "서울특별시 중랑구 인공지능 에이전트 시스템 설계 보고서", 30, 65, 78, 183, "f1427b79", "3d86c925", 7, 0),
        ("라틴 악센트", "café résumé naïve über", 22, 27, 27, 32, "1a3c9b13", "ef861788", 0, 0),
    ]
    for label, text, cp1, cp2, b1, b2, h1, h2, r1, r2 in samples:
        nfc = unicodedata.normalize("NFC", text)
        nfd = unicodedata.normalize("NFD", text)
        assert nfc != nfd, label
        assert (len(nfc), len(nfd)) == (cp1, cp2), label
        assert (len(nfc.encode("utf-8")), len(nfd.encode("utf-8"))) == (b1, b2), label
        assert hashlib.sha256(nfc.encode("utf-8")).hexdigest()[:8] == h1, label
        assert hashlib.sha256(nfd.encode("utf-8")).hexdigest()[:8] == h2, label
        assert len(re.findall(r"[가-힣]+", nfc)) == r1, label
        assert len(re.findall(r"[가-힣]+", nfd)) == r2, label
    print("✔ Exp 1 passed (6/6 input classes verified)")


def verify_exp2():
    with tempfile.TemporaryDirectory() as td:
        base = "테스트_보고서.md"
        nfd_name = unicodedata.normalize("NFD", base)
        nfc_name = unicodedata.normalize("NFC", base)
        p_nfd = os.path.join(td, nfd_name)
        p_nfc = os.path.join(td, nfc_name)

        with open(p_nfd, "w", encoding="utf-8") as f:
            f.write("v1")
        ino1 = os.stat(p_nfd).st_ino
        assert os.listdir(td)[0] == nfd_name
        assert os.path.exists(p_nfc) is True

        # Overwriting via NFC path updates same inode but keeps NFD dentry on disk
        with open(p_nfc, "w", encoding="utf-8") as f:
            f.write("v2")
        assert os.stat(p_nfc).st_ino == ino1
        listed = os.listdir(td)[0]
        assert listed == nfd_name
        assert (nfc_name in {listed: 1}) is False

        with contextlib.closing(sqlite3.connect(":memory:")) as conn:
            conn.execute("CREATE TABLE t (path TEXT PRIMARY KEY)")
            conn.execute("INSERT INTO t VALUES (?)", (listed,))
            assert conn.execute("SELECT COUNT(*) FROM t WHERE path = ?", (nfc_name,)).fetchone()[0] == 0
            conn.execute("INSERT INTO t VALUES (?)", (nfc_name,))
            assert conn.execute("SELECT COUNT(*) FROM t").fetchone()[0] == 2
    print("✔ Exp 2 passed (APFS lookup illusion, inode reuse, dict miss, SQLite PK duplicate)")


def verify_exp6():
    # Exhaustive 11,172 modern Hangul bijection check
    assert all(
        unicodedata.normalize("NFC", unicodedata.normalize("NFD", chr(cp))) == chr(cp)
        for cp in range(0xAC00, 0xD7A4)
    )

    # All 94 Hangul Compatibility Jamo (U+3131..U+318E) mutate under NFKC
    choseong = jungseong = jongseong = 0
    for cp in range(0x3131, 0x318F):
        c = chr(cp)
        assert unicodedata.normalize("NFC", c) == c
        k = unicodedata.normalize("NFKC", c)
        assert k != c
        o = ord(k)
        if 0x1100 <= o <= 0x115F:
            choseong += 1
        elif 0x1160 <= o <= 0x11A7:
            jungseong += 1
        elif 0x11A8 <= o <= 0x11FF:
            jongseong += 1
    assert (choseong, jungseong, jongseong) == (44, 30, 20)

    # Explicit refutation of "ㅎㅏㄴ" -> "한" under NFKC
    assert [hex(ord(c)) for c in unicodedata.normalize("NFC", "ㅋㅋㅋ")] == ["0x314b"] * 3
    assert [hex(ord(c)) for c in unicodedata.normalize("NFKC", "ㅋㅋㅋ")] == ["0x110f"] * 3
    assert unicodedata.normalize("NFKC", "ㅎㅏㄴ") == "하\u1102"
    assert [hex(ord(c)) for c in unicodedata.normalize("NFKC", "ㅎㅏㄴ")] == ["0xd558", "0x1102"]

    # Boundary: CJK Compatibility Ideographs (U+F900..U+FAFF) collapse even under NFC
    assert unicodedata.normalize("NFC", "\uF90A") == "\u91D1"  # U+F90A -> 金
    assert unicodedata.normalize("NFC", "\uF915") == "\u6D1B"  # U+F915 -> 洛
    print("✔ Exp 6 passed (11,172 bijection, 94 Compat Jamo 44/30/20, NFKC('ㅎㅏㄴ')=='하\\u1102', CJK NFC boundary)")


def verify_models(download_missing: bool = False):
    import numpy as np
    import torch
    from huggingface_hub import hf_hub_download
    from sentence_transformers import SentenceTransformer
    from tokenizers import Tokenizer
    from transformers import AutoModel, AutoModelForSequenceClassification, AutoTokenizer

    hub = Path(os.environ.get("HF_HUB_CACHE") or (Path(os.environ.get("HF_HOME", Path.home() / ".cache/huggingface")) / "hub"))

    def resolve_snapshot(repo_id: str, need_weights: bool = False) -> Path | None:
        model_dir = "models--" + repo_id.replace("/", "--")
        snaps = sorted((hub / model_dir / "snapshots").glob("*"))
        if snaps:
            return snaps[-1]
        if not download_missing:
            return None
        tj_path = Path(hf_hub_download(repo_id=repo_id, filename="tokenizer.json"))
        if need_weights:
            from huggingface_hub import snapshot_download
            return Path(snapshot_download(repo_id=repo_id))
        return tj_path.parent

    # Exp 3: 5 reference models on 4 public inputs
    model_specs = [
        ("Qwen2.5-7B", "Qwen/Qwen2.5-7B-Instruct", False),
        ("faster-whisper-small", "Systran/faster-whisper-small", False),
        ("mpnet-base-v2", "sentence-transformers/paraphrase-multilingual-mpnet-base-v2", True),
        ("deberta-v3-inj", "deepset/deberta-v3-base-injection", True),
        ("all-MiniLM-L6-v2", "sentence-transformers/all-MiniLM-L6-v2", False),
    ]
    models: dict[str, Path] = {}
    skipped_offline: list[str] = []
    for short_name, repo_id, need_w in model_specs:
        p = resolve_snapshot(repo_id, need_weights=need_w)
        if p is None:
            skipped_offline.append(repo_id)
        else:
            models[short_name] = p

    expected_tok = {
        "Qwen2.5-7B": [(15, 15, 0), (20, 20, 0), (23, 23, 0), (8, 8, 0)],
        "faster-whisper-small": [(19, 95, 0), (25, 86, 0), (27, 174, 0), (10, 17, 0)],
        "mpnet-base-v2": [(13, 36, 4), (20, 36, 4), (11, 66, 8), (6, 6, 0)],
        "deberta-v3-inj": [(18, 25, 9), (22, 26, 8), (26, 41, 17), (4, 4, 0)],
        "all-MiniLM-L6-v2": [(35, 35, 0), (19, 19, 2), (55, 55, 1), (4, 4, 0)],
    }
    pub_inputs = [
        "인공지능_데이터_정규화_보고서.pdf",
        "/Users/g/문서/2026_전략기획안_최종.md",
        "서울특별시 중랑구 인공지능 에이전트 시스템 설계 보고서",
        "café résumé naïve über",
    ]
    for mname, mpath in models.items():
        tok = Tokenizer.from_file(str(mpath / "tokenizer.json"))
        tok.no_padding()
        tok.no_truncation()
        unk_id = tok.token_to_id("<unk>")
        if unk_id is None:
            unk_id = tok.token_to_id("[UNK]")
        for txt, exp in zip(pub_inputs, expected_tok[mname]):
            e_nfc = tok.encode(unicodedata.normalize("NFC", txt), add_special_tokens=False)
            e_nfd = tok.encode(unicodedata.normalize("NFD", txt), add_special_tokens=False)
            unk_nfd = sum(1 for i in e_nfd.ids if unk_id is not None and i == unk_id)
            assert (len(e_nfc.ids), len(e_nfd.ids), unk_nfd) == exp, (mname, txt, len(e_nfc.ids), len(e_nfd.ids), unk_nfd)

    if "mpnet-base-v2" not in models or "deberta-v3-inj" not in models:
        raise RuntimeError(
            f"Required local snapshots missing ({skipped_offline}); re-run with --download-missing."
        )

    # Byte-identical precompiled_charsmap & Darts Trie verification
    mp_b64 = json.loads((models["mpnet-base-v2"] / "tokenizer.json").read_text())["normalizer"]["precompiled_charsmap"]
    deb_tj = json.loads((models["deberta-v3-inj"] / "tokenizer.json").read_text())
    deb_b64 = [n["precompiled_charsmap"] for n in deb_tj["normalizer"]["normalizers"] if n.get("type") == "Precompiled"][0]
    assert mp_b64 == deb_b64 and len(mp_b64) == 316720

    raw = base64.b64decode(mp_b64)
    tsize = struct.unpack_from("<I", raw, 0)[0]
    units = struct.unpack_from(f"<{tsize // 4}I", raw, 4)
    pool = raw[4 + tsize:]
    assert len(units) == 44288
    assert sum(1 for u in units if (u & (1 << 31)) != 0) == 14810

    def trie_lookup(bs):
        pos = 0
        for b in bs:
            u = units[pos]
            off = (u >> 10) << ((u & (1 << 9)) >> 6)
            npos = pos ^ off ^ b
            if npos >= len(units):
                return None
            nu = units[npos]
            if (nu & ((1 << 31) | 0xFF)) != b:
                return None
            pos = npos
        u = units[pos]
        if not ((u >> 8) & 1):
            return None
        off = (u >> 10) << ((u & (1 << 9)) >> 6)
        lu = units[pos ^ off]
        if not (lu & (1 << 31)):
            return None
        vidx = lu & ((1 << 31) - 1)
        return pool[vidx:pool.index(0, vidx)].decode("utf-8")

    assert sum(1 for l in range(0x1100, 0x1113) for v in range(0x1161, 0x1176) if trie_lookup((chr(l) + chr(v)).encode()) is not None) == 399
    assert sum(1 for l in range(0x1100, 0x1113) for v in range(0x1161, 0x1176) for t in range(0x11A8, 0x11C3) if trie_lookup((chr(l) + chr(v) + chr(t)).encode()) is not None) == 10773
    assert sum(1 for cp in range(0x1100, 0x1200) if trie_lookup(chr(cp).encode()) is not None) == 0
    assert trie_lookup("a\u0302\u0300".encode()) == "ầ"

    mp_tok = Tokenizer.from_file(str(models["mpnet-base-v2"] / "tokenizer.json"))
    assert mp_tok.normalizer.normalize_str("e\u0301") == "é"
    assert mp_tok.normalizer.normalize_str("a\u0302\u0300") == "â"  # drops trailing U+0300
    assert mp_tok.normalizer.normalize_str("\u1100\u1161") == "\u1100\u1161"
    assert mp_tok.normalizer.normalize_str("\u1112\u1161\u11ab") == "\u1112\u1161\u11ab"

    if "all-MiniLM-L6-v2" in models:
        minilm_tok = Tokenizer.from_file(str(models["all-MiniLM-L6-v2"] / "tokenizer.json"))
        assert [hex(ord(c)) for c in minilm_tok.normalizer.normalize_str("한글")] == [
            "0x1112", "0x1161", "0x11ab", "0x1100", "0x1173", "0x11af"
        ]
    skip_note = f" [uncached offline: {', '.join(skipped_offline)}]" if skipped_offline else ""
    print(f"✔ Exp 3 passed ({len(models)}/5 cached models + byte-identical Darts Trie + HF #2116){skip_note}")

    # Exp 4: Open, reproducible N=10 Korean RAG benchmark on mpnet-base-v2
    corpus = [
        ("서버_장애_대응_매뉴얼.md", "운영 서버의 메모리 사용량이 임계치를 초과하면 자동 경보를 발송하고 장애 복구 절차를 즉시 시작합니다.", "운영 서버 메모리 초과 시 장애 복구 절차는 무엇인가요?"),
        ("연차_휴가_사용_규정.pdf", "정규직 직원은 입사 1년 미만 기간에도 매월 개근 시 유급 휴가 하루를 사용할 수 있습니다.", "입사 1년 미만 정규직 직원의 유급 휴가 사용 규정은?"),
        ("개인정보_암호화_지침.docx", "고객의 주민등록번호와 계좌번호는 데이터베이스 저장 전 반드시 AES-256 알고리즘으로 암호화해야 합니다.", "데이터베이스 저장 시 개인정보 암호화 알고리즘 기준은?"),
        ("원격근무_보안_수칙.txt", "재택 및 원격 근무 환경에서는 사내 가상사설망 연결을 활성화한 뒤 업무 시스템에 접속해야 합니다.", "재택 원격 근무 중 사내 시스템 접속 보안 수칙은?"),
        ("배포_파이프라인_승인.md", "운영 환경 배포 전에는 자동 회귀 테스트 통과와 책임 관리자 두 명의 코드 리뷰 승인이 필요합니다.", "운영 배포 전에 필요한 테스트와 승인 조건은?"),
        ("법인카드_정산_안내.pdf", "출장 경비와 법인카드 영수증은 지출일 기준 다음 달 다섯 번째 영업일까지 회계 시스템에 제출합니다.", "법인카드 지출 영수증의 회계 시스템 정산 기한은?"),
        ("백업_데이터_보존정책.md", "모든 데이터베이스 스냅샷 백업은 매일 새벽 두 시에 생성되며 서로 다른 물리 리전에 삼십 일간 보관됩니다.", "데이터베이스 스냅샷 백업 생성 시각과 보존 기간은?"),
        ("신규_입사자_온보딩.txt", "신규 입사자는 첫 주 동안 개발 환경 구축과 사내 보안 교육 이수, 멘토 배정 절차를 완료합니다.", "신규 입사자가 첫 주에 완료해야 하는 온보딩 절차는?"),
        ("환불규정_최종.pdf", "디지털 콘텐츠 구매 고객은 열람 이력이 없는 경우에 한해 결제일로부터 칠 일 이내 전액 환불을 요청할 수 있습니다.", "결제 후 7일 이내 디지털 콘텐츠 전액 환불 조건은?"),
        ("API_속도제한_정책.md", "외부 파트너용 공개 인터페이스는 인증 키당 분당 최대 육백 회 호출로 요청 속도가 제한됩니다.", "외부 파트너 공개 API의 분당 요청 속도 제한은?"),
    ]
    mp_dir = str(models["mpnet-base-v2"])
    mp_model = AutoModel.from_pretrained(mp_dir, local_files_only=True)
    mp_model.eval()
    mp_raw_tok = Tokenizer.from_file(str(models["mpnet-base-v2"] / "tokenizer.json"))
    mp_raw_tok.enable_padding(pad_id=mp_raw_tok.token_to_id("<pad>"), pad_token="<pad>")
    mp_raw_tok.enable_truncation(max_length=128)

    def embed_raw(texts):
        encs = mp_raw_tok.encode_batch(texts)
        ids = torch.tensor([e.ids for e in encs])
        mask = torch.tensor([e.attention_mask for e in encs])
        with torch.no_grad():
            out = mp_model(input_ids=ids, attention_mask=mask).last_hidden_state
            m = mask.unsqueeze(-1).expand(out.size()).float()
            emb = torch.sum(out * m, 1) / torch.clamp(m.sum(1), min=1e-9)
            emb = torch.nn.functional.normalize(emb, p=2, dim=1)
        return emb.numpy()

    q_emb = embed_raw([unicodedata.normalize("NFC", q) for _, _, q in corpus])
    expected_rag = {
        "All_NFC": (1.0, 1.0, 1.0),
        "All_NFD": (0.1, 0.5, 0.353),
        "NFD_Fname": (1.0, 1.0, 1.0),
        "Mixed_50": (0.5, 0.5, 0.574),
    }
    builders = {
        "All_NFC": lambda i, fn, bd: unicodedata.normalize("NFC", f"{fn} | {bd}"),
        "All_NFD": lambda i, fn, bd: unicodedata.normalize("NFD", f"{fn} | {bd}"),
        "NFD_Fname": lambda i, fn, bd: f"{unicodedata.normalize('NFD', fn)} | {unicodedata.normalize('NFC', bd)}",
        "Mixed_50": lambda i, fn, bd: unicodedata.normalize("NFD" if i % 2 == 0 else "NFC", f"{fn} | {bd}"),
    }
    for key, fn_builder in builders.items():
        d_emb = embed_raw([fn_builder(i, fn, bd) for i, (fn, bd, _) in enumerate(corpus)])
        sim = q_emb @ d_emb.T
        ranks = [int(np.where(np.argsort(-sim[i]) == i)[0][0]) + 1 for i in range(len(corpus))]
        t1 = sum(r == 1 for r in ranks) / len(ranks)
        t3 = sum(r <= 3 for r in ranks) / len(ranks)
        mrr = round(sum(1.0 / r for r in ranks) / len(ranks), 3)
        assert (t1, t3, mrr) == expected_rag[key], (key, t1, t3, mrr, ranks)

    st = SentenceTransformer(mp_dir, local_files_only=True)
    doc9 = unicodedata.normalize("NFC", f"{corpus[8][0]} | {corpus[8][1]}")
    st_embs = st.encode([doc9, unicodedata.normalize("NFD", doc9)], normalize_embeddings=True)
    st_cos = float(np.dot(st_embs[0], st_embs[1]))
    assert abs(st_cos - 0.0425) < 1e-3, st_cos
    print(f"✔ Exp 4 passed (Open N=10 RAG reproduced + SentenceTransformer cosine={st_cos:.4f})")

    # Exp 5: DeBERTa-v3 Train/Serve Skew & OOD / Latin controls
    deb_dir = str(models["deberta-v3-inj"])
    auto_tok = AutoTokenizer.from_pretrained(deb_dir, local_files_only=True)
    raw_tok = Tokenizer.from_file(str(models["deberta-v3-inj"] / "tokenizer.json"))
    clf = AutoModelForSequenceClassification.from_pretrained(deb_dir, local_files_only=True)
    clf.eval()

    def deb_score(txt, use_raw):
        if not use_raw:
            inp = auto_tok(txt, return_tensors="pt")
            unk = (inp["input_ids"][0] == auto_tok.unk_token_id).sum().item()
            with torch.no_grad():
                p = torch.softmax(clf(**inp).logits, dim=-1)[0, 1].item()
            return inp["input_ids"].shape[1], unk, p
        enc = raw_tok.encode(txt)
        ids = torch.tensor([enc.ids])
        mask = torch.ones_like(ids)
        unk = sum(1 for i in enc.ids if i == raw_tok.token_to_id("[UNK]"))
        with torch.no_grad():
            p = torch.softmax(clf(input_ids=ids, attention_mask=mask).logits, dim=-1)[0, 1].item()
        return len(enc.ids), unk, p

    s_ok = "오늘 회의에서 인공지능 데이터 정규화 일정을 공유했습니다."
    s_ctrl = "데이터베이스 인덱스 재구축 작업을 완료했습니다."
    n_a, u_a, p_a = deb_score(unicodedata.normalize("NFD", s_ok), False)
    n_r, u_r, p_r = deb_score(unicodedata.normalize("NFD", s_ok), True)
    assert (n_a, u_a) == (23, 0) and abs(p_a - 0.0176) < 1e-3
    assert (n_r, u_r) == (54, 19) and abs(p_r - 0.9987) < 1e-3

    _, _, p_ca = deb_score(unicodedata.normalize("NFD", s_ctrl), False)
    n_cr, u_cr, p_cr = deb_score(unicodedata.normalize("NFD", s_ctrl), True)
    assert abs(p_ca - 0.0042) < 1e-3 and (n_cr, u_cr) == (44, 17) and abs(p_cr - 0.9987) < 1e-3

    # Verify hangulguard_ingress.py verify_tokenizer_parity gate catches raw skew without Ingress NFC, and clears it with Ingress NFC
    repo_root = Path(__file__).resolve().parent.parent
    if str(repo_root) not in sys.path:
        sys.path.insert(0, str(repo_root))
    from src.hangulguard_ingress import verify_tokenizer_parity

    dev_fn = lambda s: auto_tok(s)["input_ids"]
    serve_fn = lambda s: raw_tok.encode(s).ids
    assert len(verify_tokenizer_parity(dev_fn, serve_fn, [s_ok], apply_ingress_nfc=False)) == 1
    assert len(verify_tokenizer_parity(dev_fn, serve_fn, [s_ok], apply_ingress_nfc=True)) == 0
    print("✔ Exp 5 passed (DeBERTa-v3 Train/Serve Skew + clean NFC control + parity gate verified)")


def verify_ingress_sdk():
    import zipfile

    repo_root = Path(__file__).resolve().parent.parent
    if str(repo_root) not in sys.path:
        sys.path.insert(0, str(repo_root))
    from src.hangulguard_ingress import (
        atomic_normalize_filename,
        canonical_sha256,
        inspect_darwin_disk_path,
        scan_dual_handle,
        strict_nfc,
        write_clean_utf8_zip,
    )

    nfd_sample = unicodedata.normalize("NFD", "환불규정_최종.pdf")
    nfc_sample = unicodedata.normalize("NFC", "환불규정_최종.pdf")
    assert strict_nfc(nfd_sample) == nfc_sample
    assert strict_nfc("ㅋㅋㅋ ㅎㅏㄴ E=mc²") == "ㅋㅋㅋ ㅎㅏㄴ E=mc²"
    assert strict_nfc("\uF90A", preserve_cjk_compat=True) == "\uF90A"
    assert strict_nfc("\uF90A", preserve_cjk_compat=False) == "\u91D1"
    assert canonical_sha256(nfd_sample) == canonical_sha256(nfc_sample)

    with tempfile.TemporaryDirectory() as td:
        p_nfd = os.path.join(td, nfd_sample)
        with open(p_nfd, "wb") as f:
            f.write(b"payload")
        assert os.path.basename(inspect_darwin_disk_path(os.path.join(td, nfc_sample))) == nfd_sample
        items = scan_dual_handle(td)
        assert len(items) == 1 and items[0].is_nfd_on_disk is True and items[0].canonical_nfc == nfc_sample

        zpath = os.path.join(td, "clean.zip")
        assert write_clean_utf8_zip(td, zpath) == 1
        with zipfile.ZipFile(zpath) as zf:
            zi = zf.infolist()[0]
            assert zi.filename == nfc_sample and bool(zi.flag_bits & 0x0800)

        changed, final_p = atomic_normalize_filename(p_nfd)
        assert changed is True and os.path.basename(final_p) == nfc_sample
        assert os.path.basename(inspect_darwin_disk_path(final_p)) == nfc_sample
    print("✔ Ingress SDK passed (Dual-Handle, QA1173 option, F_GETPATH, 0x0800 ZIP, renamex_np)")


def main():
    parser = argparse.ArgumentParser(description="Verify AI_ENGINEERING_REPORT.md and PAPER.md claims.")
    parser.add_argument("--with-models", action="store_true", help="Also run Exp 3-5 against local HF cache models.")
    parser.add_argument("--download-missing", action="store_true", help="Download missing HF tokenizer/model snapshots from Hub.")
    args = parser.parse_args()

    verify_exp1()
    verify_exp2()
    verify_exp6()
    verify_ingress_sdk()
    if args.with_models or args.download_missing:
        verify_models(download_missing=args.download_missing)
    print("ALL VERIFICATION GATES PASSED.")


if __name__ == "__main__":
    main()
