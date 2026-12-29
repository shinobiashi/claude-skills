#!/usr/bin/env python3
"""List the stylesheets of a rendered page in document order and check them.

Reads an HTML file (run.sh saves the page rendered through Jetpack Boost) and
prints every <link rel="stylesheet"> and <style>, with where it sits (head or
body), whether it is inside <noscript>, and what Boost did to it:

  async   media="not all" (any case and spacing) with data-media (Boost's
          Critical CSS async loading)
  concat  href under /_jb_static/ or /boost-cache/static/ (Boost's concatenation)

Checks (IDs may be shell-style globs, e.g. "all-css-*"; elements inside
<noscript> are ignored except by --absent and --not-async):

  --present ID     at least one element has the ID
  --absent ID      no element has the ID, not even inside <noscript>
  --after A:B      every A comes before the first B
  --async ID       every matching <link> is loaded asynchronously by Boost
  --not-async ID   no matching <link> is async, and none has a <noscript> twin

Exit codes: 0 all checks pass (or no checks), 1 a check failed,
2 the file is unreadable or has no stylesheet at all. A page without any
stylesheet is still checked, with a warning, when there is at least one check
and every check is --absent (exit 0 if they pass).
"""

import argparse
import fnmatch
import sys
from html.parser import HTMLParser

CONCAT_MARKERS = ("/_jb_static/", "/boost-cache/static/")


class StyleCollector(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.items = []
        self.where = "head"
        self.noscript = 0

    def handle_starttag(self, tag, attrs):
        a = {k: (v or "") for k, v in attrs}
        if tag == "body":
            self.where = "body"
        elif tag == "noscript":
            self.noscript += 1
        elif tag == "link" and "stylesheet" in a.get("rel", "").lower().split():
            self.add("link", a)
        elif tag == "style":
            self.add("style", a)

    def handle_startendtag(self, tag, attrs):
        self.handle_starttag(tag, attrs)

    def handle_endtag(self, tag):
        if tag == "head":
            self.where = "body"
        elif tag == "noscript" and self.noscript:
            self.noscript -= 1

    def add(self, tag, a):
        href = a.get("href", "")
        self.items.append(
            {
                "idx": len(self.items),
                "tag": tag,
                "id": a.get("id", ""),
                "where": self.where,
                "noscript": self.noscript > 0,
                "async": tag == "link" and " ".join(a.get("media", "").lower().split()) == "not all" and "data-media" in a,
                "concat": tag == "link" and any(m in href for m in CONCAT_MARKERS),
            }
        )


def matches(items, pattern, include_noscript=False):
    return [i for i in items if fnmatch.fnmatchcase(i["id"], pattern) and (include_noscript or not i["noscript"])]


def check_present(items, pid):
    found = matches(items, pid)
    return (bool(found), f"#{found[0]['idx']}" if found else "not found")


def check_absent(items, pid):
    found = matches(items, pid, include_noscript=True)
    return (not found, "not found" if not found else "found at " + ", ".join(f"#{i['idx']}" for i in found))


def check_after(items, spec):
    if ":" not in spec:
        return (False, "expected A:B")
    first, second = spec.split(":", 1)
    a, b = matches(items, first), matches(items, second)
    if not a or not b:
        missing = [p for p, m in ((first, a), (second, b)) if not m]
        return (False, "not found: " + ", ".join(missing))
    last_a, first_b = max(i["idx"] for i in a), min(i["idx"] for i in b)
    return (last_a < first_b, f"{first} #{last_a}, {second} #{first_b}")


def check_async(items, pid):
    links = [i for i in matches(items, pid) if i["tag"] == "link"]
    if not links:
        return (False, "no matching <link>")
    sync = [i for i in links if not i["async"]]
    return (not sync, "all async" if not sync else "not async: " + ", ".join(f"#{i['idx']}" for i in sync))


def check_not_async(items, pid):
    found = matches(items, pid)
    if not found:
        return (False, "not found")
    bad = [i for i in found if i["async"]]
    bad += [i for i in matches(items, pid, include_noscript=True) if i["noscript"]]
    if bad:
        return (False, "async or <noscript> copy at " + ", ".join(f"#{i['idx']}" for i in bad))
    return (True, ", ".join(f"#{i['idx']} {i['tag']}" for i in found))


CHECKS = [
    ("present", check_present),
    ("absent", check_absent),
    ("after", check_after),
    ("async", check_async),
    ("not_async", check_not_async),
]


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("html")
    parser.add_argument("--present", action="append", default=[], metavar="ID")
    parser.add_argument("--absent", action="append", default=[], metavar="ID")
    parser.add_argument("--after", action="append", default=[], metavar="A:B")
    parser.add_argument("--async", dest="async_", action="append", default=[], metavar="ID")
    parser.add_argument("--not-async", dest="not_async", action="append", default=[], metavar="ID")
    args = parser.parse_args()

    try:
        with open(args.html, encoding="utf-8", errors="replace") as fh:
            html = fh.read()
    except OSError as err:
        print(f"head-report: cannot read {args.html}: {err}", file=sys.stderr)
        return 2

    collector = StyleCollector()
    collector.feed(html)
    collector.close()
    items = collector.items
    values = {"present": args.present, "absent": args.absent, "after": args.after,
              "async": args.async_, "not_async": args.not_async}
    if not items:
        # Usually a page that did not render; only "this is not there" can be checked.
        if not args.absent or any(values[name] for name in values if name != "absent"):
            print("head-report: no <link rel=stylesheet> or <style> in the page", file=sys.stderr)
            return 2
        print("head-report: WARNING: no <link rel=stylesheet> or <style> in the page; "
              "checking the --absent IDs only", file=sys.stderr)
    else:
        width = max(len(i["id"]) for i in items) or 1
        print(f"{'#':>3}  {'where':<5}  {'tag':<5}  {'id':<{width}}  flags")
        for i in items:
            flags = " ".join(f for f in ("noscript", "async", "concat") if i[f])
            print(f"{i['idx']:>3}  {i['where']:<5}  {i['tag']:<5}  {i['id'] or '-':<{width}}  {flags}".rstrip())

    failed = 0
    ran = 0
    for name, func in CHECKS:
        for value in values[name]:
            ran += 1
            ok, detail = func(items, value)
            failed += 0 if ok else 1
            print(f"{'PASS' if ok else 'FAIL'}  --{name.replace('_', '-')} {value}  ({detail})")
    if ran:
        print(f"{ran - failed}/{ran} checks passed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
