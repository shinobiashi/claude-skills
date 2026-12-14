#!/usr/bin/env bash
# Scenario tests for scan-pii.sh on throwaway files (no network, synthetic addresses only).
# Usage: bash test-scan-pii.sh [path/to/scan-pii.sh]
set -uo pipefail

SCRIPT="${1:-$(cd "$(dirname "$0")" && pwd)/scan-pii.sh}"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "  ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL - $1"; }
run() { OUT="$(bash "$SCRIPT" "$@" 2>&1)"; RC=$?; }
# A here-string, not a pipe: under pipefail, grep -q closing the pipe early kills the
# writer with SIGPIPE, and a match reads as none (a check for an absent line would pass).
has() { if grep -qF -- "$2" <<<"$OUT"; then ok "$1"; else bad "$1 (no line: $2)"; printf '%s\n' "$OUT" | sed 's/^/         | /'; fi }
hasnt() { if grep -qF -- "$2" <<<"$OUT"; then bad "$1 (unexpected: $2)"; printf '%s\n' "$OUT" | sed 's/^/         | /'; else ok "$1"; fi }
status() { if [ "$RC" -eq "$2" ]; then ok "$1"; else bad "$1 (exit $RC, expected $2)"; printf '%s\n' "$OUT" | sed 's/^/         | /'; fi }
# blob FILE TEXT...: write the texts separated by binary bytes, like rows in a database page.
blob() { local f="$1"; shift; : >"$f"; for t in "$@"; do printf '\001\002%s\000\003' "$t" >>"$f"; done; }

echo "scan-pii.sh"

# Clean database: allowlisted addresses, including the letter strings glues on --------------------
mkdir -p "$W/clean"
blob "$W/clean/.ht.sqlite" "customer12@example.com" "customer1@example.comz" "guest3@example.org" "admin@localhost.localdomain" "wordpress@site.test"
run "$W/clean"
status "clean database passes" 0
has "says OK" "OK: scanned 1 file(s)"

# A real-looking address fails, and only the domain is printed -------------------------------------
mkdir -p "$W/leak"
blob "$W/leak/.ht.sqlite" "customer12@example.com" "taro.sample@freemail.example-isp.net" "hanako@mail.provider-x.jp"
run "$W/leak/.ht.sqlite"
status "an address outside the allowlist fails" 1
has "reports the domain" "*@freemail.example-isp.net"
has "reports the other domain" "*@mail.provider-x.jp"
hasnt "never prints the local part" "taro.sample"
has "points to find-string.php" "find-string.php"

# The -wal sibling of a SQLite file is scanned too -------------------------------------------------
mkdir -p "$W/wal"
blob "$W/wal/.ht.sqlite" "customer1@example.com"
blob "$W/wal/.ht.sqlite-wal" "leftover@yahoo.example-isp.jp"
run "$W/wal/.ht.sqlite"
status "an address only in the -wal file fails" 1
has "names the -wal file" ".ht.sqlite-wal"

# --allow-domain: the domain and its subdomains pass, look-alikes do not ---------------------------
mkdir -p "$W/allow"
blob "$W/allow/.ht.sqlite" "info@shop.example.jp" "staff@mail.shop.example.jp"
run --allow-domain shop.example.jp "$W/allow"
status "an allowlisted store domain and its subdomain pass" 0
blob "$W/allow/.ht.sqlite" "info@shop.example.jp" "x@shop.example.jp.evil.example-isp.com"
run --allow-domain=shop.example.jp "$W/allow"
status "a look-alike domain that only starts with the allowlisted one fails" 1
has "reports the look-alike" "*@shop.example.jp.evil.example-isp.com"
blob "$W/allow/.ht.sqlite" "Info@SHOP.Example.JP"
run --allow-domain Shop.Example.jp "$W/allow"
status "domains compare case-insensitively" 0
blob "$W/allow/.ht.sqlite" "x@shop.example.jpevil.example-isp.com"
run --allow-domain shop.example.jp "$W/allow"
status "letters glued after an allowlisted domain pass only up to the end, not into more labels" 1
blob "$W/allow/.ht.sqlite" "taro@testcompany.example-isp.jp"
run "$W/allow"
status "a domain that only starts with a default entry (test) fails" 1
has "reports it" "*@testcompany.example-isp.jp"

# Exact addresses: a staff address passes without allowing its whole domain ----------------------
mkdir -p "$W/staff"
blob "$W/staff/.ht.sqlite" "owner.private@freemail.example-isp.com" "customer9@freemail.example-isp.com"
run --allow-address Owner.Private@freemail.example-isp.com "$W/staff"
status "a customer at the staff member's mail provider still fails" 1
has "the customer is reported once" "    1 *@freemail.example-isp.com"
blob "$W/staff/.ht.sqlite" "owner.private@freemail.example-isp.comV"
run --allow-address owner.private@freemail.example-isp.com "$W/staff"
status "an allowlisted address passes with letters glued on after it" 0
blob "$W/staff/.ht.sqlite" "Qx7vKp2LmZowner.private@freemail.example-isp.com"
run --allow-address owner.private@freemail.example-isp.com "$W/staff"
status "characters glued on before an allowlisted address fail" 1
has "they are reported on their own line" "1 allowlisted address(es) with characters glued on before them"
has "with the domain" "    1 *@freemail.example-isp.com"
hasnt "never prints the glued characters" "Qx7vKp2LmZ"
has "points to --allow-glued-address" "--allow-glued-address"
run --allow-address owner.private@freemail.example-isp.com --allow-glued-address "$W/staff"
status "--allow-glued-address passes them" 0
has "and counts them" "1 allowlisted address(es) with characters glued on before them passed"
blob "$W/staff/.ht.sqlite" "customer.owner.private@freemail.example-isp.com"
run --allow-address owner.private@freemail.example-isp.com "$W/staff"
status "a longer address that ends in the allowlisted one fails" 1
blob "$W/staff/.ht.sqlite" "nicenamestaff@shop.example.jp"
run --allow-address staff@shop.example.jp --allow-domain shop.example.jp "$W/staff"
status "characters glued before an address in an allowlisted domain pass" 0
blob "$W/staff/.ht.sqlite" "owner.private@freemail.example-isp.com.attacker.example"
run --allow-address owner.private@freemail.example-isp.com "$W/staff"
status "an allowlisted address followed by a dot and more labels is a different address" 1
printf '# staff and store\nowner.private@freemail.example-isp.com\nshop.example.jp  # store domain\n\n' >"$W/allow.txt"
blob "$W/staff/.ht.sqlite" "owner.private@freemail.example-isp.com" "info@shop.example.jp"
run --allow-file "$W/allow.txt" "$W/staff"
status "--allow-file reads addresses and domains (comments, blanks ignored)" 0
run --allow-file "$W/missing.txt" "$W/staff"
status "--allow-file with a missing file is a usage error" 2

# Generated documents and archives cannot be checked, so they fail ---------------------------------
mkdir -p "$W/uploads/wpo_wcpdf_abc/attachments/document-1" "$W/uploads/2026/09"
printf '%%PDF-1.4 receipt' >"$W/uploads/wpo_wcpdf_abc/attachments/document-1/receipt-1.pdf"
run "$W/uploads"
status "a generated receipt PDF fails" 1
has "explains the receipts" "generated document(s)"
rm -rf "$W/uploads/wpo_wcpdf_abc"
printf '%%PDF-1.4 catalog' >"$W/uploads/2026/09/catalog.pdf"
run "$W/uploads"
status "a directory with nothing scannable is a usage error, not a pass" 2
has "asks to check the path" "check the path"
blob "$W/uploads/2026/09/import.csv" "customer2@example.com"
run "$W/uploads"
status "an ordinary media PDF does not fail" 0
printf 'x' | gzip >"$W/uploads/backup.sql.gz"
run "$W/uploads"
status "a compressed archive fails" 1
has "names the archive" "backup.sql.gz"
run "$W/uploads/backup.sql.gz"
status "a compressed archive given as the path fails" 1
has "says it cannot be read" "a compressed archive that this scan cannot read"
rm -f "$W/uploads/backup.sql.gz"
mkdir -p "$W/uploads/wpo_wcpdf_abc/attachments/document-1"
printf '%%PDF-1.4 receipt' >"$W/uploads/wpo_wcpdf_abc/attachments/document-1/Receipt-1.PDF"
run "$W/uploads/wpo_wcpdf_abc/attachments/document-1/Receipt-1.PDF"
status "a generated receipt given as the path fails" 1
has "explains the receipt" "a generated document"
rm -rf "$W/uploads/wpo_wcpdf_abc"

# A SQL backup passed directly -------------------------------------------------------------------
printf "INSERT INTO wp_users VALUES (5,'x','x','x','someone@docomo.example.jp');\n" >"$W/before-pull.sql"
run "$W/before-pull.sql"
status "a SQL backup with an address fails" 1

# The whole local part is read: characters such as = belong to the address ----------------------
mkdir -p "$W/local"
printf "INSERT INTO wp_users VALUES (1,'owner','owner.private@freemail.example-isp.com');\n{\"email\":\"owner.private@freemail.example-isp.com\"}\n" >"$W/local/dump.sql"
run --allow-address owner.private@freemail.example-isp.com "$W/local/dump.sql"
status "an allowlisted address quoted in SQL or JSON passes (a leading apostrophe is a quote)" 0
printf "INSERT INTO wp_users VALUES (6,'x','customer=owner.private@freemail.example-isp.com');\n" >"$W/local/dump.sql"
run --allow-address owner.private@freemail.example-isp.com "$W/local/dump.sql"
status "customer=<allowlisted address> is a different address and fails" 1
has "it is reported as glued on before" "1 allowlisted address(es) with characters glued on before them"
printf "INSERT INTO wp_users VALUES (7,'x','o'owner.private@freemail.example-isp.com');\n" >"$W/local/dump.sql"
run --allow-address owner.private@freemail.example-isp.com "$W/local/dump.sql"
status "an apostrophe inside the local part belongs to the address" 1

# A file that cannot be read is not a clean file ---------------------------------------------------
mkdir -p "$W/unread"
blob "$W/unread/.ht.sqlite" "customer12@example.com"
chmod 000 "$W/unread/.ht.sqlite"
run "$W/unread/.ht.sqlite"
status "an unreadable database is an incomplete scan (exit 2), not OK" 2
has "names the file" "could not be read"
hasnt "does not say OK" "OK: scanned"
blob "$W/unread/leak.sql" "someone@docomo.example.jp"
run "$W/unread"
status "an unreadable file wins over a finding elsewhere (exit 2)" 2
has "the finding is still printed" "*@docomo.example.jp"
chmod 600 "$W/unread/.ht.sqlite"
mkdir -p "$W/shim"
printf '#!/bin/sh\nexit 1\n' >"$W/shim/strings"
chmod +x "$W/shim/strings"
OUT="$(PATH="$W/shim:$PATH" bash "$SCRIPT" "$W/before-pull.sql" 2>&1)"
RC=$?
status "a strings that fails makes the scan incomplete (exit 2), not OK" 2

# A subdirectory that cannot be listed hides its files: the scan is incomplete --------------------
mkdir -p "$W/tree/locked"
blob "$W/tree/clean.sql" "customer12@example.com"
blob "$W/tree/locked/leak.sql" "someone@docomo.example.jp"
chmod 000 "$W/tree/locked"
run "$W/tree"
status "an unlistable subdirectory makes the scan incomplete (exit 2), not OK" 2
has "says the directory could not be fully listed" "part of it could not be listed"
hasnt "does not say OK" "OK: scanned"
chmod 700 "$W/tree/locked"

# Digits after a TLD are the next column glued on (no TLD ends in a digit) -------------------------
mkdir -p "$W/hpos"
blob "$W/hpos/.ht.sqlite" "customer5@example.com2026-11-26 12:00:00"
run "$W/hpos"
status "an anonymized HPOS row (billing_email, then the date column) passes" 0

# Phones are informational -----------------------------------------------------------------------
blob "$W/clean/.ht.sqlite" "customer12@example.com" "090-1234-5678" "000-0000-0000"
run --phones "$W/clean"
status "phones do not change the exit status" 0
has "phones are masked" "090-1234-****"
hasnt "the fake phone is not listed" "000-0000-****"

# Usage errors -----------------------------------------------------------------------------------
run
status "no path is a usage error" 2
run "$W/does-not-exist"
status "a missing path is a usage error" 2
run --nope "$W/clean"
status "an unknown option is a usage error" 2

echo
echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" -eq 0 ]
