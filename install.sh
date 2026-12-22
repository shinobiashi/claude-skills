#!/usr/bin/env bash
# install.sh — Install (or update) the shared Claude Code skills into ~/.claude/skills/
#
# Usage:
#   bash install.sh                        # install/update every skill in skills/
#   bash install.sh dev-cycle review-loop  # install/update only the named skills (any number of names)
#   bash install.sh --check                # report drift between skills/ and ~/.claude/skills/ (no changes)
#   bash install.sh --check dev-cycle      # compare only the named skills (no "Installed but not in this repo" list)
#   bash install.sh -- dev-cycle           # every argument after "--" is a name
#
# Each name must be spelled as a directory directly under skills/ is spelled, case included
# (one trailing slash is dropped). A name starting with a dot is not a skill, as with no names.
# Every argument is read first: if any option is unknown or any name is not a skill, the
# script lists every such argument and exits 1 before it installs or compares anything.
# -h / --help prints this text only when every other argument is right.
# The script may be run through a symbolic link to it. With no skill in the skills/ beside
# the file the link leads to, it exits 1.
#
# If the installed copy of a skill it would install or compare is a symbolic link
# (~/.claude/skills/<name> -> elsewhere), it lists every such link and exits 1, also
# before it changes anything: rsync --delete would write into what the link points to.
# ~/.claude/skills/ itself may be a link, but not to this repository's skills/ or a directory
# inside it, and a skill in skills/ may not be its installed copy, nor be inside an installed copy
# or hold one (it exits 1 for all).
#
# ~/.claude/skills/ is treated as a build output of this repository:
# edit skills here, run install.sh, and never hand-edit the installed copies.

set -euo pipefail

# The directory of the file a symbolic link to this script leads to (~/bin/install.sh ->
# ~/Dev/claude-skills/install.sh), link after link: skills/ is beside that file. A relative
# link is read from the directory the link is in. No readlink -f: older macOS lacks it. Each
# path goes after "--": one starting with - (bash -- -link) would be read as options.
self="${BASH_SOURCE[0]}"
while [ -L "$self" ]; do
    dir="$(cd -P -- "$(dirname -- "$self")" && pwd)"
    self="$(readlink -- "$self")"
    case "$self" in /*) ;; *) self="${dir}/${self}" ;; esac
done
REPO_DIR="$(cd -P -- "$(dirname -- "$self")" && pwd)"
SKILLS_DIR="${REPO_DIR}/skills"
TARGET_DIR="${CLAUDE_SKILLS_DIR:-${HOME}/.claude/skills}"
MODE="install"
HELP=0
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

# The skills: the directories directly under skills/, as they are spelled there. A glob that
# matches nothing stays a literal "*", hence the -d.
ALL=()
for d in "${SKILLS_DIR}"/*/; do
    [ -d "$d" ] || continue
    ALL+=("$(basename "$d")")
done

# is_skill NAME: NAME is one of the skills, spelled the same. A test with -d would let ALPHA
# through where the disk does not tell it from alpha, and a name starting with a dot, which
# the glob leaves out; "..", "." and "" would make the rsync --delete below write over
# ~/.claude or the whole of ~/.claude/skills.
is_skill() {
    local s
    for s in ${ALL[@]+"${ALL[@]}"}; do
        [ "$s" = "$1" ] && return 0
    done
    return 1
}

# Every argument is read before any is reported, so that one run names every mistake. After
# "--", every argument is a name. One trailing slash is dropped from a name ("dev-cycle/" from
# shell completion is "dev-cycle"); a bad name is listed as given.
unknown=()
bad=()
options=1
for arg in "$@"; do
    if [ "$options" -eq 1 ]; then
        case "$arg" in
            --) options=0; continue ;;
            --check) MODE="check"; continue ;;
            -h|--help) HELP=1; continue ;;
            -*) unknown+=("$arg"); continue ;;
        esac
    fi
    if is_skill "${arg%/}"; then add_name "${arg%/}"; else bad+=("$arg"); fi
done
if [ "${#unknown[@]}" -gt 0 ] || [ "${#bad[@]}" -gt 0 ]; then
    {
        for arg in ${unknown[@]+"${unknown[@]}"}; do echo "install.sh: unknown option: ${arg} (see --help)"; done
        if [ "${#bad[@]}" -gt 0 ]; then
            echo "install.sh: not a skill in skills/ (nothing was installed or compared):"
            for arg in "${bad[@]}"; do echo "  '${arg}'"; done
        fi
    } >&2
    exit 1
fi
if [ "$HELP" -eq 1 ]; then
    usage
    exit 0
fi
if [ "${#ALL[@]}" -eq 0 ]; then
    echo "install.sh: no skills in ${SKILLS_DIR} (nothing was installed or compared)" >&2
    exit 1
fi

if [ "${#NAMES[@]}" -gt 0 ]; then
    SELECTED=("${NAMES[@]}")
else
    SELECTED=("${ALL[@]}")
fi

# The target directory may be a link, but not to this skills/ (~/.claude/skills ->
# ~/Dev/claude-skills/skills, or CLAUDE_SKILLS_DIR set to skills/): each skill would be copied
# onto itself, and without rsync the copy below deletes the skill first (issue #72). --check
# stops too: it would compare each skill with itself.
if [ "$SKILLS_DIR" -ef "$TARGET_DIR" ]; then
    {
        echo "install.sh: the target is this repository's skills/ (nothing was installed or compared):"
        echo "  '${TARGET_DIR}' is '${SKILLS_DIR}'"
        echo "Each skill would be copied onto itself (without rsync, deleted first)."
        echo "Point CLAUDE_SKILLS_DIR (or ~/.claude/skills) at a directory apart from skills/, and run again."
    } >&2
    exit 1
fi

# Nor a directory inside skills/ (CLAUDE_SKILLS_DIR=~/Dev/claude-skills/skills/alpha): each skill
# would be copied into the skills, rsync --delete replacing a skill's directory that has the name
# of another skill, and cp -R copying a skill into itself until the path is too long. The target
# is read as mkdir -p would make it, a name at a time from the deepest of its directories that
# exists: a name that is a directory there (a ".." can lead back to ones that exist) has its links
# resolved, the others are directories mkdir makes, so a ".." after one is the parent of the one
# before it. CDPATH is cleared: cd would look for a relative directory there first, and print
# where it went. Inside is told by -ef on each directory up from there, as the checks above: pwd
# keeps the case a path was typed in, and APFS does not tell SKILLS from skills.
real_target() {
    local dir="$TARGET_DIR" rest="" real part parts=()
    while [ ! -d "$dir" ]; do
        rest="$(basename -- "$dir")${rest:+/$rest}"
        dir="$(dirname -- "$dir")"
    done
    real="$(CDPATH='' cd -P -- "$dir" && pwd)" || return 1
    IFS=/ read -r -a parts <<<"$rest"
    for part in ${parts[@]+"${parts[@]}"}; do
        case "$part" in
            ''|.) ;;
            ..) real="${real%/*}"; real="${real:-/}" ;;
            *)
                real="${real%/}/${part}"
                if [ -d "$real" ]; then real="$(cd -P -- "$real" && pwd)" || return 1; fi
                ;;
        esac
    done
    printf '%s\n' "$real"
}
# within REAL DIR: REAL, a path whose directories that exist have no link in them, is DIR or
# inside it.
within() {
    local up="$1"
    while :; do
        if [ "$up" -ef "$2" ]; then return 0; fi
        [ "$up" != / ] || return 1
        up="${up%/*}"
        up="${up:-/}"
    done
}
target_real="$(real_target)"
if within "$target_real" "$SKILLS_DIR"; then
    {
        echo "install.sh: the target is inside this repository's skills/ (nothing was installed or compared):"
        echo "  '${TARGET_DIR}' is '${target_real}', in '${SKILLS_DIR}'"
        echo "Each skill would be copied into skills/ (with rsync, over a skill's directory named as another skill)."
        echo "Point CLAUDE_SKILLS_DIR (or ~/.claude/skills) at a directory apart from skills/, and run again."
    } >&2
    exit 1
fi

# An installed skill that is a symbolic link: rsync follows a link to a directory, with or
# without a trailing slash on the destination, and replaces what it points to with the skill,
# deleting every file the skill does not have; "--check" would compare what it points to and
# say nothing; other links make the install fail and --check call the skill missing. Checked
# for every selected skill before anything is installed or compared, as the names are. Only
# the entries are checked: the target directory itself may be a link. Each rm line has the
# path in single quotes (a ' in it as '\''), after "--": in bash 3.2, %q left a leading ~
# for the shell to expand into $HOME, and wrote non-ASCII as raw bytes mixed with octal
# escapes; in both, a path starting with - was read as options.
links=()
for skill in "${SELECTED[@]}"; do
    if [ -L "${TARGET_DIR}/${skill}" ]; then links+=("${TARGET_DIR}/${skill}"); fi
done
if [ "${#links[@]}" -gt 0 ]; then
    {
        echo "install.sh: installed skills that are symbolic links (nothing was installed or compared):"
        for link in "${links[@]}"; do echo "  '${link}' -> $(readlink -- "$link")"; done
        echo "Installing would write into what a link to a directory points to (rsync --delete follows it)"
        echo "and fail on any other link; --check would compare what a link points to, or call it missing."
        echo "Remove each link (no trailing slash) and run again:"
        q="'\\''"
        for link in "${links[@]}"; do printf "  rm -- '%s'\n" "${link//\'/$q}"; done
    } >&2
    exit 1
fi

# The same for each selected skill: a skill in skills/ that is a link to its installed copy
# (skills/alpha -> ~/.claude/skills/alpha) is the installed copy, and without rsync the copy
# below would delete the only one. After the links: -ef follows a link, and an installed skill
# that is a link to the skill (~/.claude/skills/alpha -> skills/alpha) is to be removed.
same=()
for skill in "${SELECTED[@]}"; do
    if [ "${SKILLS_DIR}/${skill}" -ef "${TARGET_DIR}/${skill}" ]; then same+=("$skill"); fi
done
if [ "${#same[@]}" -gt 0 ]; then
    {
        echo "install.sh: installed skills that are the skill in skills/ itself (nothing was installed or compared):"
        for skill in "${same[@]}"; do echo "  '${TARGET_DIR}/${skill}' is '${SKILLS_DIR}/${skill}'"; done
        echo "Each would be copied onto itself (without rsync, deleted first). Make skills/<name> the skill's"
        echo "own directory, and run again."
    } >&2
    exit 1
fi

# Nor a selected skill's installed copy and any skill in skills/, where it really is, one inside
# the other. A skill inside a copy (skills/alpha -> ~/.claude/skills/alpha/src, a link into
# another skill's copy, or this repository in one) would be deleted with the copy's other files
# before it is copied (rsync --delete, or rm without rsync); a copy inside a skill
# (skills/alpha -> ~/.claude/skills) would be written into the skill. Each copy is where mkdir -p
# will make it: an installed skill is not a link (checked above).
real_skills=()
for skill in "${ALL[@]}"; do
    real="$(cd -P -- "${SKILLS_DIR}/${skill}" && pwd)" || exit 1
    real_skills+=("$real")
done
overlaps=()
for skill in "${SELECTED[@]}"; do
    copy="${target_real%/}/${skill}"
    for i in "${!ALL[@]}"; do
        if within "${real_skills[$i]}" "$copy"; then
            overlaps+=("'${SKILLS_DIR}/${ALL[$i]}' is '${real_skills[$i]}', in the installed copy '${TARGET_DIR}/${skill}'")
        elif within "$copy" "${real_skills[$i]}"; then
            overlaps+=("the installed copy '${TARGET_DIR}/${skill}' would be '${copy}', in '${SKILLS_DIR}/${ALL[$i]}' (that is '${real_skills[$i]}')")
        fi
    done
done
if [ "${#overlaps[@]}" -gt 0 ]; then
    {
        echo "install.sh: skills in skills/ and installed copies inside one another (nothing was installed or compared):"
        for overlap in "${overlaps[@]}"; do echo "  ${overlap}"; done
        echo "Installing would delete a skill inside a copy with the copy's other files (rsync --delete, or rm"
        echo "without rsync), or write a copy into a skill. Make each skill in skills/ a directory apart from"
        echo "the installed copies, and run again."
    } >&2
    exit 1
fi

install_skill() {
    local skill="$1" src dst
    src="${SKILLS_DIR}/${skill}"
    dst="${TARGET_DIR}/${skill}"
    if [ -d "$dst" ]; then
        echo "  [update]  ${skill}"
    else
        echo "  [install] ${skill}"
    fi
    mkdir -p "$dst"
    if command -v rsync >/dev/null 2>&1; then
        rsync -a --delete --exclude .DS_Store "${src}/" "${dst}/"
    else
        # A fresh directory: "$dst"/* would leave the files whose names start with a dot. Never
        # the skill itself: neither the target nor this skill is the one in skills/ (checked
        # above). A regular file at "$dst" stops at the mkdir -p above, before it is removed.
        rm -rf "${dst:?}" && mkdir "$dst" && cp -R "${src}/." "${dst}/"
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

# --check makes nothing, not even the target: each skill not there is "[missing]".
[ "$MODE" = "check" ] || mkdir -p "$TARGET_DIR"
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
        # As spelled: where the disk does not tell ALPHA from alpha, an ALPHA left in the target
        # is not the skill alpha. A glob that matches nothing stays a literal "*".
        for d in "${TARGET_DIR}"/*/; do
            [ -d "$d" ] || continue
            n="$(basename "$d")"
            is_skill "$n" || echo "  [extra]   ${n}"
        done
    fi
    exit $status
fi

echo ""
echo "Done. Restart Claude Code to pick up new or changed skills."
