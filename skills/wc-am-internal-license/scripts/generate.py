#!/usr/bin/env python3
"""Generate the internal-license mu-plugin for a plugin that bundles the WooCommerce API Manager client.

Reads the plugin's `new WC_AM_Client_X_Y_Z( ... )` call, fills templates/internal-license.php and writes the
mu-plugin. Values that cannot be read from the call (or that you want to override) come from the options.

Usage:
  generate.py --plugin-dir DIR [--product-id N] [--out FILE] [--check] [overrides...]

Overrides: --slug, --main-file, --title, --api-url, --key-constant, --settings-page, --package.
--verify-mock FILE also writes a temporary mu-plugin that answers for the store on a development site.
--key-file FILE also writes the key file: a second mu-plugin that defines the key constant (left empty for an
editor) on a site where wp-config.php is not edited. It must be a new file outside --plugin-dir.

Exit status: 0 written (or --check matched), 1 --check found a difference, 2 bad input.
"""

import argparse
import difflib
import os
import re
import shutil
import subprocess
import sys
import tempfile
from urllib.parse import urlparse

TEMPLATE_VERSION = "1.2.2"
HERE = os.path.dirname(os.path.abspath(__file__))
TEMPLATE = os.path.join(HERE, "..", "templates", "internal-license.php")
MOCK_TEMPLATE = os.path.join(HERE, "..", "templates", "verify-mock.php")
KEY_TEMPLATE = os.path.join(HERE, "..", "templates", "internal-license-key.php")

# Constructor arguments of WC_AM_Client 2.x, in order.
ARG_NAMES = [
    "file",
    "product_id",
    "product_parent_id",
    "software_version",
    "plugin_or_theme",
    "api_url",
    "software_title",
    "text_domain",
    "custom_menu",
    "inactive_notice",
]


class InputError(Exception):
    pass


def find_main_file(plugin_dir, main_file):
    if main_file:
        path = os.path.join(plugin_dir, main_file)
        if not os.path.isfile(path):
            raise InputError(f"--main-file {main_file} does not exist in {plugin_dir}")
        return main_file
    found = []
    for name in sorted(os.listdir(plugin_dir)):
        if not name.endswith(".php"):
            continue
        with open(os.path.join(plugin_dir, name), encoding="utf-8", errors="replace") as fh:
            head = fh.read(8192)
        if re.search(r"^[ \t/*#@]*Plugin Name:", head, re.M):
            found.append(name)
    if len(found) != 1:
        raise InputError(
            "could not pick the main plugin file (found: %s); pass --main-file" % (", ".join(found) or "none")
        )
    return found[0]


def find_client_call(plugin_dir, main_file):
    """Return (path, argument source list) of the first `new WC_AM_Client_...(` call."""
    candidates = [os.path.join(plugin_dir, main_file)]
    for root, dirs, files in os.walk(plugin_dir):
        dirs[:] = [d for d in dirs if d not in ("vendor", "node_modules", ".git", "tests", "build", "dist")]
        for name in sorted(files):
            path = os.path.join(root, name)
            if name.endswith(".php") and path not in candidates:
                candidates.append(path)
    # A plugin with a namespace writes the global class fully qualified: `new \WC_AM_Client_2_12_2(` (wcpdf-jp-v1).
    pattern = re.compile(r"\bnew\s+\\?(WC_AM_Client_\d+_\d+_\d+)\s*\(")
    for path in candidates:
        with open(path, encoding="utf-8", errors="replace") as fh:
            source = fh.read()
        if "WC_AM_Client_" not in source:
            continue
        # Only code counts: an old call commented out, an example in a docblock, a string or inline HTML is skipped.
        match = pattern.search(code_only(source))
        if match:
            return path, match.group(1), split_args(source, match.end())
    raise InputError("no `new WC_AM_Client_X_Y_Z(` call found in the plugin (outside comments and strings)")


# An open tag after inline HTML. A bare `<?` counts only before white space (a short open tag), so `<?xml` stays HTML.
OPEN_TAG = re.compile(r"<\?(?:php(?=\s|\Z)|=|(?=\s))", re.I)
# Where a comment, a string, a heredoc or the close tag may start in code. `#[` starts an attribute (PHP 8), not a
# comment.
CODE_TOKEN = re.compile(r"\?>|//|/\*|#(?!\[)|['\"`]|<<<")
LINE_COMMENT_END = re.compile(r"\n|\?>")
# A PHP name (a heredoc label) may hold any byte from 0x80, so any non-ASCII character of a UTF-8 file.
NAME_START = r"A-Za-z_\x80-\U0010ffff"
HEREDOC_START = re.compile(r"<<<[ \t]*(['\"]?)([" + NAME_START + r"][0-9" + NAME_START + r"]*)\1\r?\n")


def comment_end(source, i):
    """Return where a comment starting at i ends (a line comment ends before the newline or `?>`), or None."""
    if source.startswith("/*", i):
        end = source.find("*/", i + 2)
        return len(source) if end < 0 else end + 2
    if source.startswith("//", i) or (source.startswith("#", i) and not source.startswith("#[", i)):
        end = LINE_COMMENT_END.search(source, i)
        return end.start() if end else len(source)
    return None


def string_end(source, i):
    """Return the index just after the quoted string starting at i (the end of the source if it is not closed). In a
    double-quoted or backtick string, a `{$...}` or `${...}` is code, so a string nested in it ends where PHP ends it:
    the quote in `"{$a["it's"]}"` does not open a string after it."""
    quote, j = source[i], i + 1
    while j < len(source) and source[j] != quote:
        if source[j] == "\\":
            j += 2
        elif quote != "'" and source.startswith(("{$", "${"), j):
            j = interpolation_end(source, j + 2)
        else:
            j += 1
    return min(j + 1, len(source))


def interpolation_end(source, j):
    """Return the index just after the `}` that closes a `{$` or `${` read up to j (the end of the source if none).
    What follows it is code, so comments, strings and heredocs in it are skipped."""
    depth = 1
    while j < len(source):
        end = comment_end(source, j)
        if end is None and source.startswith("<<<", j):
            end = heredoc_end(source, j)
        if end is None and source[j] in ("'", '"', "`"):
            end = string_end(source, j)
        if end is not None:
            j = end
            continue
        if source[j] == "{":
            depth += 1
        elif source[j] == "}":
            depth -= 1
            if depth == 0:
                return j + 1
        j += 1
    return len(source)


def heredoc_end(source, i):
    """Return the index just after the heredoc or nowdoc starting at i, or None when `<<<` does not start one."""
    start = HEREDOC_START.match(source, i)
    if not start:
        return None
    # The closing identifier may be indented (PHP 7.3) and ends before a character that cannot be in a name.
    closing = re.compile(r"^[ \t]*" + re.escape(start.group(2)) + r"(?![0-9" + NAME_START + r"])", re.M)
    close = closing.search(source, start.end())
    return close.end() if close else len(source)


def code_only(source):
    """Return the source with everything but PHP code blanked (same length, newlines kept): inline HTML, comments,
    strings and heredocs. The code of a `{$...}` in a double-quoted string is blanked with the string (PHP reads it as
    code, but no plugin creates its client there)."""
    out = list(source)

    def blank(start, end):
        out[start:end] = ["\n" if ch == "\n" else " " for ch in source[start:end]]

    i = 0
    while i < len(source):
        # A file starts as inline HTML, and so does the text after each `?>`.
        tag = OPEN_TAG.search(source, i)
        blank(i, tag.start() if tag else len(source))
        if not tag:
            break
        i = tag.end()
        while i < len(source):
            token = CODE_TOKEN.search(source, i)
            if not token:
                i = len(source)
                break
            i = token.start()
            if token.group() == "?>":
                i += 2
                break
            end = comment_end(source, i)
            if end is None:
                end = heredoc_end(source, i) if token.group() == "<<<" else string_end(source, i)
            if end is None:
                i += 3
                continue
            blank(i, end)
            i = end
    return "".join(out)


def split_args(source, start):
    """Split the call's arguments at top-level commas, starting just after its opening parenthesis. Comments are
    skipped, so a comma, a quote or a parenthesis in one is not read."""
    args, current, depth, i = [], [], 0, start
    while i < len(source):
        ch = source[i]
        end = comment_end(source, i)
        if end is not None:
            current.append(" ")
            i = end
            continue
        if ch in ("'", '"', "`"):
            end = string_end(source, i)
            current.append(source[i:end])
            i = end
            continue
        if ch in "([{":
            depth += 1
        elif ch in ")]}":
            if depth == 0:
                tail = "".join(current).strip()
                if tail:
                    args.append(tail)
                return args
            depth -= 1
        elif ch == "," and depth == 0:
            args.append("".join(current).strip())
            current = []
            i += 1
            continue
        current.append(ch)
        i += 1
    raise InputError("the WC_AM_Client call is not closed")


# A named argument (PHP 8): `name: value`. `::` (a class constant or static call) is not one.
NAMED_ARG = re.compile(r"([A-Za-z_][A-Za-z0-9_]*)\s*:(?!:)\s*(.*)", re.S)


def map_args(raw, where):
    """Map the call's arguments to ARG_NAMES: positional ones in order, then named ones by name."""
    call, seen_named = {}, False
    for position, arg in enumerate(raw):
        named = NAMED_ARG.fullmatch(arg)
        if named:
            seen_named = True
            name = named.group(1)
            if name not in ARG_NAMES:
                raise InputError(f"{where} passes the named argument {name}:, which the client does not take")
            if name in call:
                raise InputError(f"{where} passes {name} twice (by position and by name, or by name twice)")
            call[name] = named.group(2).strip()
        elif seen_named:
            raise InputError(f"{where} passes a positional argument after a named one ({arg})")
        elif position < len(ARG_NAMES):
            call[ARG_NAMES[position]] = arg
    return call


OCTAL = re.compile(r"0[0-7]+")


def php_int(arg):
    """Return the value PHP gives an unquoted decimal or octal integer literal, or None. A leading 0 makes the literal
    octal (0274 is 188; 0188 does not parse); hexadecimal, binary and literals with _ are left unread."""
    if re.fullmatch(r"0|[1-9][0-9]*", arg):
        return int(arg)
    if OCTAL.fullmatch(arg):
        return int(arg, 8)
    return None


def octal_note(raw):
    """Say how an octal literal was read, for the summary and the errors."""
    return f" (written {raw}, an octal literal in PHP)" if OCTAL.fullmatch(raw) else ""


def php_string(arg):
    """Return the value of a plain single- or double-quoted PHP string literal, or None."""
    if arg is None:
        return None
    match = re.fullmatch(r"'((?:[^'\\]|\\.)*)'", arg, re.S)
    if match:
        return re.sub(r"\\([\\'])", r"\1", match.group(1))
    match = re.fullmatch(r'"([^"\\$]*)"', arg)
    if match:
        return match.group(1)
    return None


def default_key_constant(api_url):
    host = urlparse(api_url).hostname or ""
    host = re.sub(r"^www\.", "", host)
    labels = host.split(".")
    base = ".".join(labels[:-1]) if len(labels) > 1 else host
    name = re.sub(r"[^A-Za-z0-9]+", "_", base).strip("_").upper()
    if not name or name[0].isdigit():
        name = "WC_AM_" + name
    return name + "_INTERNAL_API_KEY"


def require(value, pattern, what):
    if not isinstance(value, str) or not re.fullmatch(pattern, value):
        raise InputError(f"{what} {value!r} is not allowed (must match {pattern})")
    return value


def build(opts):
    plugin_dir = os.path.abspath(os.path.expanduser(opts.plugin_dir))
    if not os.path.isdir(plugin_dir):
        raise InputError(f"--plugin-dir {opts.plugin_dir} is not a directory")

    main_file = find_main_file(plugin_dir, opts.main_file)
    path, client_class, raw = find_client_call(plugin_dir, main_file)
    call = map_args(raw, f"{client_class} in {os.path.relpath(path, plugin_dir)}")

    if php_string(call.get("plugin_or_theme")) != "plugin":
        raise InputError(f"{client_class} in {path} is not created for a plugin; themes are not supported")

    # The client takes any numeric parent ID (is_numeric() then absint()), so a quoted number counts too, read in
    # decimal ('0274' is 274); an unquoted one is read as PHP reads the literal (0274 is octal, 188). A parent ID
    # that is not a number here (a constant, an expression) cannot be checked; the summary says so.
    raw_parent = (call.get("product_parent_id") or "").strip()
    quoted_parent = re.fullmatch(r"(['\"])(\d+)\1", raw_parent)
    parent_value = int(quoted_parent.group(2)) if quoted_parent else php_int(raw_parent)
    parent_id = parent_value or None
    parent_unread = parent_value is None and raw_parent.lower() not in ("", "null", "''", '""')

    # The client takes no product ID when it is empty() (null, '', 0 or 00) and names its options after the folder.
    raw_id = (call.get("product_id") or "").strip()
    id_value = php_int(raw_id)
    if raw_id.lower() == "null" or raw_id in ("''", '""', "") or id_value == 0:
        client_has_product_id = False
        # Without a product ID the client names its options after the folder of the file it is given, which is
        # the plugin folder only for __FILE__ of the main file.
        file_arg = (call.get("file") or "").strip()
        if file_arg != "__FILE__" or os.path.abspath(path) != os.path.join(plugin_dir, main_file):
            raise InputError(
                f"the plugin passes no product ID and creates the client with {file_arg or '(nothing)'} in "
                f"{os.path.relpath(path, plugin_dir)}; the client then names its options after that file's folder, "
                f"which is supported only for __FILE__ in the main file {main_file}"
            )
        if opts.product_id is None:
            raise InputError("the plugin passes no product ID to the client; pass --product-id (the API Manager product ID)")
        product_id = opts.product_id
        # The client's parent ID marks a variable product. The API Manager keeps a license under the variation that
        # was bought and matches the product ID exactly (3.8.1 filters even its parent fallback by the product ID),
        # so the parent ID never finds the license: "No licensing resources exist" (jp4wc-pro on shop.okatora.co.jp).
        if parent_id is not None and parent_id == product_id and not opts.allow_parent_id:
            raise InputError(
                f"--product-id {product_id} is the parent product ID the plugin passes to the client"
                f"{octal_note(raw_parent)}. For a variable "
                "product the API Manager keeps each license under the variation that was bought and matches the "
                "product ID exactly, so the parent ID is refused with \"No licensing resources exist\". Pass the "
                "variation ID of the internal order (the ID a customer enters on the client's settings page), or "
                "--allow-parent-id when the product has since become a simple product whose ID is the parent ID"
            )
    elif id_value is not None:
        client_has_product_id = True
        product_id = id_value
        if opts.product_id is not None and opts.product_id != product_id:
            raise InputError(
                f"--product-id {opts.product_id} differs from the ID the plugin passes to the client ({product_id})"
                + octal_note(raw_id)
            )
    else:
        raise InputError(f"unsupported product ID argument {raw_id!r} (only null or an integer literal)")
    if product_id <= 0:
        raise InputError("--product-id must be a positive integer")

    api_url = opts.api_url or php_string(call.get("api_url"))
    if not api_url:
        raise InputError(f"the API URL argument {call.get('api_url')!r} is not a string literal; pass --api-url")
    require(api_url, r"https://[A-Za-z0-9.-]+(:\d+)?(/[A-Za-z0-9._~/-]*)?", "API URL")

    title = opts.title or php_string(call.get("software_title"))
    if not title:
        raise InputError(f"the title argument {call.get('software_title')!r} is not a string literal; pass --title")
    require(title, r"[A-Za-z0-9 ._()&+-]{1,80}", "title")

    settings_page = opts.settings_page
    custom_menu = (call.get("custom_menu") or "").strip()
    if settings_page is None and custom_menu and re.sub(r"\s", "", custom_menu) not in ("array()", "[]"):
        match = re.search(r"['\"]menu_slug['\"]\s*=>\s*('[^']*'|\"[^\"$]*\")", custom_menu)
        if not match:
            raise InputError("the plugin passes a custom menu to the client; pass --settings-page with its menu slug")
        settings_page = php_string(match.group(1))
    settings_page = require(settings_page or "", r"[a-z0-9_-]{0,100}", "settings page slug")

    slug = require(opts.slug or os.path.basename(plugin_dir), r"[a-z0-9._-]+", "plugin slug")
    plugin_file = f"{slug}/{main_file}"
    require(plugin_file, r"[a-z0-9._-]+/[A-Za-z0-9._-]+\.php", "plugin file")

    key_constant = require(opts.key_constant or default_key_constant(api_url), r"[A-Z][A-Z0-9_]{2,100}", "key constant")
    package = require(opts.package or slug, r"[A-Za-z0-9._-]+", "package")

    values = {
        "TITLE": title,
        "API_HOST": urlparse(api_url).hostname,
        "API_URL": api_url,
        "TEMPLATE_VERSION": TEMPLATE_VERSION,
        "CLASS_VERSION": TEMPLATE_VERSION.replace(".", "_"),
        "KEY_CONSTANT": key_constant,
        "PACKAGE": package,
        "PLUGIN_FILE": plugin_file,
        "PRODUCT_ID": str(product_id),
        "CLIENT_HAS_PRODUCT_ID": "true" if client_has_product_id else "false",
        "SETTINGS_PAGE": settings_page,
        "SLUG": slug,
    }

    summary = [
        f"client       : {client_class} in {os.path.relpath(path, plugin_dir)}",
        f"plugin file  : {plugin_file}",
        f"product ID   : {product_id} ({'passed to the client' if client_has_product_id else 'supplied through wc_am_product_id_* because the plugin passes null'})"
        + (octal_note(raw_id) if client_has_product_id else "")
        + (f"; the client's parent product ID is {parent_id}{octal_note(raw_parent)}" if parent_id else "")
        + (
            f"; the client's parent product ID is {raw_parent}, not read"
            # Only a plugin that passes null takes the product ID from --product-id; a literal one cannot be changed.
            + ("" if client_has_product_id else " (for a variable product, pass the variation ID)")
            if parent_unread
            else ""
        ),
        f"API URL      : {api_url}",
        f"key constant : {key_constant}",
        f"settings page: {settings_page or '(client default)'}",
    ]
    return values, slug, plugin_dir, summary


def check_key_file(path, plugin_dir):
    """Refuse a key file that would overwrite a key or land in the plugin repository."""
    target = os.path.realpath(os.path.abspath(path))
    if os.path.lexists(path):
        raise InputError(f"--key-file {path} already exists; it may hold a key, so it is never overwritten")
    if os.path.commonpath([target, os.path.realpath(plugin_dir)]) == os.path.realpath(plugin_dir):
        raise InputError(
            f"--key-file {path} is inside --plugin-dir; the key must stay out of the repository and the release zip"
        )


def fill(template, values):
    with open(template, encoding="utf-8") as fh:
        text = fh.read()
    for name, value in values.items():
        text = text.replace("{{" + name + "}}", value)
    left = re.findall(r"\{\{[A-Z_]+\}\}", text)
    if left:
        raise InputError(
            f"placeholders left unfilled in {os.path.basename(template)}: " + ", ".join(sorted(set(left)))
        )
    return text


def php_lint(text):
    php = shutil.which("php")
    if not php:
        return "php not found; syntax not checked"
    with tempfile.NamedTemporaryFile("w", suffix=".php", delete=False, encoding="utf-8") as fh:
        fh.write(text)
        tmp = fh.name
    try:
        result = subprocess.run([php, "-l", tmp], capture_output=True, text=True)
    finally:
        os.unlink(tmp)
    if result.returncode != 0:
        raise InputError("generated file does not pass php -l:\n" + result.stdout + result.stderr)
    return "php -l: ok"


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--plugin-dir", required=True, help="plugin repository (its folder name is the slug unless --slug)")
    parser.add_argument("--product-id", type=int, help="API Manager product ID (required when the plugin passes null)")
    parser.add_argument(
        "--allow-parent-id",
        action="store_true",
        help="accept a --product-id equal to the client's parent product ID (a variable product that became simple)",
    )
    parser.add_argument("--out", help="output file (default: <slug>-internal-license.php in the current directory)")
    parser.add_argument("--check", action="store_true", help="compare with --out instead of writing; exit 1 on a difference")
    parser.add_argument("--slug", help="installed folder name of the plugin")
    parser.add_argument("--main-file", help="main plugin file name inside --plugin-dir")
    parser.add_argument("--title", help="product name (default: the client's software title)")
    parser.add_argument("--api-url", help="API Manager store URL (default: the client's API URL)")
    parser.add_argument("--key-constant", help="wp-config.php constant name (default: from the API host)")
    parser.add_argument("--settings-page", help="menu slug of the client's settings page when the plugin passes a custom menu")
    parser.add_argument("--package", help="@package tag (default: the slug)")
    parser.add_argument(
        "--verify-mock",
        metavar="FILE",
        help="also write the verification mock (a temporary mu-plugin answering for the store) to FILE",
    )
    parser.add_argument(
        "--key-file",
        metavar="FILE",
        help="also write the key file (a mu-plugin defining the key constant, left empty) to FILE, a new file outside --plugin-dir",
    )
    opts = parser.parse_args(argv)

    try:
        values, slug, plugin_dir, summary = build(opts)
        out = opts.out or f"{slug}-internal-license.php"
        text = fill(TEMPLATE, values)
        lint = php_lint(text)
        mock = fill(MOCK_TEMPLATE, values) if opts.verify_mock else None
        if mock is not None:
            php_lint(mock)
        key_file = None
        if opts.key_file:
            check_key_file(opts.key_file, plugin_dir)
            key_file = fill(KEY_TEMPLATE, dict(values, MU_PLUGIN_FILE=os.path.basename(out)))
            php_lint(key_file)
    except InputError as err:
        print(f"ERROR: {err}", file=sys.stderr)
        return 2

    print("\n".join(summary))
    print(lint)

    if mock is not None:
        os.makedirs(os.path.dirname(os.path.abspath(opts.verify_mock)), exist_ok=True)
        with open(opts.verify_mock, "w", encoding="utf-8") as fh:
            fh.write(mock)
        print(f"WROTE MOCK: {opts.verify_mock}")

    if key_file is not None:
        os.makedirs(os.path.dirname(os.path.abspath(opts.key_file)), exist_ok=True)
        # "x" so a key pasted in between the check and now is not overwritten either.
        with open(opts.key_file, "x", encoding="utf-8") as fh:
            fh.write(key_file)
        print(f"WROTE KEY FILE: {opts.key_file} (paste the key with an editor; never commit it)")

    if opts.check:
        try:
            with open(out, encoding="utf-8") as fh:
                current = fh.read()
        except FileNotFoundError:
            print(f"DIFF: {out} does not exist")
            return 1
        if current == text:
            print(f"OK: {out} matches the template {TEMPLATE_VERSION}")
            return 0
        sys.stdout.writelines(difflib.unified_diff(current.splitlines(True), text.splitlines(True), out, "generated"))
        print(f"DIFF: {out} differs from the template {TEMPLATE_VERSION}")
        return 1

    os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
    with open(out, "w", encoding="utf-8") as fh:
        fh.write(text)
    print(f"WROTE: {out}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
