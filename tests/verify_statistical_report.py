#!/usr/bin/env python3
"""Self-contained zero-dependency statistical verifier for GriveHangulGuard."""

import sys

sys.dont_write_bytecode = True

import hashlib
import json
import math
import os
import unicodedata

Z_95 = 1.959963984540054


def log_choose(n: int, k: int) -> float:
    if k < 0 or k > n:
        return -math.inf
    return math.lgamma(n + 1) - math.lgamma(k + 1) - math.lgamma(n - k + 1)


def hypergeom_pmf(k: int, N: int, K: int, n: int) -> float:
    return math.exp(log_choose(K, k) + log_choose(N - K, n - k) - log_choose(N, n))


def fisher_exact_two_sided(a: int, b: int, c: int, d: int) -> float:
    N = a + b + c + d
    K = a + c
    n = a + b
    p_obs = hypergeom_pmf(a, N, K, n)
    k_min = max(0, n - (N - K))
    k_max = min(n, K)
    p_two = 0.0
    for k in range(k_min, k_max + 1):
        pk = hypergeom_pmf(k, N, K, n)
        if pk <= p_obs * (1.0 + 1e-12):
            p_two += pk
    return min(1.0, p_two)


def fisher_exact_log10_one_tail(a: int, b: int, c: int, d: int) -> float:
    assert c == 0, "closed-form extreme tail requires c == 0"
    N = a + b + c + d
    K = a + c
    n = a + b
    ln_p = log_choose(K, a) + log_choose(N - K, n - a) - log_choose(N, n)
    return ln_p / math.log(10.0)


def wilson_ci(k: int, n: int, z: float = Z_95) -> tuple[float, float]:
    if n == 0:
        return (0.0, 0.0)
    p = k / n
    denom = 1.0 + (z * z) / n
    center = (p + (z * z) / (2.0 * n)) / denom
    half = (z / denom) * math.sqrt((p * (1.0 - p) / n) + (z * z) / (4.0 * n * n))
    return (max(0.0, center - half), min(1.0, center + half))


def two_prop_z(a: int, n1: int, c: int, n2: int) -> tuple[float, float]:
    p1 = a / n1
    p2 = c / n2
    p = (a + c) / (n1 + n2)
    if p <= 0.0 or p >= 1.0:
        return (0.0, 1.0)
    se = math.sqrt(p * (1.0 - p) * (1.0 / n1 + 1.0 / n2))
    z = (p1 - p2) / se
    pval = math.erfc(abs(z) / math.sqrt(2.0))
    return (z, pval)


def odds_ratio_ci(a: int, b: int, c: int, d: int) -> tuple[float, float, float, bool]:
    corr = a == 0 or b == 0 or c == 0 or d == 0
    aa, bb, cc, dd = (
        (a + 0.5, b + 0.5, c + 0.5, d + 0.5) if corr else (float(a), float(b), float(c), float(d))
    )
    or_val = (aa * dd) / (bb * cc)
    se_ln = math.sqrt(1.0 / aa + 1.0 / bb + 1.0 / cc + 1.0 / dd)
    lo = math.exp(math.log(or_val) - Z_95 * se_ln)
    hi = math.exp(math.log(or_val) + Z_95 * se_ln)
    return (or_val, lo, hi, corr)


def cmh_stratified(strata: list[tuple[int, int, int, int]]) -> tuple[float, float, float]:
    num = 0.0
    var = 0.0
    or_num = 0.0
    or_den = 0.0
    for a, b, c, d in strata:
        N = a + b + c + d
        num += a - ((a + b) * (a + c)) / N
        var += ((a + b) * (c + d) * (a + c) * (b + d)) / (N * N * (N - 1))
        or_num += (a * d) / N
        or_den += (b * c) / N
    chi2_yates = ((abs(num) - 0.5) ** 2) / var
    p_cmh = math.erfc(math.sqrt(chi2_yates / 2.0))
    common_or = (or_num / or_den) if or_den > 0.0 else math.inf
    return (chi2_yates, p_cmh, common_or)


def assert_close(actual: float, expected: float, rel_tol: float = 1e-3, abs_tol: float = 1e-4, label: str = "") -> None:
    diff = abs(actual - expected)
    limit = max(abs_tol, rel_tol * abs(expected))
    if diff > limit:
        raise AssertionError(f"{label}: actual={actual:.8g}, expected={expected:.8g}, diff={diff:.8g} > limit={limit:.8g}")


def main() -> int:
    repo_root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    receipt_path = os.path.join(repo_root, "docs", "assets", "statistical_verification_receipt.json")
    with open(receipt_path, "rb") as f:
        raw_bytes = f.read()
    sha256_hex = hashlib.sha256(raw_bytes).hexdigest()
    data = json.loads(raw_bytes.decode("utf-8"))

    # NFC integrity check across the receipt itself
    text_str = raw_bytes.decode("utf-8")
    assert text_str == unicodedata.normalize("NFC", text_str), "Receipt contains non-NFC characters"

    # Ledger arithmetic checks
    ov = data["audit_ledger_overview"]
    ar = ov["audit_records_by_source_and_status"]
    assert sum(ar.values()) == ov["total_audit_records"] == 3101

    h1 = data["h1_filesystem_idempotence"]["domains"]
    domain_sum = 0
    for dom in h1:
        pre = dom["pre_sweep"]
        post1 = dom["post_sweeps"][0]
        cum_post_n = sum(s["scanned"] for s in dom["post_sweeps"])
        cum_post_k = sum(s["converted"] for s in dom["post_sweeps"])
        assert cum_post_n == dom["post_cumulative_scanned"]
        assert cum_post_k == dom["post_cumulative_converted"] == 0
        domain_sum += pre["scanned"] + cum_post_n

        pre_ci = wilson_ci(pre["converted"], pre["scanned"])
        post_ci = wilson_ci(post1["converted"], post1["scanned"])
        assert_close(pre["converted"] / pre["scanned"] * 100.0, pre["rate_pct"], label=f"{dom['id']} pre rate")
        assert_close(pre_ci[0] * 100.0, pre["wilson_95ci_pct"][0], label=f"{dom['id']} pre ci lo")
        assert_close(pre_ci[1] * 100.0, pre["wilson_95ci_pct"][1], label=f"{dom['id']} pre ci hi")
        assert_close(post_ci[1] * 100.0, post1["wilson_95ci_pct"][1], label=f"{dom['id']} post ci hi")

        z, pz = two_prop_z(pre["converted"], pre["scanned"], post1["converted"], post1["scanned"])
        or_v, or_lo, or_hi, _ = odds_ratio_ci(
            pre["converted"], pre["scanned"] - pre["converted"], post1["converted"], post1["scanned"] - post1["converted"]
        )
        st = dom["stats_pre_vs_post1"]
        assert_close(z, st["two_prop_z"], label=f"{dom['id']} z")
        assert_close(or_v, st["odds_ratio_haldane"], label=f"{dom['id']} OR")
        assert_close(or_lo, st["odds_ratio_95ci"][0], label=f"{dom['id']} OR lo")
        assert_close(or_hi, st["odds_ratio_95ci"][1], label=f"{dom['id']} OR hi")
        if "p_fisher_two_sided" in st:
            pf = fisher_exact_two_sided(
                pre["converted"], pre["scanned"] - pre["converted"], post1["converted"], post1["scanned"] - post1["converted"]
            )
            assert_close(pf, st["p_fisher_two_sided"], rel_tol=1e-2, abs_tol=1e-30, label=f"{dom['id']} p_fisher")
        else:
            log10_p = fisher_exact_log10_one_tail(
                pre["converted"], pre["scanned"] - pre["converted"], post1["converted"], post1["scanned"] - post1["converted"]
            )
            assert_close(log10_p, st["log10_p_fisher_one_tail"], label=f"{dom['id']} log10 p_fisher")
    assert domain_sum == ov["total_full_domain_entry_checks_10_sweeps"] == 7069577

    # H2 2x2 selectivity check
    h2 = data["h2_within_directory_selectivity"]
    cm = h2["confusion_matrix"]
    tp, fn, fp, tn = (
        cm["tp_pre_nfd_converted"],
        cm["fn_pre_nfd_missed"],
        cm["fp_pre_nfc_rewritten"],
        cm["tn_pre_nfc_untouched_ctime_preserved"],
    )
    assert tp + fn + fp + tn == h2["hangul_entries"] == 82
    p_h2 = fisher_exact_two_sided(tp, fp, fn, tn)
    assert_close(p_h2, h2["metrics"]["p_fisher_exact"], rel_tol=1e-2, abs_tol=1e-12, label="H2 p_fisher")
    sens_ci = wilson_ci(tp, tp + fn)
    spec_ci = wilson_ci(tn, fp + tn)
    assert_close(sens_ci[0] * 100.0, h2["metrics"]["sensitivity_wilson_95ci_pct"][0], label="H2 sens lo")
    assert_close(spec_ci[0] * 100.0, h2["metrics"]["specificity_wilson_95ci_pct"][0], label="H2 spec lo")

    # H3 byte compression check
    h3 = data["h3_byte_compression_and_realtime_interception"]
    assert sum(h3["breakdown"].values()) == h3["filename_repairs_count"] == 3040
    saved = h3["total_original_utf8_bytes"] - h3["total_target_utf8_bytes"]
    assert saved == h3["total_saved_bytes"] == 97803
    assert_close(saved / h3["total_original_utf8_bytes"] * 100.0, h3["aggregate_reduction_pct"], label="H3 agg pct")

    # H4 multi-agent stratified check
    h4 = data["h4_multi_agent_session_impact"]
    strata_nfd: list[tuple[int, int, int, int]] = []
    strata_err: list[tuple[int, int, int, int]] = []
    sum_t1 = sum_h1 = sum_n1 = sum_e1 = 0
    sum_t2 = sum_h2 = sum_n2 = sum_e2 = 0
    for s in h4["strata"]:
        p1, p2 = s["pre"], s["post"]
        sum_t1 += p1["total_turns"]
        sum_h1 += p1["hangul_turns"]
        sum_n1 += p1["nfd_exposed_turns"]
        sum_e1 += p1["nfd_error_turns"]
        sum_t2 += p2["total_turns"]
        sum_h2 += p2["hangul_turns"]
        sum_n2 += p2["nfd_exposed_turns"]
        sum_e2 += p2["nfd_error_turns"]

        strata_nfd.append((p1["nfd_exposed_turns"], p1["hangul_turns"] - p1["nfd_exposed_turns"], p2["nfd_exposed_turns"], p2["hangul_turns"] - p2["nfd_exposed_turns"]))
        strata_err.append((p1["nfd_error_turns"], p1["hangul_turns"] - p1["nfd_error_turns"], p2["nfd_error_turns"], p2["hangul_turns"] - p2["nfd_error_turns"]))

        pf_nfd = fisher_exact_two_sided(
            p1["nfd_exposed_turns"], p1["hangul_turns"] - p1["nfd_exposed_turns"], p2["nfd_exposed_turns"], p2["hangul_turns"] - p2["nfd_exposed_turns"]
        )
        assert_close(pf_nfd, s["tests_nfd"]["p_fisher_two_sided"], rel_tol=1e-2, abs_tol=1e-30, label=f"{s['agent']} p_fisher")

    pool = h4["pooled_and_stratified"]
    assert sum_t1 == pool["pre"]["total_turns"] == 108844
    assert sum_t2 == pool["post"]["total_turns"] == 13563
    assert sum_t1 + sum_t2 == h4["total_turns_audited"] == 122407
    assert sum_h1 == pool["pre"]["hangul_turns"] == 26101
    assert sum_h2 == pool["post"]["hangul_turns"] == 4403
    assert sum_h1 + sum_h2 == h4["total_hangul_turns_audited"] == 30504
    assert sum_n1 == pool["pre"]["nfd_exposed_turns"] == 671
    assert sum_n2 == pool["post"]["nfd_exposed_turns"] == 18
    assert sum_e1 == pool["pre"]["nfd_error_turns"] == 42
    assert sum_e2 == pool["post"]["nfd_error_turns"] == 0

    z_pool, pz_pool = two_prop_z(sum_n1, sum_h1, sum_n2, sum_h2)
    pf_pool = fisher_exact_two_sided(sum_n1, sum_h1 - sum_n1, sum_n2, sum_h2 - sum_n2)
    or_pool, or_lo, or_hi, _ = odds_ratio_ci(sum_n1, sum_h1 - sum_n1, sum_n2, sum_h2 - sum_n2)
    assert_close(z_pool, pool["pooled_nfd_tests"]["two_prop_z"], label="Pooled z")
    assert_close(pf_pool, pool["pooled_nfd_tests"]["p_fisher_two_sided"], rel_tol=1e-2, abs_tol=1e-30, label="Pooled p_fisher")
    assert_close(or_pool, pool["pooled_nfd_tests"]["or_pre_vs_post"], label="Pooled OR")
    assert_close(or_lo, pool["pooled_nfd_tests"]["or_95ci"][0], label="Pooled OR lo")
    assert_close(or_hi, pool["pooled_nfd_tests"]["or_95ci"][1], label="Pooled OR hi")

    pf_err_h = fisher_exact_two_sided(sum_e1, sum_h1 - sum_e1, sum_e2, sum_h2 - sum_e2)
    pf_err_t = fisher_exact_two_sided(sum_e1, sum_t1 - sum_e1, sum_e2, sum_t2 - sum_e2)
    assert_close(pf_err_h, pool["pooled_error_tests"]["p_fisher_hangul"], rel_tol=1e-2, abs_tol=1e-6, label="Error p_fisher_hangul")
    assert_close(pf_err_t, pool["pooled_error_tests"]["p_fisher_all_turns"], rel_tol=1e-2, abs_tol=1e-6, label="Error p_fisher_all_turns")

    chi2_nfd, p_cmh_nfd, or_mh = cmh_stratified(strata_nfd)
    assert_close(chi2_nfd, pool["cmh_stratified_nfd"]["chi2_yates"], label="CMH NFD chi2")
    assert_close(p_cmh_nfd, pool["cmh_stratified_nfd"]["p_cmh"], rel_tol=1e-2, abs_tol=1e-24, label="CMH NFD p")
    assert_close(or_mh, pool["cmh_stratified_nfd"]["common_or_mh_pre_vs_post"], label="CMH OR_MH")

    chi2_err, p_cmh_err, _ = cmh_stratified(strata_err)
    assert_close(chi2_err, pool["cmh_stratified_error"]["chi2_yates"], label="CMH Err chi2")
    assert_close(p_cmh_err, pool["cmh_stratified_error"]["p_cmh"], rel_tol=1e-2, abs_tol=1e-5, label="CMH Err p")

    # Residual taxonomy sum check
    res = data["residual_post_intervention_taxonomy"]
    assert sum(c["count"] for c in res["categories"]) == res["total_residual_nfd_turns"] == sum_n2 == 18
    assert res["in_scope_local_apfs_misses"] == 0

    print("========================================================================")
    print("  GriveHangulGuard Statistical Verification Receipt Audit: PASS")
    print(f"  Receipt SHA-256 : {sha256_hex}")
    print(f"  H1 Domains (10) : {domain_sum:,} cumulative full-domain sweeps -> 0 post-rewrites")
    print(f"  H2 Selectivity  : TP={tp}, FN={fn}, FP={fp}, TN={tn} (Fisher p={p_h2:.4e})")
    print(f"  H3 Compression  : {h3['filename_repairs_count']:,} repairs, {saved:,}B saved (-{h3['aggregate_reduction_pct']:.2f}%)")
    print(f"  H4 NFD Exposure : {sum_n1}/{sum_h1} (2.571%) -> {sum_n2}/{sum_h2} (0.409%), RRR=-84.10%, Fisher p={pf_pool:.3e}, CMH chi2={chi2_nfd:.2f} (p={p_cmh_nfd:.3e})")
    print(f"  H4 Error Drops  : {sum_e1}/{sum_h1} (0.161%) -> {sum_e2}/{sum_h2} (0.000%), Fisher p={pf_err_h:.4e}, CMH chi2={chi2_err:.2f} (p={p_cmh_err:.4e})")
    print("========================================================================")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
