#!/usr/bin/env python3
"""Knowledge sources (Markdown with front matter) for SAAI Knowledge.

  kbtool.py check   <dir>                     parse every kb/*.md and faq/*.md, report problems
  kbtool.py build   <dir> <items.json>        the same, and write the items with their block markup
  kbtool.py payload <dir> <payload.json> [--all] [--publish]
                                              what to send to the site, from <dir>/manifest.json:
                                              new and changed items (--all: every item), new ones
                                              as drafts; --publish: only {status: publish} for the
                                              items the manifest holds as drafts (refused for a
                                              draft whose source has changed since it was sent)
  kbtool.py apply   <dir> <payload.json> <results.txt> [--date YYYY-MM-DD]
                                              write the IDs and statuses the site returned (lines
                                              "file|id|status|same") into <dir>/manifest.json, with
                                              the hash and slug of the source as it was sent: the
                                              ones payload.json holds, not the files as they are now

<dir> holds kb/, faq/ and manifest.json. Markdown subset: paragraphs, ## and ###
headings, "- " and "1. " lists (one level), ``` fenced code, | tables with a
header row, and inline `code`, **bold**, [text](url). Anything else is a problem.

Exit status: 0 done, 1 problems found, 2 usage.
"""
import hashlib
import html
import json
import re
import sys
from datetime import date, datetime, timedelta
from pathlib import Path
from zoneinfo import ZoneInfo

FM_KEYS = {'type', 'slug', 'title', 'category', 'order', 'products', 'source'}
NBSP = chr(0xA0)
POST_TYPES = {'kb': 'saai_kb', 'faq': 'saai_faq'}


def parse_front_matter(text, path):
    if not text.startswith('---\n'):
        raise ValueError(f'{path}: no front matter')
    end = text.find('\n---\n', 4)
    if end < 0:
        raise ValueError(f'{path}: front matter is not closed')
    meta = {}
    for line in text[4:end].splitlines():
        if not line.strip():
            continue
        key, sep, value = line.partition(':')
        key, value = key.strip(), value.strip()
        if not sep or key not in FM_KEYS:
            raise ValueError(f'{path}: unknown front matter line: {line}')
        if key in meta:
            raise ValueError(f'{path}: front matter repeats {key}')
        if value.startswith('[') and value.endswith(']'):
            value = [v.strip() for v in value[1:-1].split(',') if v.strip()]
        meta[key] = value
    for key in ('type', 'slug', 'title', 'category', 'order'):
        if key not in meta or meta[key] in ('', []):
            raise ValueError(f'{path}: front matter lacks {key}')
    if meta['type'] not in POST_TYPES:
        raise ValueError(f'{path}: type must be kb or faq')
    if not isinstance(meta['slug'], str) or not re.fullmatch(r'[a-z0-9]+(?:-[a-z0-9]+)*', meta['slug']):
        raise ValueError(f'{path}: slug must be lowercase ASCII words joined by hyphens')
    if not isinstance(meta['title'], str):
        raise ValueError(f'{path}: title must be one line of text')
    if not isinstance(meta['order'], str) or not re.fullmatch(r'[0-9]+', meta['order']):
        raise ValueError(f'{path}: order must be a whole number')
    meta['order'] = int(meta['order'])
    if isinstance(meta['category'], str):
        meta['category'] = [meta['category']]
    products = meta.get('products', [])
    if isinstance(products, str):
        products = [products]
    if not all(re.fullmatch(r'[0-9]+', p) for p in products):
        raise ValueError(f'{path}: products must be numbers, like [188]')
    meta['products'] = [int(p) for p in products]
    return meta, text[end + 5:]


def esc(text, quote=False):
    """Escape text for the page. The site runs shortcodes in the content of every post, code blocks
    and quoted attributes such as href and src included (do_shortcodes_in_html_tags()), so an opening
    bracket becomes &#91; (as the editor's code block saves it): a page that explains a shortcode
    shows it instead of running it. A browser reads &#91; in an attribute as [."""
    return html.escape(text, quote=quote).replace('[', '&#91;')


def inline(text):
    """Escape the text and turn `code`, **bold** and [text](url) into HTML."""
    out = []
    pos = 0
    pattern = re.compile(r'`([^`]+)`|\*\*([^*]+)\*\*|\[([^\]]+)\]\(([^)\s]+)\)')
    for m in pattern.finditer(text):
        out.append(esc(text[pos:m.start()]))
        if m.group(1) is not None:
            out.append('<code>' + esc(m.group(1)) + '</code>')
        elif m.group(2) is not None:
            out.append('<strong>' + inline(m.group(2)) + '</strong>')
        else:
            url = m.group(4)
            if not re.match(r'https?://|/(?!/)', url):
                raise ValueError(f'a link must be http(s) or start with one /: {url}')
            out.append('<a href="' + esc(url, quote=True) + '">' + inline(m.group(3)) + '</a>')
        pos = m.end()
    out.append(esc(text[pos:]))
    return ''.join(out)


def table_cells(line):
    return [c.strip() for c in line.strip().strip('|').split('|')]


def to_blocks(body, path):
    """The body as block markup, and the number of headings in it."""
    lines = body.replace('\r\n', '\n').split('\n')
    blocks = []
    i = 0
    headings = 0
    try:
        while i < len(lines):
            line = lines[i]
            if not line.strip():
                i += 1
                continue
            if line.startswith('```'):
                j = i + 1
                code = []
                while j < len(lines) and not lines[j].startswith('```'):
                    code.append(lines[j])
                    j += 1
                if j >= len(lines):
                    raise ValueError('a code fence is not closed')
                blocks.append('<!-- wp:code -->\n<pre class="wp-block-code"><code>'
                              + esc('\n'.join(code))
                              + '</code></pre>\n<!-- /wp:code -->')
                i = j + 1
                continue
            m = re.match(r'(#{2,3}) (.+)$', line)
            if m:
                level = len(m.group(1))
                attrs = '' if level == 2 else ' {"level":3}'
                blocks.append(f'<!-- wp:heading{attrs} -->\n<h{level} class="wp-block-heading">'
                              + inline(m.group(2).strip()) + f'</h{level}>\n<!-- /wp:heading -->')
                headings += 1
                i += 1
                continue
            if line.startswith('#'):
                raise ValueError(f'only ## and ### headings are supported: {line}')
            if re.match(r'(- |[0-9]+\. )', line):
                ordered = not line.startswith('- ')
                marker = r'[0-9]+\. ' if ordered else r'- '
                items = []
                while i < len(lines) and lines[i].strip():
                    m = re.match(marker + r'(.+)$', lines[i])
                    if m:
                        items.append(m.group(1).strip())
                    elif re.match(r'\s+(- |[0-9]+\. )', lines[i]):
                        # An indented marker is a list inside the item: it would be run into the item's text.
                        raise ValueError(f'nested lists are not supported: {lines[i]}')
                    elif lines[i].startswith('  ') and items:
                        items[-1] += lines[i].strip()
                    else:
                        raise ValueError(f'a list line is not understood: {lines[i]}')
                    i += 1
                tag = 'ol' if ordered else 'ul'
                attrs = ' {"ordered":true}' if ordered else ''
                inner = '\n\n'.join('<!-- wp:list-item -->\n<li>' + inline(it) + '</li>\n<!-- /wp:list-item -->'
                                    for it in items)
                blocks.append(f'<!-- wp:list{attrs} -->\n<{tag} class="wp-block-list">{inner}</{tag}>\n<!-- /wp:list -->')
                continue
            if line.startswith('|'):
                rows = []
                while i < len(lines) and lines[i].startswith('|'):
                    rows.append(table_cells(lines[i]))
                    i += 1
                if len(rows) < 3 or not all(re.fullmatch(r':?-+:?', c) for c in rows[1]):
                    raise ValueError('a table needs a header row, a |---| row and a body')
                head, body_rows = rows[0], rows[2:]
                if len(rows[1]) != len(head) or any(len(r) != len(head) for r in body_rows):
                    raise ValueError('the rows of a table differ in the number of cells')
                thead = '<thead><tr>' + ''.join('<th>' + inline(c) + '</th>' for c in head) + '</tr></thead>'
                tbody = '<tbody>' + ''.join('<tr>' + ''.join('<td>' + inline(c) + '</td>' for c in r) + '</tr>'
                                            for r in body_rows) + '</tbody>'
                blocks.append('<!-- wp:table -->\n<figure class="wp-block-table"><table class="has-fixed-layout">'
                              + thead + tbody + '</table></figure>\n<!-- /wp:table -->')
                continue
            m = re.fullmatch(r'!\[([^\]]*)\]\(([^)\s]+)\)', line.strip())
            if m:
                # duotone "unset": a theme may put a duotone filter on every image block,
                # which tints a screenshot (wc4jp-pro.work turned them orange).
                alt, url = m.group(1).strip(), m.group(2)
                if not alt:
                    raise ValueError(f'an image needs alt text: {line}')
                if not url.startswith('https://'):
                    raise ValueError(f'an image must be an https:// URL (upload it to the site first): {url}')
                blocks.append('<!-- wp:image {"sizeSlug":"full","linkDestination":"none","style":{"color":{"duotone":"unset"}}} -->\n'
                              '<figure class="wp-block-image size-full"><img src="' + esc(url, quote=True)
                              + '" alt="' + esc(alt, quote=True) + '"/></figure>\n<!-- /wp:image -->')
                i += 1
                continue
            if '![' in line:
                raise ValueError(f'an image must be on a line of its own: {line}')
            para = []
            while i < len(lines) and lines[i].strip() and not re.match(r'(#|```|\||- |[0-9]+\. |!\[)', lines[i]):
                para.append(lines[i].strip())
                i += 1
            blocks.append('<!-- wp:paragraph -->\n<p>' + inline(''.join(para)) + '</p>\n<!-- /wp:paragraph -->')
    except ValueError as e:
        raise ValueError(f'{path}: {e}') from None
    return '\n\n'.join(blocks), headings


def load(root):
    root = Path(root)
    items, problems, slugs = [], [], {}
    for sub in ('kb', 'faq'):
        for path in sorted((root / sub).glob('*.md')):
            rel = f'{sub}/{path.name}'
            try:
                text = path.read_text(encoding='utf-8')
                if NBSP in text:
                    raise ValueError(f'{rel}: contains a no-break space')
                meta, body = parse_front_matter(text, rel)
                if meta['type'] != sub:
                    raise ValueError(f'{rel}: type {meta["type"]} in the {sub} folder')
                content, headings = to_blocks(body, rel)
                if not content:
                    raise ValueError(f'{rel}: empty body')
                if sub == 'kb' and headings == 0:
                    raise ValueError(f'{rel}: a kb article needs ## headings (the table of contents is built from them)')
                key = (sub, meta['slug'])
                if key in slugs:
                    raise ValueError(f'{rel}: slug also used by {slugs[key]}')
                slugs[key] = rel
                items.append({
                    'file': rel,
                    'post_type': POST_TYPES[sub],
                    'slug': meta['slug'],
                    'title': meta['title'],
                    'category': meta['category'],
                    'order': meta['order'],
                    'products': meta['products'],
                    'content': content,
                    'sha256': hashlib.sha256(text.encode('utf-8')).hexdigest(),
                })
            except (ValueError, UnicodeDecodeError) as e:
                problems.append(str(e) if isinstance(e, ValueError) else f'{rel}: not UTF-8')
    return items, problems


def read_manifest(root):
    path = Path(root) / 'manifest.json'
    if not path.is_file():
        raise ValueError(f'{path}: not found (see the skill for its shape)')
    manifest = json.loads(path.read_text(encoding='utf-8'))
    for key in ('categories', 'items', 'faq_date_base'):
        if key not in manifest:
            raise ValueError(f'{path}: lacks {key}')
    return manifest


def write_manifest(root, manifest):
    path = Path(root) / 'manifest.json'
    path.write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')


def make_payload(root, send_all, publish):
    items, problems = load(root)
    if problems:
        return None, problems
    manifest = read_manifest(root)
    base = datetime.strptime(manifest['faq_date_base'], '%Y-%m-%dT%H:%M:%S')
    # A FAQ dated in the future is scheduled when it is published, not published. The dates are the site's
    # local time: compared with the time in manifest.json's "timezone" (the site's), else this computer's.
    if any(it['post_type'] == 'saai_faq' for it in items):
        zone = manifest.get('timezone')
        try:
            now = datetime.now(ZoneInfo(zone)).replace(tzinfo=None) if zone else datetime.now()
        except (ValueError, KeyError):
            return None, [f'manifest.json: timezone {zone} is not a time zone name (such as Asia/Tokyo)']
        if base > now:
            return None, [f'manifest.json: faq_date_base {manifest["faq_date_base"]} is in the future ({"in " + zone if zone else "by this computer"}\'s clock); '
                          'FAQs sent with it would be scheduled, not published: set a time in the past']
    out = []
    for it in items:
        known = manifest['items'].get(it['file'], {})
        post_id = known.get('id')
        if publish:
            if post_id and known.get('status') == 'draft':
                # Publishing sends no content: a source edited after its draft was sent would go live as
                # the old draft. Send it again first (payload without --publish).
                if known.get('sha256') != it['sha256']:
                    problems.append(f'{it["file"]}: changed since its draft was sent; send it again (payload without --publish) before publishing')
                    continue
                out.append({'file': it['file'], 'post_type': it['post_type'], 'id': post_id,
                            'body': {'status': 'publish'}})
            continue
        if post_id and not send_all and known.get('sha256') == it['sha256']:
            continue
        terms = []
        for slug in it['category']:
            term = manifest['categories'].get(slug)
            if not term or not term.get('id'):
                problems.append(f'{it["file"]}: category {slug} has no term ID in manifest.json')
                continue
            terms.append(term['id'])
        body = {'slug': it['slug'], 'title': it['title'], 'content': it['content'],
                'saai_category': terms, 'meta': {'saai_linked_products': it['products']}}
        if not post_id:
            body['status'] = 'draft'
        if it['post_type'] == 'saai_kb':
            body['menu_order'] = it['order']
        else:
            # The FAQ list shows the newest first: a smaller order gets a later date.
            body['date'] = (base - timedelta(minutes=it['order'])).strftime('%Y-%m-%dT%H:%M:%S')
        # The hash of the source as sent: apply records it, so a file edited after the payload
        # was made still differs from the manifest and is sent again.
        out.append({'file': it['file'], 'post_type': it['post_type'], 'id': post_id, 'body': body,
                    'sha256': it['sha256']})
    for file in manifest['items']:
        if file not in {it['file'] for it in items}:
            problems.append(f'{file}: in manifest.json but the file is gone (trash the post on the site, then remove the entry)')
    return out, problems


def apply_results(root, payload_path, results_path, day):
    manifest = read_manifest(root)
    sent = {it['file']: it for it in json.loads(Path(payload_path).read_text(encoding='utf-8'))}
    problems, notes = [], []
    seen = 0
    for n, line in enumerate(Path(results_path).read_text(encoding='utf-8').splitlines(), 1):
        if not line.strip():
            continue
        parts = [p.strip() for p in line.split('|')]
        if len(parts) != 4 or not re.fullmatch(r'[0-9]+', parts[1]) or parts[3] not in ('true', 'false', '-'):
            problems.append(f'{results_path}:{n}: expected "file|id|status|same": {line}')
            continue
        file, post_id, status, same = parts
        item = sent.get(file)
        if item is None:
            problems.append(f'{results_path}:{n}: {file} is not in {payload_path} (apply the payload that was sent)')
            continue
        if same == 'false':
            problems.append(f'{file}: the site did not keep the content as sent (post {post_id}); look at it before trusting the manifest')
            continue
        if same == 'true' and not re.fullmatch(r'[0-9a-f]{64}', str(item.get('sha256', ''))):
            problems.append(f'{file}: {payload_path} has no hash for it (make the payload again with this kbtool.py)')
            continue
        entry = manifest['items'].setdefault(file, {})
        if entry.get('id') and entry['id'] != int(post_id):
            problems.append(f'{file}: manifest.json says post {entry["id"]}, the site answered {post_id}')
            continue
        entry.update({'post_type': item['post_type'], 'id': int(post_id), 'status': status, 'synced': day})
        if 'slug' in item['body']:
            entry['slug'] = item['body']['slug']
        if same == 'true':
            entry['sha256'] = item['sha256']
            source = Path(root) / file
            now = hashlib.sha256(source.read_text(encoding='utf-8').encode('utf-8')).hexdigest() if source.is_file() else None
            if now != item['sha256']:
                notes.append(f'{file}: changed since the payload was made; the next payload sends it again')
        seen += 1
    if not problems:
        write_manifest(root, manifest)
        for note in notes:
            print('NOTE ' + note)
        print(f'{seen} entries written to manifest.json')
    return problems


def main(argv):
    argv = list(argv)
    day = date.today().isoformat()
    if '--date' in argv:
        at = argv.index('--date')
        if at + 1 >= len(argv) or not re.fullmatch(r'[0-9]{4}-[0-9]{2}-[0-9]{2}', argv[at + 1]):
            print(__doc__)
            return 2
        day = argv[at + 1]
        del argv[at:at + 2]
    args = [a for a in argv[1:] if not a.startswith('--')]
    flags = {a for a in argv[1:] if a.startswith('--')}
    try:
        if len(args) == 2 and args[0] == 'check' and not flags:
            items, problems = load(args[1])
        elif len(args) == 3 and args[0] == 'build' and not flags:
            items, problems = load(args[1])
            if not problems:
                Path(args[2]).write_text(json.dumps(items, ensure_ascii=False, indent=1), encoding='utf-8')
        elif len(args) == 3 and args[0] == 'payload' and flags <= {'--all', '--publish'}:
            items, problems = make_payload(args[1], '--all' in flags, '--publish' in flags)
            if not problems:
                Path(args[2]).write_text(json.dumps(items, ensure_ascii=False), encoding='utf-8')
                new = sum(1 for i in items if not i['id'])
                print(f'{len(items)} to send ({new} new, {len(items) - new} existing)')
            for p in problems:
                print('PROBLEM ' + p)
            return 1 if problems else 0
        elif len(args) == 4 and args[0] == 'apply' and not flags:
            problems = apply_results(args[1], args[2], args[3], day)
            for p in problems:
                print('PROBLEM ' + p)
            return 1 if problems else 0
        else:
            print(__doc__)
            return 2
    except (ValueError, OSError, json.JSONDecodeError) as e:
        print(f'PROBLEM {e}')
        return 1
    for p in problems:
        print('PROBLEM ' + p)
    print(f'{len(items)} items, {len(problems)} problems')
    return 1 if problems else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
