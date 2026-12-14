#!/usr/bin/env bash
# install.sh — Install (or update) the shared Claude Code skills into ~/.claude/skills/
#
# Usage:
#   bash install.sh                        # install/update every skill in skills/
#   bash install.sh dev-cycle review-loop  # install/update only the named skills (any number of names)
#   bash install.sh --check                # report drift between skills/ and ~/.claude/skills/ (no changes)
#   bash install.sh --check dev-cycle      # compare only the named skills (no "Installed but not in this repo" list)
#
# Each name must be a directory directly under skills/ (one trailing slash is dropped).
# If any name is not, the script lists every such name and exits 1 before it installs
# or compares anything.
#
# ~/.claude/skills/ is treated as a build output of this repository:
# edit skills here, run install.sh, and never hand-edit the installed copies.

set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SKILLS_DIR="${REPO_DIR}/skills"
TARGET_DIR="${CLAUDE_SKILLS_DIR:-${HOME}/.claude/skills}"
MODE="install"
NAMES=()

# The leading comment block, without the shebang.
usage() { awk 'NR == 1 { next } /^#/ { print; next } { exit }' "${BASH_SOURCE[0]}"; }

# add_name NAME: keep each name once, in the order given.
add_name() {
    local n
    for n in ${NAMES[@]+"${NAMES[@]}"}; do
        [ "$n" = "$1" ] && return 0
    done
    NAMES+=("$1")
}

# Check every name before changing anything. A name must be a skill directory directly
# under skills/: "..", "." or "" would make the rsync --delete below write over
# ~/.claude or the whole of ~/.claude/skills. One trailing slash is dropped
# ("dev-cycle/" from shell completion is "dev-cycle"); a bad name is listed as given.
bad=()
for arg in "$@"; do
    case "$arg" in
        --check) MODE="check" ;;
        -h|--help) usage; exit 0 ;;
        -*) echo "install.sh: unknown option: ${arg} (see --help)" >&2; exit 1 ;;
        *)
            name="${arg%/}"
            case "$name" in
                ''|.|..|*/*) bad+=("$arg") ;;
                *) if [ -d "${SKILLS_DIR}/${name}" ]; then add_name "$name"; else bad+=("$arg"); fi ;;
            esac
            ;;
    esac
done
if [ "${#bad[@]}" -gt 0 ]; then
    echo "install.sh: not a skill in skills/ (nothing was installed or compared):" >&2
    for arg in "${bad[@]}"; do echo "  '${arg}'" >&2; done
    exit 1
fi

if [ "${#NAMES[@]}" -gt 0 ]; then
    SELECTED=("${NAMES[@]}")
else
    SELECTED=()
    for d in "${SKILLS_DIR}"/*/; do SELECTED+=("$(basename "$d")"); done
fi

install_skill() {
    local skill="$1" src dst
    src="${SKILLS_DIR}/${skill}"
    dst="${TARGET_DIR}/${skill}"
    if [ ! -d "$src" ]; then
        echo "  [skip]    ${skill} — not in skills/"
        return
    fi
    if [ -d "$dst" ]; then
        echo "  [update]  ${skill}"
    else
        echo "  [install] ${skill}"
    fi
    mkdir -p "$dst"
    if command -v rsync >/dev/null 2>&1; then
        rsync -a --delete --exclude .DS_Store "${src}/" "${dst}/"
    else
        rm -rf "${dst:?}"/* && cp -R "${src}/." "${dst}/"
    fi
}

check_skill() {
    local skill="$1" src dst
    src="${SKILLS_DIR}/${skill}"
    dst="${TARGET_DIR}/${skill}"
    if [ ! -d "$dst" ]; then
        echo "  [missing] ${skill} — not installed"
        return 1
    fi
    if diff -rq -x .DS_Store "$src" "$dst" >/dev/null; then
        echo "  [ok]      ${skill}"
    else
        echo "  [DRIFT]   ${skill}"
        diff -rq -x .DS_Store "$src" "$dst" | sed 's/^/            /'
        return 1
    fi
}

mkdir -p "$TARGET_DIR"
echo "skills/ → ${TARGET_DIR} (${MODE})"
echo ""
status=0
for skill in "${SELECTED[@]}"; do
    if [ "$MODE" = "check" ]; then
        check_skill "$skill" || status=1
    else
        install_skill "$skill"
    fi
done

if [ "$MODE" = "check" ]; then
    # Only a full comparison can say what is installed but not in this repo.
    if [ "${#NAMES[@]}" -eq 0 ]; then
        echo ""
        echo "Installed but not in this repo:"
        for d in "${TARGET_DIR}"/*/; do
            n="$(basename "$d")"
            [ -d "${SKILLS_DIR}/${n}" ] || echo "  [extra]   ${n}"
        done
    fi
    exit $status
fi

echo ""
echo "Done. Restart Claude Code to pick up new or changed skills."
