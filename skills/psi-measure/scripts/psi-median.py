#!/usr/bin/env python3
"""Summarize repeated PageSpeed Insights runs into medians.

Each line of RUNS is the JSON that extract-report.js returns for one
pagespeed.web.dev analysis (both form factors). Blank lines and lines starting
with "#" are ignored.

Usage:
  psi-median.py RUNS.jsonl [--baseline BEFORE.jsonl] [--format md|json]
                [--lang ja|en] [--spread N]

The median is the lower median (statistics.median_low), so every number shown
was actually observed in one of the runs. Each metric is taken independently;
a metric that could not be read in every run is warned about, with the number
of runs behind its median (also "metricRuns" in the JSON output).
The "median run" is the run whose performance score is that median; its report
link is printed so its diagnostics can be read.

Runs that cannot be independent measurements are left out with a warning: a
run with an error, a repeated reportPath, and a run whose twelve values (score
and five metrics for both form factors) all equal an earlier kept run's while
their capturedAt are less than 60 seconds apart (or either is missing). PSI has
been seen to answer a re-analysis started right after the previous one with
the previous result under a new report path and a capture time 42 seconds
later, so the path alone does not catch it; independent runs in the same
data were at least 80 seconds apart. Equal values captured 60 seconds or more
apart are kept with a warning: the displayed values are rounded, so a fast,
stable site can repeat all twelve. A reuse after the documented 40-second
pause would also be that far apart, so it only gets the warning too. A
capturedAt that is not "YYYY/M/D H:MM:SS" is compared as a string. Runs with
a value that is not a number (one form factor only, or metrics that could
not be read) are never matched this way.

Exit status: 0 on success, 1 when the input has no usable run or is malformed,
2 on a usage error.
"""

import argparse
import json
import statistics
import sys
from datetime import datetime

FORM_FACTORS = ("mobile", "desktop")
METRICS = ("lcp", "fcp", "tbt", "cls", "si")
PSI_ORIGIN = "https://pagespeed.web.dev"
# Equal values captured closer than this are a reused result (observed: 42 s
# for the reuse, at least 80 s between independent runs).
REUSE_SECONDS = 60

LABELS = {
    "ja": {
        "mobile": "モバイル",
        "desktop": "デスクトップ",
        "run": "{n} 回目",
        "median": "中央値",
        "baseline": "基準",
        "change": "差",
        "metric": "指標（中央値）",
        "median_run": "中央値の回のレポート",
        "warn_dup": "{n} 回目は {first} 回目と同じレポートなので、1 回として数えた: {path}",
        "warn_err": "{n} 回目はエラーのため除外した: {error}",
        "warn_reused": "{n} 回目は {first} 回目と 12 個の値がすべて同じなので、PSI が結果を使い回したとみて除外した（{path}）。時間をおいて測り直す",
        "warn_same": "{n} 回目は {first} 回目と 12 個の値がすべて同じだが、計測日時が離れている（{before} / {after}）ので別の計測として数えた。使い回しが疑われるなら測り直す",
        "warn_missing": "{n} 回目は {ff} の結果が無いため、{ff} の集計から除外した",
        "warn_spread": "{ff} のスコアの幅が {spread} 点ある（{low}〜{high}）。回数を増やすか、時間をおいて計測し直すことを検討する",
        "warn_few": "{ff} の有効な計測が {n} 回しかない",
        "warn_metric": "{ff} の {metric} は {total} 回のうち {n} 回の値だけで中央値を出した（残りは値を読めなかった）",
    },
    "en": {
        "mobile": "Mobile",
        "desktop": "Desktop",
        "run": "Run {n}",
        "median": "Median",
        "baseline": "Baseline",
        "change": "Change",
        "metric": "Metric (median)",
        "median_run": "Report of the median run",
        "warn_dup": "run {n} is the same report as run {first} and was counted once: {path}",
        "warn_err": "run {n} skipped because of an error: {error}",
        "warn_reused": "run {n} skipped: all twelve values equal run {first}, so PSI likely reused that result ({path}); measure again after a pause",
        "warn_same": "run {n} has all twelve values equal to run {first} but was captured apart from it ({before} / {after}), so it was counted as an independent run; measure again if you suspect reuse",
        "warn_missing": "run {n} has no {ff} result and is left out of the {ff} summary",
        "warn_spread": "{ff} scores spread over {spread} points ({low}-{high}); consider more runs or measuring again later",
        "warn_few": "only {n} usable {ff} run(s)",
        "warn_metric": "{ff} {metric} median is from {n} of {total} runs (the other values could not be read)",
    },
}

METRIC_NAMES = {"lcp": "LCP", "fcp": "FCP", "tbt": "TBT", "cls": "CLS", "si": "Speed Index"}


class InputError(Exception):
    pass


def load_runs(path):
    """Return the list of run dicts in file order, raising InputError."""
    runs = []
    try:
        with open(path, encoding="utf-8") as fh:
            lines = fh.readlines()
    except OSError as exc:
        raise InputError(f"{path}: {exc.strerror}") from exc
    for lineno, line in enumerate(lines, 1):
        text = line.strip()
        if not text or text.startswith("#"):
            continue
        try:
            run = json.loads(text)
        except json.JSONDecodeError as exc:
            raise InputError(f"{path}:{lineno}: not valid JSON ({exc.msg})") from exc
        if not isinstance(run, dict):
            raise InputError(f"{path}:{lineno}: expected a JSON object")
        runs.append(run)
    return runs


def values_key(run):
    """Return the run's twelve measured values as a hashable key.

    None when any of the twelve is not a number: a run with one form factor has
    only six values, which independent runs share too easily to call it reuse,
    and metrics that could not be read (null) say nothing about the run.
    """
    key = []
    for ff in FORM_FACTORS:
        result = run.get(ff)
        if not isinstance(result, dict):
            return None
        values = [result.get(name) for name in ("score", *METRICS)]
        if not all(isinstance(v, (int, float)) for v in values):
            return None
        key += values
    return tuple(key)


def captured_time(text):
    """Return capturedAt as a datetime, or None when it is not "YYYY/M/D H:MM:SS"."""
    if not isinstance(text, str):
        return None
    try:
        return datetime.strptime(text.strip(), "%Y/%m/%d %H:%M:%S")
    except ValueError:
        return None


def captured_close(before, after):
    """True when two capturedAt values can belong to one reused result."""
    if not before or not after:
        return True
    t_before, t_after = captured_time(before), captured_time(after)
    if t_before is None or t_after is None:
        return before == after
    return abs((t_after - t_before).total_seconds()) < REUSE_SECONDS


def summarize(runs, lang):
    """Return (summary dict, warnings) for a list of runs."""
    labels = LABELS[lang]
    warnings = []
    seen = {}
    last_with_values = {}
    kept = []
    for index, run in enumerate(runs, 1):
        path = run.get("reportPath")
        # Errors first: a failed attempt (e.g. "timed out") is run again on the
        # same report path, and that later success must not count as a duplicate.
        if run.get("error"):
            warnings.append(labels["warn_err"].format(n=index, error=run["error"]))
            continue
        if path and path in seen:
            warnings.append(labels["warn_dup"].format(n=index, first=seen[path], path=path))
            continue
        if path:
            seen[path] = index
        key = values_key(run)
        if key is not None:
            if key in last_with_values:
                earlier_index, earlier = last_with_values[key]
                before, after = earlier.get("capturedAt"), run.get("capturedAt")
                if captured_close(before, after):
                    warnings.append(
                        labels["warn_reused"].format(
                            n=index, first=earlier_index, path=path or "-"
                        )
                    )
                    continue
                warnings.append(
                    labels["warn_same"].format(
                        n=index, first=earlier_index, before=before, after=after
                    )
                )
            last_with_values[key] = (index, run)
        kept.append((index, run))

    summary = {"runs": len(kept), "formFactors": {}}
    for ff in FORM_FACTORS:
        usable = []
        for index, run in kept:
            result = run.get(ff)
            if not isinstance(result, dict) or not isinstance(result.get("score"), (int, float)):
                warnings.append(labels["warn_missing"].format(n=index, ff=labels[ff]))
                continue
            usable.append((index, run, result))
        if not usable:
            continue
        scores = [result["score"] for _, _, result in usable]
        median_score = statistics.median_low(scores)
        median_index, median_run, _ = next(
            item for item in usable if item[2]["score"] == median_score
        )
        metrics = {}
        metric_runs = {}
        for key in METRICS:
            values = [result.get(key) for _, _, result in usable]
            values = [v for v in values if isinstance(v, (int, float))]
            metrics[key] = statistics.median_low(values) if values else None
            metric_runs[key] = len(values)
            if len(values) < len(usable):
                warnings.append(
                    labels["warn_metric"].format(
                        ff=labels[ff], metric=METRIC_NAMES[key], n=len(values), total=len(usable)
                    )
                )
        spread = max(scores) - min(scores)
        summary["formFactors"][ff] = {
            "scores": [(index, result["score"]) for index, _, result in usable],
            "median": median_score,
            "metrics": metrics,
            "metricRuns": metric_runs,
            "spread": spread,
            "medianRun": median_index,
            "medianReportPath": median_run.get("reportPath"),
        }
        if len(usable) < 3:
            warnings.append(labels["warn_few"].format(ff=labels[ff], n=len(usable)))
    return summary, warnings


def fmt_metric(key, value):
    if value is None:
        return "-"
    if key == "cls":
        return f"{value:.3f}"
    if key == "tbt":
        return f"{int(round(value))} ms"
    return f"{value / 1000:.1f} s"


def fmt_change(key, before, after):
    if before is None or after is None:
        return ""
    diff = after - before
    if key == "cls":
        return f"{diff:+.3f}"
    if key == "tbt":
        return f"{int(round(diff)):+d} ms"
    return f"{diff / 1000:+.1f} s"


def render_markdown(summary, baseline, lang, spread_limit):
    labels = LABELS[lang]
    out = []
    run_numbers = sorted({n for ff in summary["formFactors"].values() for n, _ in ff["scores"]})
    header = ["", *[labels["run"].format(n=n) for n in run_numbers], labels["median"]]
    if baseline:
        header += [labels["baseline"], labels["change"]]
    out.append("| " + " | ".join(header) + " |")
    out.append("|" + " --- |" * len(header))
    for ff in FORM_FACTORS:
        data = summary["formFactors"].get(ff)
        if not data:
            continue
        by_run = dict(data["scores"])
        row = [labels[ff], *[str(by_run.get(n, "-")) for n in run_numbers], f"**{data['median']}**"]
        if baseline:
            base = baseline["formFactors"].get(ff)
            if base:
                row += [str(base["median"]), f"{data['median'] - base['median']:+d}"]
            else:
                row += ["-", ""]
        out.append("| " + " | ".join(row) + " |")

    out.append("")
    present = [ff for ff in FORM_FACTORS if ff in summary["formFactors"]]
    header = [labels["metric"], *[labels[ff] for ff in present]]
    out.append("| " + " | ".join(header) + " |")
    out.append("|" + " --- |" * len(header))
    for key in METRICS:
        row = [METRIC_NAMES[key]]
        for ff in present:
            value = summary["formFactors"][ff]["metrics"][key]
            cell = fmt_metric(key, value)
            if baseline and ff in baseline["formFactors"]:
                before = baseline["formFactors"][ff]["metrics"][key]
                if before is not None and value is not None:
                    cell += f"（{fmt_metric(key, before)} → {fmt_change(key, before, value)}）" if lang == "ja" else f" ({fmt_metric(key, before)}, {fmt_change(key, before, value)})"
            row.append(cell)
        out.append("| " + " | ".join(row) + " |")

    links = []
    for ff in present:
        data = summary["formFactors"][ff]
        if data["medianReportPath"]:
            run_label = labels["run"].format(n=data["medianRun"])
            links.append(
                f"- {labels[ff]}: [{run_label}]({PSI_ORIGIN}{data['medianReportPath']}?form_factor={ff})"
            )
    if links:
        out.append("")
        out.append(f"{labels['median_run']}:")
        out.extend(links)

    for ff in present:
        data = summary["formFactors"][ff]
        if data["spread"] > spread_limit:
            scores = [s for _, s in data["scores"]]
            out.append("")
            out.append(
                "> " + labels["warn_spread"].format(
                    ff=labels[ff], spread=data["spread"], low=min(scores), high=max(scores)
                )
            )
    return "\n".join(out) + "\n"


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("runs", help="JSON lines from extract-report.js, one per analysis")
    parser.add_argument("--baseline", help="earlier runs to compare against (same format)")
    parser.add_argument("--format", choices=("md", "json"), default="md")
    parser.add_argument("--lang", choices=("ja", "en"), default="ja")
    parser.add_argument(
        "--spread",
        type=int,
        default=10,
        help="warn when a form factor's scores spread over more than N points (default 10)",
    )
    args = parser.parse_args(argv)

    try:
        summary, warnings = summarize(load_runs(args.runs), args.lang)
        baseline = None
        if args.baseline:
            baseline, base_warnings = summarize(load_runs(args.baseline), args.lang)
            warnings += [f"baseline: {w}" for w in base_warnings]
    except InputError as exc:
        print(f"psi-median: {exc}", file=sys.stderr)
        return 1

    for warning in warnings:
        print(f"psi-median: warning: {warning}", file=sys.stderr)

    if not summary["formFactors"]:
        print("psi-median: no usable run", file=sys.stderr)
        return 1

    if args.format == "json":
        payload = {"summary": summary, "warnings": warnings}
        if baseline:
            payload["baseline"] = baseline
        print(json.dumps(payload, ensure_ascii=False, indent=1))
    else:
        sys.stdout.write(render_markdown(summary, baseline, args.lang, args.spread))
    return 0


if __name__ == "__main__":
    sys.exit(main())
