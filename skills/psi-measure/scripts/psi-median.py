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
and five metrics for both form factors) all equal an earlier kept run's unless
their capturedAt show they were 60 seconds or more apart. PSI has been seen to
answer a re-analysis started right after the previous one with the previous
result under a new report path and a capture time 42 seconds later, so the
path alone does not catch it; independent runs in the same data were at least
80 seconds apart. Equal values captured 60 seconds or more apart are kept with
a warning: the displayed values are rounded, so a fast, stable site can repeat
all twelve. capturedAt was the time the analysis started when that was checked
(2026-12-25: one second after the navigation), so with the documented
60-second pause between runs a new analysis is that far from the previous one
and is not left out; a reuse after the pause would be that far apart as well,
and only gets the warning too.

capturedAt is read as "YYYY/M/D H:MM:SS" (the Japanese UI) or "Report from
Mon D, YYYY, H:MM:SS AM" (the English UI), to the second, and as the same
without seconds, or Lighthouse's "Captured at Mon D, YYYY, H:MM AM GMT+9" /
"Captured at YYYY年M月D日 H:MM JST", to the minute. A time read to the minute
is taken to have its seconds cut off, so it stands for that time or up to 59
seconds later: 12:00 and 12:01 can be 1 second apart and are left out, while
12:00 and 12:02 are at least 61 seconds apart. Against a time read to the
second the direction counts: 12:00:00 and 12:01 are at least 60 seconds apart,
12:00 and 12:01:00 can be 1 second apart. This is an assumption: that
Lighthouse's line shows the same instant as PSI's own, with the seconds
dropped. Three reports agreed with it (seconds 06, 13 and 31, each shown as
its own minute); none near the end of a minute has been seen (SKILL.md).
A missing or unreadable capturedAt cannot show the distance, so the run is
left out too.
Runs with a value that is not a number (one form factor only, or metrics that
could not be read) are never matched this way.

Exit status: 0 on success, 1 when the input or the baseline has no usable run
or is malformed, 2 on a usage error.
"""

import argparse
import json
import re
import statistics
import sys
from datetime import datetime

FORM_FACTORS = ("mobile", "desktop")
METRICS = ("lcp", "fcp", "tbt", "cls", "si")
PSI_ORIGIN = "https://pagespeed.web.dev"
# Equal values captured closer than this are a reused result (observed: 42 s
# for the reuse, at least 80 s between independent runs).
REUSE_SECONDS = 60
# A capturedAt read to the minute is taken to have its seconds cut off (11:54:42
# as 11:54), so it stands for that time or up to this many seconds later. An
# assumption: see the module docstring.
MINUTE_WIDTH = 59
MONTHS = ("jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec")
# "2026/12/15 11:52:16" (Japanese UI), seconds optional, and Lighthouse's
# "Captured at 2026年12月15日 11:52 JST" there.
CAPTURED_JA = re.compile(r"(\d{4})/(\d{1,2})/(\d{1,2})\s+(\d{1,2}):(\d{2})(?::(\d{2}))?")
CAPTURED_JA_LIGHTHOUSE = re.compile(
    r"(?:Captured at\s+)?(\d{4})年(\d{1,2})月(\d{1,2})日\s+(\d{1,2}):(\d{2})(?::(\d{2}))?(?:\s+\S+)?"
)
# "Report from Dec 15, 2026, 11:52:16 AM" and "Captured at Dec 15, 2026, 11:52 AM
# GMT+9" (English UI). The time zone is ignored: runs are compared in one browser.
CAPTURED_EN = re.compile(
    r"(?:Report from\s+|Captured at\s+)?([A-Za-z]{3})[A-Za-z]*\.?\s+(\d{1,2}),?\s+(\d{4}),?\s+"
    r"(\d{1,2}):(\d{2})(?::(\d{2}))?\s*([AaPp])\.?[Mm]\.?(?:\s+\S+)?"
)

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
        "warn_unsure": "{n} 回目は {first} 回目と 12 個の値がすべて同じで、計測日時（{before} / {after}）からは 60 秒以上離れていると確かめられないので、PSI が結果を使い回したとみて除外した（{path}）。時間をおいて測り直す",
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
        "warn_unsure": "run {n} skipped: all twelve values equal run {first}, and the capture times ({before} / {after}) do not show the runs were 60 seconds or more apart, so PSI likely reused that result ({path}); measure again after a pause",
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
    """Return (datetime, width in seconds) for capturedAt, or None.

    The width is 0 for a time read to the second and MINUTE_WIDTH for one read
    to the minute: its seconds are taken to be cut off (the assumption in the
    module docstring), so the actual time is the one shown or up to 59 seconds
    later.
    """
    if not isinstance(text, str):
        return None
    text = text.strip()
    try:
        match = CAPTURED_JA.fullmatch(text) or CAPTURED_JA_LIGHTHOUSE.fullmatch(text)
        if match:
            year, month, day, hour, minute, second = match.groups()
            when = datetime(int(year), int(month), int(day), int(hour), int(minute), int(second or 0))
            return when, 0 if second else MINUTE_WIDTH
        match = CAPTURED_EN.fullmatch(text)
        if match:
            name, day, year, hour, minute, second, half = match.groups()
            # 12 AM is 0 h and 12 PM is 12 h. An unknown month raises ValueError.
            hour = int(hour) % 12 + (12 if half.lower() == "p" else 0)
            when = datetime(
                int(year), MONTHS.index(name.lower()) + 1, int(day), hour, int(minute), int(second or 0)
            )
            return when, 0 if second else MINUTE_WIDTH
    except ValueError:
        return None
    return None


def captured_apart(before, after):
    """Return "apart", "close" or "unsure" for two capturedAt values.

    "apart": both are read and at least REUSE_SECONDS apart at any time they
    can stand for. "close": both are read and less than that apart at any such
    time. "unsure": one is missing or unreadable, or the times they can stand
    for allow both (12:00 and 12:01 read to the minute are 1 to 119 seconds
    apart).

    A time read to the second is taken as shown. One read to the minute is
    taken as that time or up to 59 seconds later, never earlier (the assumption
    in the module docstring): 12:00:00 and 12:01 are 60 to 119 seconds apart
    ("apart"), 12:00 and 12:01:00 are 1 to 60 ("unsure"), and 12:00 and
    12:00:30 are at most 30 ("close").
    """
    t_before, t_after = captured_time(before), captured_time(after)
    if t_before is None or t_after is None:
        return "unsure"
    # How many seconds "after" is later than "before" (negative when the rows
    # are not in time order): at least `least`, when "before" is at the end of
    # its width, and at most `most`, when "after" is at the end of its own.
    as_shown = (t_after[0] - t_before[0]).total_seconds()
    least, most = as_shown - t_before[1], as_shown + t_after[1]
    if least >= REUSE_SECONDS or most <= -REUSE_SECONDS:
        return "apart"
    if -REUSE_SECONDS < least and most < REUSE_SECONDS:
        return "close"
    return "unsure"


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
                apart = captured_apart(before, after)
                if apart != "apart":
                    label = "warn_reused" if apart == "close" else "warn_unsure"
                    warnings.append(
                        labels[label].format(
                            n=index,
                            first=earlier_index,
                            path=path or "-",
                            before=before or "-",
                            after=after or "-",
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


def shown(key, value):
    """Return a metric as the number the table shows for it.

    CLS to three decimals, TBT in whole milliseconds, the others in seconds to
    one decimal. fmt_metric prints this number and fmt_change subtracts two of
    them, so both go through the one rounding here. Never a negative zero.
    """
    if key == "cls":
        return float(f"{value:.3f}") or 0.0
    if key == "tbt":
        return int(round(value))
    return float(f"{value / 1000:.1f}") or 0.0


def fmt_metric(key, value):
    if value is None:
        return "-"
    if key == "cls":
        return f"{shown(key, value):.3f}"
    if key == "tbt":
        return f"{shown(key, value)} ms"
    return f"{shown(key, value):.1f} s"


def fmt_change(key, before, after):
    """The change between the two values as the table shows them.

    Taken from the unrounded values it could disagree with them: 850 ms and
    790 ms are both shown as 0.8 s, and their change is +0.0 s, not -0.1 s.
    Two shown values are equal or at least one shown unit apart, so the change
    is never a negative zero.
    """
    if before is None or after is None:
        return ""
    diff = shown(key, after) - shown(key, before)
    if key == "cls":
        return f"{diff:+.3f}"
    if key == "tbt":
        return f"{diff:+d} ms"
    return f"{diff:+.1f} s"


def fmt_score_change(before, after):
    """Whole points ("+13"), or one decimal for a score that is not whole."""
    diff = after - before
    if float(diff).is_integer():
        return f"{int(diff):+d}"
    text = f"{diff:+.1f}"
    # 84.54 -> 84.5 is -0.04: a change that rounds to zero is "+0.0", not "-0.0".
    return "+0.0" if text == "-0.0" else text


def spread_warnings(summary, labels, spread_limit):
    """Warnings for form factors whose scores spread over more than spread_limit."""
    warnings = []
    for ff in FORM_FACTORS:
        data = summary["formFactors"].get(ff)
        if data and data["spread"] > spread_limit:
            scores = [s for _, s in data["scores"]]
            warnings.append(
                labels["warn_spread"].format(
                    ff=labels[ff], spread=data["spread"], low=min(scores), high=max(scores)
                )
            )
    return warnings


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
                row += [str(base["median"]), fmt_score_change(base["median"], data["median"])]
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

    for warning in spread_warnings(summary, labels, spread_limit):
        out.append("")
        out.append("> " + warning)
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

    # The Markdown table carries these below it; JSON has nowhere else for them.
    if args.format == "json":
        warnings += spread_warnings(summary, LABELS[args.lang], args.spread)

    for warning in warnings:
        print(f"psi-median: warning: {warning}", file=sys.stderr)

    if not summary["formFactors"]:
        print("psi-median: no usable run", file=sys.stderr)
        return 1
    if baseline is not None and not baseline["formFactors"]:
        print("psi-median: baseline: no usable run", file=sys.stderr)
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
