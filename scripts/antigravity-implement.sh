#!/usr/bin/env bash
# clean repository だけを対象に agy へ実装を委任し、終了後にGit不変条件を検収する。
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
WRAPPER="$SCRIPT_DIR/antigravity-wrapper.sh"
VERIFY="$SCRIPT_DIR/antigravity-verify.sh"
ERROR='[ANTIGRAVITY_IMPLEMENT_ERROR]'
die() { printf '%s %s\n' "$ERROR" "$*" >&2; exit 1; }
b64e() { printf '%s' "$1" | base64 | tr -d '\r\n'; }
b64d() {
    if printf '' | base64 --decode >/dev/null 2>&1; then
        printf '%s' "$1" | base64 --decode 2>/dev/null
    else
        printf '%s' "$1" | base64 -D 2>/dev/null
    fi
}
# Display-only: join an array with commas, replacing embedded newlines with the
# literal text "\n" so a single log line cannot be split by a crafted filename.
# Never feed this back into comparison logic -- arrays are the source of truth.
display_join() {
    local out='' first=1 p esc
    for p in "$@"; do
        esc="${p//$'\n'/\\n}"
        [[ "$first" -eq 1 ]] || out+=','
        out+="$esc"
        first=0
    done
    printf '%s' "$out"
}

# Git execution guard: a file change under .git (config, config.worktree, commondir, hooks/*) can make the
# next git command run arbitrary code (core.fsmonitor, core.pager, diff.external, hooks ...). So the state of
# these files is recorded before agy starts, and after agy exits it is compared by reading the files directly,
# before any git command runs. This code never calls git.
# Record format (one entry per path; antigravity-implement.ps1 uses the same format except that its "file"
# entries have no executable-bit field, because Windows has no exec bit and Git for Windows does not gate
# hooks on it; snapshots are never exchanged between the two scripts):
#   file <sha256 of the content> <x|->  a regular file; x / - = executable bit set / not set (shell test -x)
#   symlink <link target string>      a symbolic link: never followed when walking a directory
#   other                             anything else (FIFO, device, socket): only the kind, never opened
#   dir / missing                     a directory marker / a path that does not exist (so a later creation is a change)
# Directories are descended into (except links). A link found in a hooks directory also gets a
# "<path> (link content)" entry for what is behind it (file entry, dir, other or missing; never descended into).
# A hooks directory that is itself a link is recorded as the
# link entry plus, under "<path> (link content)", the tree behind it (its files are keyed below the link path).
# Hooks are recorded for <common>/hooks and for EVERY core.hooksPath value found in any parsed config file
# (precedence is not evaluated; relative values are relative to the working tree root).
# Any failure to list, open, hash or resolve something makes guard_collect return 1 (message in GUARD_ERR);
# the callers then stop without running git.
GUARD_ERR=''
GUARD_HP=(); GUARD_HOOKS=(); GUARD_INC=()
declare -A GUARD_STACK=() GUARD_DONE=()
guard_entry() {
    local f="$1" t
    if [[ -L "$f" ]]; then
        t="$(readlink -- "$f")" || return 1
        printf 'symlink %s' "$t"; return 0
    fi
    [[ -d "$f" ]] && return 1                      # directories are never entries
    [[ -f "$f" ]] || { printf 'other'; return 0; }   # FIFO, device, socket ...: only the kind, never opened
    guard_sha "$f"
}
guard_sha() {
    # guard_sha FILE: prints "file <sha256>" of the content (read through links)
    local h
    if command -v sha256sum >/dev/null 2>&1; then h="$(sha256sum -- "$1")" || return 1
    else h="$(shasum -a 256 -- "$1")" || return 1; fi
    h="${h#\\}"; h="${h%% *}"
    [[ "$h" =~ ^[0-9a-f]{64}$ ]] || return 1
    # the executable bit is part of the entry: making an existing hook executable activates it without
    # changing its content (shell test only, no stat)
    if [[ -x "$1" ]]; then printf 'file %s x' "$h"; else printf 'file %s -' "$h"; fi
}
# --- config include following (git's include.path / includeIf.<condition>.path), parsed without git ---
# The parser mirrors git's config.c: case-insensitive section and variable names, "..." subsections, quoted
# values with \n \t \b \\ \" escapes, ; and # comments, backslash-newline continuation, CRLF, leading BOM.
# Anything it cannot parse, and anything it cannot resolve (~user/, %(prefix)/, empty paths, a directory as the
# target, nesting deeper than 10, a cycle), is a failure: the guard stops instead of guessing.
# Conditions of includeIf are never evaluated: every includeIf target is followed.
guard_is_space() { [[ "$1" == ' ' || "$1" == $'\t' || "$1" == $'\n' || "$1" == $'\r' ]]; }
guard_parse_config() {
    # guard_parse_config TEXT: fills GUARD_INC with the values of every "path" variable of include/includeIf sections
    local LC_ALL=C
    local t="$1" n i=0 c sec first name val quote space comment isinc=0 hassub=0 iscore=0
    GUARD_INC=(); GUARD_HOOKS=()
    n=${#t}
    while (( i < n )); do
        c="${t:i:1}"
        if guard_is_space "$c"; then i=$((i + 1)); continue; fi
        if [[ "$c" == '#' || "$c" == ';' ]]; then
            while (( i < n )) && [[ "${t:i:1}" != $'\n' ]]; do i=$((i + 1)); done
            continue
        fi
        if [[ "$c" == '[' ]]; then
            i=$((i + 1)); sec=''; hassub=0
            while :; do
                (( i < n )) || return 1
                c="${t:i:1}"; i=$((i + 1))
                if [[ "$c" == ']' ]]; then break; fi
                if guard_is_space "$c"; then
                    [[ "$c" != $'\n' ]] || return 1
                    while :; do
                        (( i < n )) || return 1
                        c="${t:i:1}"; i=$((i + 1))
                        [[ "$c" != $'\n' ]] || return 1
                        guard_is_space "$c" || break
                    done
                    [[ "$c" == '"' ]] || return 1
                    while :; do
                        (( i < n )) || return 1
                        c="${t:i:1}"; i=$((i + 1))
                        [[ "$c" != $'\n' ]] || return 1
                        [[ "$c" != '"' ]] || break
                        if [[ "$c" == '\' ]]; then
                            (( i < n )) || return 1
                            c="${t:i:1}"; i=$((i + 1))
                            [[ "$c" != $'\n' ]] || return 1
                        fi
                    done
                    (( i < n )) && [[ "${t:i:1}" == ']' ]] || return 1
                    i=$((i + 1)); hassub=1; break
                fi
                case "$c" in
                    [a-zA-Z0-9.-]) sec+="$c" ;;
                    *) return 1 ;;
                esac
            done
            sec="${sec,,}"; first="${sec%%.*}"
            if [[ "$first" == include || "$first" == includeif ]]; then isinc=1; else isinc=0; fi
            # core.hooksPath lives in the plain [core] section (no subsection)
            if [[ "$sec" == core && "$hassub" -eq 0 ]]; then iscore=1; else iscore=0; fi
            continue
        fi
        case "$c" in
            [a-zA-Z]) ;;
            *) return 1 ;;
        esac
        name=''
        while (( i < n )); do
            c="${t:i:1}"
            case "$c" in
                [a-zA-Z0-9-]) name+="$c"; i=$((i + 1)) ;;
                *) break ;;
            esac
        done
        name="${name,,}"
        while (( i < n )) && [[ "${t:i:1}" == ' ' || "${t:i:1}" == $'\t' ]]; do i=$((i + 1)); done
        if (( i >= n )) || [[ "${t:i:1}" == $'\n' ]]; then
            # a variable without a value: git refuses a valueless include path, so do we
            if (( isinc )) && [[ "$name" == path ]]; then return 1; fi
            if (( iscore )) && [[ "$name" == hookspath ]]; then return 1; fi
            continue
        fi
        [[ "${t:i:1}" == '=' ]] || return 1
        i=$((i + 1))
        val=''; quote=0; space=0; comment=0
        while :; do
            if (( i >= n )); then c=$'\n'; else c="${t:i:1}"; i=$((i + 1)); fi
            if [[ "$c" == $'\n' ]]; then
                (( quote == 0 )) || return 1
                break
            fi
            if (( comment )); then continue; fi
            if (( quote == 0 )) && guard_is_space "$c"; then
                if [[ -n "$val" ]]; then space=$((space + 1)); fi
                continue
            fi
            if (( quote == 0 )) && [[ "$c" == ';' || "$c" == '#' ]]; then comment=1; continue; fi
            while (( space > 0 )); do val+=' '; space=$((space - 1)); done
            if [[ "$c" == '\' ]]; then
                if (( i >= n )); then c=$'\n'; else c="${t:i:1}"; i=$((i + 1)); fi
                case "$c" in
                    $'\n') ;;
                    t) val+=$'\t' ;;
                    b) val+=$'\b' ;;
                    n) val+=$'\n' ;;
                    '\') val+='\' ;;
                    '"') val+='"' ;;
                    *) return 1 ;;
                esac
                continue
            fi
            if [[ "$c" == '"' ]]; then quote=$((1 - quote)); continue; fi
            val+="$c"
        done
        if (( isinc )) && [[ "$name" == path ]]; then GUARD_INC+=("$val"); fi
        if (( iscore )) && [[ "$name" == hookspath ]]; then GUARD_HOOKS+=("$val"); fi
    done
    return 0
}
guard_is_abs() {
    # guard_is_abs PATH: is PATH absolute for the git that runs here? Drive-letter and UNC forms count only on
    # Windows (Git Bash / Cygwin); elsewhere git treats "C:/x" and "\\x" as relative names.
    [[ "$1" == /* ]] && return 0
    case "${OSTYPE:-}" in
        msys*|cygwin*) [[ "$1" =~ ^[A-Za-z]:[\\/] || "$1" == '\\'* ]] && return 0 ;;
    esac
    return 1
}
guard_resolve_include() {
    # guard_resolve_include VALUE INCLUDING_FILE: sets GUARD_RESOLVED (git rules: ~/ = home, relative = next to the
    # including file; ~user/ and %(prefix)/ are not supported and fail)
    local v="$1" from="$2"
    GUARD_RESOLVED=''
    [[ -n "$v" ]] || return 1
    case "$v" in
        '~/'*) [[ -n "${HOME:-}" ]] || return 1; GUARD_RESOLVED="$HOME/${v#\~/}"; return 0 ;;
        '~'*) return 1 ;;
        '%(prefix)/'*) return 1 ;;
    esac
    if guard_is_abs "$v"; then GUARD_RESOLVED="$v"; else GUARD_RESOLVED="${from%/*}/$v"; fi
    return 0
}
guard_record() {
    # guard_record KEY FILE ARRAYNAME: records a top-level guard file (config, config.worktree, .git file, commondir).
    # When it is a link, the target string is not enough: the content behind it is recorded too, under
    # "KEY (link content)", like include targets. A directory behind the link fails; a dangling link is "missing".
    local key="$1" f="$2" e
    local -n _gr="$3"
    e="$(guard_entry "$f")" || return 1
    _gr["$key"]="$e"
    [[ -L "$f" ]] || return 0
    if [[ -f "$f" ]]; then
        e="$(guard_sha "$f")" || return 1
        _gr["$key (link content)"]="$e"
    elif [[ -e "$f" ]]; then return 1
    else _gr["$key (link content)"]="missing"; fi
    return 0
}
guard_add_config() {
    # guard_add_config FILE DEPTH ARRAYNAME: parses FILE (an already recorded config file) and records every include target
    local f="$1" depth="$2" text target v e k
    local -n _gg="$3"
    local -a incs
    if (( depth > 10 )); then GUARD_ERR="config include nesting is deeper than 10 at $f"; return 1; fi
    if [[ "${GUARD_STACK[$f]-}" == 1 ]]; then GUARD_ERR="config include cycle at $f"; return 1; fi
    if [[ -n "${GUARD_DONE[$f]+x}" ]]; then return 0; fi
    GUARD_STACK["$f"]=1
    if ! text="$(cat -- "$f" && printf x)"; then GUARD_ERR="cannot read config file $f"; return 1; fi
    text="${text%x}"
    text="${text//$'\r\n'/$'\n'}"
    # Test the prefix first: without a BOM, "${text#BOM}" alone takes time quadratic in the size (issue #41).
    if [[ "$text" == $'\xef\xbb\xbf'* ]]; then text="${text#$'\xef\xbb\xbf'}"; fi
    if ! guard_parse_config "$text"; then GUARD_ERR="cannot parse config file $f"; return 1; fi
    incs=("${GUARD_INC[@]+"${GUARD_INC[@]}"}")
    for v in "${GUARD_HOOKS[@]+"${GUARD_HOOKS[@]}"}"; do GUARD_HP+=("$v"); done
    for v in "${incs[@]+"${incs[@]}"}"; do
        guard_resolve_include "$v" "$f" || { GUARD_ERR="cannot resolve include path '$v' in $f"; return 1; }
        target="$GUARD_RESOLVED"
        if [[ -L "$target" ]]; then
            e="$(guard_entry "$target")" || { GUARD_ERR="cannot record included file $target"; return 1; }
            _gg["$target"]="$e"
            if [[ -f "$target" ]]; then
                e="$(guard_sha "$target")" || { GUARD_ERR="cannot record included file $target"; return 1; }
                _gg["$target (link content)"]="$e"
                guard_add_config "$target" $((depth + 1)) "$3" || return 1
            elif [[ -e "$target" ]]; then GUARD_ERR="included path is not a file: $target"; return 1
            else _gg["$target (link content)"]="missing"; fi
        elif [[ -f "$target" ]]; then
            e="$(guard_entry "$target")" || { GUARD_ERR="cannot record included file $target"; return 1; }
            _gg["$target"]="$e"
            guard_add_config "$target" $((depth + 1)) "$3" || return 1
        elif [[ -e "$target" ]]; then GUARD_ERR="included path is not a file: $target"; return 1
        else _gg["$target"]="missing"; fi
    done
    GUARD_STACK["$f"]=0
    GUARD_DONE["$f"]=1
    return 0
}
guard_collect() {
    # guard_collect ARRAYNAME: fills an associative array path -> entry; returns 1 (GUARD_ERR set) on any failure
    local -n _g="$1"
    _g=()
    GUARD_ERR=''
    GUARD_STACK=(); GUARD_DONE=(); GUARD_HP=()
    local dot_git="$ROOT/.git" git_dir common text p c f dir name e
    git_dir="$dot_git"
    if [[ -L "$dot_git" || ! -d "$dot_git" ]]; then
        [[ -f "$dot_git" ]] || { GUARD_ERR="cannot read $dot_git"; return 1; }
        guard_record "$dot_git (gitdir file)" "$dot_git" "$1" || { GUARD_ERR="cannot record $dot_git"; return 1; }
        IFS= read -r text <"$dot_git" || [[ -n "$text" ]] || { GUARD_ERR="cannot read $dot_git"; return 1; }
        text="${text%$'\r'}"
        [[ "$text" == gitdir:* ]] || { GUARD_ERR="$dot_git has no gitdir line"; return 1; }
        p="${text#gitdir:}"; p="${p#"${p%%[![:space:]]*}"}"; p="${p%"${p##*[![:space:]]}"}"
        [[ -n "$p" ]] || { GUARD_ERR="$dot_git has an empty gitdir"; return 1; }
        guard_is_abs "$p" || p="$ROOT/$p"
        git_dir="$p"
        [[ -d "$git_dir" ]] || { GUARD_ERR="gitdir not found: $git_dir"; return 1; }
    fi
    common="$git_dir"
    if [[ -e "$git_dir/commondir" || -L "$git_dir/commondir" ]]; then
        guard_record "$git_dir/commondir" "$git_dir/commondir" "$1" || { GUARD_ERR="cannot record $git_dir/commondir"; return 1; }
        IFS= read -r c <"$git_dir/commondir" || [[ -n "$c" ]] || { GUARD_ERR="cannot read $git_dir/commondir"; return 1; }
        c="${c%$'\r'}"
        [[ -n "$c" ]] || { GUARD_ERR="commondir is empty: $git_dir/commondir"; return 1; }
        guard_is_abs "$c" || c="$git_dir/$c"
        common="$c"
        [[ -d "$common" ]] || { GUARD_ERR="commondir target not found: $common"; return 1; }
    fi
    for dir in "$common" "$git_dir"; do
        for name in config config.worktree; do
            f="$dir/$name"
            if [[ -e "$f" || -L "$f" ]]; then
                guard_record "$f" "$f" "$1" || { GUARD_ERR="cannot record $f"; return 1; }
                guard_add_config "$f" 0 "$1" || return 1     # follow include.path / includeIf.*.path (never evaluates conditions)
            fi
        done
    done
    if [[ -e "$common/hooks" || -L "$common/hooks" ]]; then
        guard_hooks_dir "$common/hooks" "$1" || return 1
    fi
    # every core.hooksPath value found in a parsed config file (no precedence evaluation)
    local v hp
    for v in "${GUARD_HP[@]+"${GUARD_HP[@]}"}"; do
        guard_resolve_hookspath "$v" || { GUARD_ERR="cannot resolve core.hooksPath '$v'"; return 1; }
        hp="$GUARD_RESOLVED"
        guard_hooks_dir "$hp" "$1" || return 1
    done
    return 0
}
guard_resolve_hookspath() {
    # guard_resolve_hookspath VALUE: sets GUARD_RESOLVED. ~/ = home, ~user/ and %(prefix)/ fail, an empty value fails
    # (git does not treat it as "use the default"), a relative path is relative to the working tree root
    local v="$1"
    GUARD_RESOLVED=''
    [[ -n "$v" ]] || return 1
    case "$v" in
        '~/'*) [[ -n "${HOME:-}" ]] || return 1; GUARD_RESOLVED="$HOME/${v#\~/}"; return 0 ;;
        '~'*) return 1 ;;
        '%(prefix)/'*) return 1 ;;
    esac
    if guard_is_abs "$v"; then GUARD_RESOLVED="$v"; else GUARD_RESOLVED="$ROOT/$v"; fi
    return 0
}
guard_hooks_tree() {
    # guard_hooks_tree DIR ARRAYNAME: records every non-directory entry below DIR (a link given as DIR is followed
    # for the command-line argument only; links found below it are entries and are not followed)
    local d="$1" f list errf e
    local -n _ht="$2"
    list="$(mktemp)" || { GUARD_ERR="mktemp failed"; return 1; }
    errf="$list.err"
    if ! find -H "$d" -mindepth 1 ! -type d -print0 >"$list" 2>"$errf"; then
        GUARD_ERR="cannot list $d"; rm -f "$list" "$errf"; return 1
    fi
    while IFS= read -r -d '' f; do
        e="$(guard_entry "$f")" || { GUARD_ERR="cannot record $f"; rm -f "$list" "$errf"; return 1; }
        _ht["$f"]="$e"
        if [[ -L "$f" ]]; then
            # a hook that is a link: git runs what is behind it, so that content is recorded too (a directory
            # behind the link is not descended into: git cannot run it as a hook)
            if [[ -d "$f" ]]; then e="dir"
            elif [[ -f "$f" ]]; then e="$(guard_sha "$f")" || { GUARD_ERR="cannot record $f"; rm -f "$list" "$errf"; return 1; }
            elif [[ -e "$f" ]]; then e="other"
            else e="missing"; fi
            _ht["$f (link content)"]="$e"
        fi
    done <"$list"
    rm -f "$list" "$errf"
    return 0
}
guard_hooks_dir() {
    # guard_hooks_dir DIR ARRAYNAME: records a hooks directory (default or core.hooksPath)
    local d="$1" e
    local -n _hd="$2"
    if [[ -L "$d" ]]; then
        e="$(guard_entry "$d")" || { GUARD_ERR="cannot record $d"; return 1; }
        _hd["$d"]="$e"
        if [[ -d "$d" ]]; then
            _hd["$d (link content)"]="dir"
            guard_hooks_tree "$d" "$2" || return 1
        elif [[ -f "$d" ]]; then
            e="$(guard_sha "$d")" || { GUARD_ERR="cannot record $d"; return 1; }
            _hd["$d (link content)"]="$e"
        elif [[ -e "$d" ]]; then
            _hd["$d (link content)"]="other"
        else _hd["$d (link content)"]="missing"; fi
    elif [[ ! -e "$d" ]]; then
        _hd["$d"]="missing"                         # a later creation shows up as a change
    elif [[ -d "$d" ]]; then
        _hd["$d"]="dir"                             # the existence of a real hooks directory is recorded too
        guard_hooks_tree "$d" "$2" || return 1
    else
        e="$(guard_entry "$d")" || { GUARD_ERR="cannot record $d"; return 1; }
        _hd["$d"]="$e"                              # exists but is neither a directory nor a link: one entry
    fi
    return 0
}
guard_compare() {
    # guard_compare BEFORE AFTER: prints one line per change
    local -n _b="$1" _a="$2"
    local k
    for k in "${!_b[@]}"; do
        if [[ -z "${_a[$k]+x}" ]]; then printf 'removed: %s\n' "$k"
        elif [[ "${_a[$k]}" != "${_b[$k]}" ]]; then printf 'modified: %s\n' "$k"; fi
    done
    for k in "${!_a[@]}"; do [[ -n "${_b[$k]+x}" ]] || printf 'added: %s\n' "$k"; done
}
REPO=''; SPEC_FILE=''; MODEL=''; TIMEOUT=600; ATTACHMENTS=(); SESSION=''; CLOSE_SESSION=0; ADOPT_CHANGES=0
ALLOW_COMMAND=''; ALLOW_COMMAND_SET=0; ALLOW_COMMAND_FILE=''; ALLOW_COMMAND_FILE_SET=0; DANGEROUS=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --repo) [[ $# -ge 2 ]] || die '--repo requires a value.'; REPO="$2"; shift 2 ;;
        --spec-file) [[ $# -ge 2 ]] || die '--spec-file requires a value.'; SPEC_FILE="$2"; shift 2 ;;
        --attachment) [[ $# -ge 2 ]] || die '--attachment requires a value.'; ATTACHMENTS+=("$2"); shift 2 ;;
        --model) [[ $# -ge 2 ]] || die '--model requires a value.'; MODEL="$2"; shift 2 ;;
        --timeout) [[ $# -ge 2 ]] || die '--timeout requires a value.'; TIMEOUT="$2"; shift 2 ;;
        --session) [[ $# -ge 2 ]] || die '--session requires a value.'; SESSION="$2"; shift 2 ;;
        --close-session) CLOSE_SESSION=1; shift ;;
        --adopt-changes) ADOPT_CHANGES=1; shift ;;
        --allow-command)
            [[ $# -ge 2 ]] || die '--allow-command requires a value.'
            [[ "$ALLOW_COMMAND_SET" -eq 0 ]] || die '--allow-command can be given only once (use --allow-command-file for several).'
            ALLOW_COMMAND="$2"; ALLOW_COMMAND_SET=1; shift 2 ;;
        --allow-command-file)
            [[ $# -ge 2 ]] || die '--allow-command-file requires a value.'
            [[ "$ALLOW_COMMAND_FILE_SET" -eq 0 ]] || die '--allow-command-file can be given only once.'
            ALLOW_COMMAND_FILE="$2"; ALLOW_COMMAND_FILE_SET=1; shift 2 ;;
        --dangerously-skip-permissions)
            [[ "$DANGEROUS" -eq 0 ]] || die '--dangerously-skip-permissions can be given only once.'
            DANGEROUS=1; shift ;;
        *) die "Unknown option: $1" ;;
    esac
done
[[ -n "$REPO" ]] || die '--repo is required.'
if [[ "$CLOSE_SESSION" -eq 1 ]]; then
    [[ -n "$SESSION" ]] || die '--close-session requires --session.'
    [[ -z "$SPEC_FILE" ]] || die '--close-session cannot be combined with --spec-file.'
else
    [[ -n "$SPEC_FILE" && -f "$SPEC_FILE" ]] || die '--spec-file must name an existing file.'
fi
if [[ "$ADOPT_CHANGES" -eq 1 && ( -z "$SESSION" || "$CLOSE_SESSION" -eq 1 ) ]]; then
    die '--adopt-changes is only valid when continuing a session.'
fi
if [[ "$CLOSE_SESSION" -eq 1 && ( "$ALLOW_COMMAND_SET" -eq 1 || "$ALLOW_COMMAND_FILE_SET" -eq 1 || "$DANGEROUS" -eq 1 ) ]]; then
    die '--allow-command, --allow-command-file and --dangerously-skip-permissions cannot be combined with --close-session.'
fi
# Opt-in command execution (issue #34): the wrapper checks the key and every command first, in a mode that
# creates nothing, so a rejected opt-in leaves no snapshot, session, lock or temporary file behind.
# The user's --allow-command-file is read exactly once: it is copied to a private temporary file, and both the
# validation and the real run (and the prompt listing) use that copy, so the validated list is the list used.
ALLOW_COPY=''
allow_cleanup() { [[ -z "$ALLOW_COPY" ]] || rm -f "$ALLOW_COPY"; ALLOW_COPY=''; }
trap allow_cleanup EXIT
if [[ "$ALLOW_COMMAND_FILE_SET" -eq 1 ]]; then
    [[ -f "$ALLOW_COMMAND_FILE" ]] || die "Allow command file not found: $ALLOW_COMMAND_FILE"
    ALLOW_COPY="$(mktemp "${TMPDIR:-/tmp}/antigravity_allow.XXXXXX")" || die 'Unable to create temporary allow command file.'
    cp -- "$ALLOW_COMMAND_FILE" "$ALLOW_COPY" || die "Unable to read allow command file: $ALLOW_COMMAND_FILE"
    ALLOW_COMMAND_FILE="$ALLOW_COPY"
fi
if [[ "$ALLOW_COMMAND_SET" -eq 1 || "$ALLOW_COMMAND_FILE_SET" -eq 1 || "$DANGEROUS" -eq 1 ]]; then
    VALIDATE_ARGS=(--validate-exec-opt-in-only)
    if [[ "$ALLOW_COMMAND_SET" -eq 1 ]]; then VALIDATE_ARGS+=(--allow-command "$ALLOW_COMMAND"); fi
    if [[ "$ALLOW_COMMAND_FILE_SET" -eq 1 ]]; then VALIDATE_ARGS+=(--allow-command-file "$ALLOW_COMMAND_FILE"); fi
    [[ "$DANGEROUS" -eq 0 ]] || VALIDATE_ARGS+=(--dangerously-skip-permissions)
    validate_code=0
    "$WRAPPER" "${VALIDATE_ARGS[@]}" || validate_code=$?
    [[ "$validate_code" -eq 0 ]] || exit "$validate_code"
fi
ROOT="$(git -C "$REPO" rev-parse --show-toplevel 2>/dev/null)" || die 'Not a Git repository.'
ROOT="$(cd "$ROOT" && pwd -P)"

SESSION_PATH=''
SNAP_SIDECAR=''
LOCK_PATH=''
LOCK_HELD=0
if [[ -n "$SESSION" ]]; then
    SESSION_DIR="$(dirname "$SESSION")"
    [[ -d "$SESSION_DIR" ]] || die "Session directory not found: $SESSION_DIR"
    # Resolve the parent directory to its real path (follows symlinks) so a
    # symlinked parent cannot be used to smuggle the session inside the repo.
    SESSION_DIR="$(cd "$SESSION_DIR" && pwd -P)"
    SESSION_PATH="$SESSION_DIR/$(basename "$SESSION")"
    [[ "$SESSION_PATH" != "$ROOT" && "$SESSION_PATH" != "$ROOT/"* ]] || die "Session file must be outside the repository: $SESSION"
    SNAP_SIDECAR="$SESSION_PATH.snapshot"
    [[ "$SNAP_SIDECAR" != "$ROOT" && "$SNAP_SIDECAR" != "$ROOT/"* ]] || die "Session snapshot must be outside the repository: $SNAP_SIDECAR"
    # Refuse if either path already exists as a symlink: following it could
    # write session data through an attacker-controlled link.
    [[ ! -L "$SESSION_PATH" ]] || die 'Session file must not be a link.'
    [[ ! -L "$SNAP_SIDECAR" ]] || die 'Session file must not be a link.'
    LOCK_PATH="$SESSION_PATH.lock"
fi

acquire_lock() {
    # Exclusive create: noclobber makes a plain redirect fail if the file
    # already exists, so this can never race past a concurrent run's lock.
    # Scoped to this function only (on/off) so it never affects other writes.
    set -o noclobber
    local ok=0
    printf 'pid=%s time=%s\n' "$$" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >"$LOCK_PATH" 2>/dev/null && ok=1
    set +o noclobber
    if [[ "$ok" -eq 1 ]]; then
        LOCK_HELD=1
        return 0
    fi
    local info=''
    [[ -f "$LOCK_PATH" ]] && info="$(cat "$LOCK_PATH" 2>/dev/null || true)"
    die "Session is locked by another run (lock: $LOCK_PATH, $info). Remove the lock file manually if that run is no longer active."
}
release_lock() {
    allow_cleanup
    [[ "$LOCK_HELD" -eq 1 ]] || return 0
    rm -f "$LOCK_PATH"
    LOCK_HELD=0
}

if [[ "$CLOSE_SESSION" -eq 1 ]]; then
    acquire_lock
    trap release_lock EXIT HUP INT TERM
    [[ -f "$SESSION_PATH" ]] || die "Session file not found: $SESSION"
    rm -f "$SESSION_PATH" "$SNAP_SIDECAR"
    printf '[ANTIGRAVITY_SESSION] closed path=%s\n' "$SESSION_PATH"
    exit 0
fi

if [[ -n "$SESSION_PATH" ]]; then
    acquire_lock
    trap release_lock EXIT HUP INT TERM
fi

# Dirty set as repo-relative NUL-separated paths, loaded into a bash array.
# Rename entries carry two NUL fields (old path, new path); both are kept.
# Fails closed: on any git error the caller must treat the tree as unknown-dirty.
dirty_paths() {
    local -n _out="$1"
    _out=()
    local raw_file entry status path
    raw_file="$(mktemp "${TMPDIR:-/tmp}/antigravity_status.XXXXXX")"
    if ! git -C "$ROOT" -c core.excludesFile= status --porcelain=v1 --untracked-files=all -z >"$raw_file" 2>/dev/null; then
        rm -f "$raw_file"
        die 'Could not read Git status.'
    fi
    while IFS= read -r -d '' entry; do
        [[ ${#entry} -ge 3 ]] || continue
        status="${entry:0:2}"
        path="${entry:3}"
        _out+=("$path")
        if [[ "$status" == *R* ]]; then
            IFS= read -r -d '' path || true
            _out+=("$path")
        fi
    done <"$raw_file"
    rm -f "$raw_file"
}

# Deduplicate an array of NUL-safe strings, output via nameref (sorted, unique).
# Sorting goes through NUL-delimited streams end to end: a path containing a
# newline must never be split by a '\n'-delimited sort/mapfile round trip.
dedup_sorted() {
    local -n _src="$1" _dst="$2"
    local -A seen=()
    local uniq=()
    local p
    for p in "${_src[@]}"; do
        [[ -n "$p" ]] || continue
        [[ -z "${seen[$p]+x}" ]] || continue
        seen[$p]=1
        uniq+=("$p")
    done
    local sorted=()
    if [[ ${#uniq[@]} -gt 0 ]]; then
        mapfile -d '' -t sorted < <(printf '%s\0' "${uniq[@]}" | sort -z)
    fi
    _dst=("${sorted[@]}")
}

read_session_field() {
    # $1=file $2=key ; values are base64-encoded except round which is a plain int.
    awk -F= -v key="$2" '$1==key{print substr($0, length($1)+2); exit}' "$1"
}
count_session_field() {
    awk -F= -v key="$2" '$1==key{c++} END{print c+0}' "$1"
}
read_session_owned() {
    # $1=array name (nameref) $2=session file path
    local -n _out="$1"
    local _sfile="$2"
    _out=()
    local enc dec
    while IFS= read -r enc; do
        [[ -n "$enc" ]] || continue
        dec="$(b64d "$enc")" || die 'Session file is invalid: unreadable owned entry.'
        _out+=("$dec")
    done < <(awk -F= '$1=="owned"{print substr($0, length($1)+2)}' "$_sfile")
}

validate_session_schema() {
    # $1=file ; reject any line that is not a recognized "key=value" field.
    # Fails closed: an unrecognized key or a line without '=' invalidates the
    # whole file, so a future/foreign field can never be silently ignored.
    local sfile="$1" line key
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -n "$line" ]] || continue
        case "$line" in
            *=*) ;;
            *) die "Session file is invalid: malformed line: $line" ;;
        esac
        key="${line%%=*}"
        case "$key" in
            version|repo|snapshot|round|owned) ;;
            *) die "Session file is invalid: unknown field $key" ;;
        esac
    done <"$sfile"
}

validate_owned_path() {
    # Non-empty, relative, forward-slash, no ".." segment, not absolute.
    local p="$1"
    [[ -n "$p" ]] || die 'Session file is invalid: empty owned entry.'
    [[ "$p" != /* ]] || die "Session file is invalid: owned entry is absolute: $p"
    [[ "$p" != *'\'* ]] || die "Session file is invalid: owned entry must use forward slashes: $p"
    local seg
    IFS='/' read -ra _segs <<<"$p"
    for seg in "${_segs[@]}"; do
        [[ "$seg" != '..' ]] || die "Session file is invalid: owned entry contains '..': $p"
    done
}

session_write() {
    # $1=session path $2=snapshot path $3=round $4-... owned entries (array elements)
    local sfile="$1" path="$2" round="$3"
    shift 3
    umask 077
    {
        printf 'version=1\n'
        printf 'repo=%s\n' "$(b64e "$ROOT")"
        printf 'snapshot=%s\n' "$(b64e "$path")"
        printf 'round=%s\n' "$round"
        local p
        for p in "$@"; do
            [[ -n "$p" ]] || continue
            printf 'owned=%s\n' "$(b64e "$p")"
        done
    } >"$sfile"
}

# Create a file exclusively (fails if it already exists), so a pre-existing
# link at that path can never be followed when we first materialize it.
create_exclusive() {
    ( set -o noclobber; : >"$1" ) 2>/dev/null || die "Could not create session file exclusively: $1"
}

IS_CONTINUATION=0
OWNED=()
ROUND=1
SNAP=''

if [[ -n "$SESSION_PATH" && -f "$SESSION_PATH" ]]; then
    IS_CONTINUATION=1
    # --- strict session integrity validation ---
    validate_session_schema "$SESSION_PATH"
    for field in version repo snapshot round; do
        cnt="$(count_session_field "$SESSION_PATH" "$field")"
        [[ "$cnt" -eq 1 ]] || die "Session file is invalid: duplicated or missing '$field' field."
    done
    SVERSION="$(read_session_field "$SESSION_PATH" version)"
    [[ "$SVERSION" == 1 ]] || die 'Session file is invalid: unsupported version.'
    SREPO="$(b64d "$(read_session_field "$SESSION_PATH" repo)")" || die 'Session file is invalid: unreadable repo field.'
    [[ "$SREPO" == "$ROOT" ]] || die "Session belongs to a different repository: $SREPO"
    SNAP="$(b64d "$(read_session_field "$SESSION_PATH" snapshot)")" || die 'Session file is invalid: unreadable snapshot field.'
    [[ "$SNAP" == "$SNAP_SIDECAR" ]] || die "Session file is invalid: unexpected snapshot path: $SNAP"
    [[ -f "$SNAP" ]] || die "Session snapshot not found: $SNAP"
    SROUND="$(read_session_field "$SESSION_PATH" round)"
    [[ "$SROUND" =~ ^[0-9]+$ && "$SROUND" -ge 1 ]] || die "Session file is invalid: round is not a positive integer: $SROUND"
    ROUND=$((SROUND + 1))
    read_session_owned OWNED "$SESSION_PATH"
    for p in "${OWNED[@]}"; do validate_owned_path "$p"; done
    # Verify the sidecar snapshot's own repo field matches before trusting it.
    SNAP_REPO_LINE="$(grep -m1 '^repo=' "$SNAP" 2>/dev/null || true)"
    if [[ -n "$SNAP_REPO_LINE" ]]; then
        SNAP_REPO="$(b64d "${SNAP_REPO_LINE#repo=}")" || die 'Session snapshot is invalid: unreadable repo field.'
        [[ "$SNAP_REPO" == "$ROOT" ]] || die "Session snapshot belongs to a different repository: $SNAP_REPO"
    fi

    dirty_paths CURRENT_DIRTY
    declare -A OWNED_SET=()
    for p in "${OWNED[@]}"; do OWNED_SET["$p"]=1; done
    OUTSIDE=()
    for p in "${CURRENT_DIRTY[@]}"; do
        [[ -n "$p" ]] || continue
        [[ -n "${OWNED_SET[$p]+x}" ]] || OUTSIDE+=("$p")
    done
    dedup_sorted OUTSIDE OUTSIDE
    if [[ ${#OUTSIDE[@]} -gt 0 ]]; then
        if [[ "$ADOPT_CHANGES" -ne 1 ]]; then
            die "Working tree has changes outside this delegation session: $(display_join "${OUTSIDE[@]}")"
        fi
        ADOPTED=("${OWNED[@]}" "${OUTSIDE[@]}")
        dedup_sorted ADOPTED OWNED
        printf '[ANTIGRAVITY_SESSION] adopted=%s paths=%s\n' "${#OUTSIDE[@]}" "$(display_join "${OUTSIDE[@]}")"
        printf 'ANTIGRAVITY: adopted=%s\n' "$(display_join "${OUTSIDE[@]}")" >&2
    fi
else
    if [[ "$ADOPT_CHANGES" -eq 1 ]]; then
        die '--adopt-changes is only valid when continuing a session.'
    fi
    STATUS="$(git -C "$ROOT" -c core.excludesFile= status --porcelain=v1 --untracked-files=all)"
    [[ -z "$STATUS" ]] || die 'Working tree must be clean before delegation.'
    if [[ -n "$SESSION_PATH" ]]; then
        SNAP="$SNAP_SIDECAR"
    else
        SNAP="$(mktemp "${TMPDIR:-/tmp}/antigravity_implement_snapshot.XXXXXX")"
        rm -f "$SNAP"
    fi
    # antigravity-verify.sh already creates the snapshot exclusively (refuses
    # an existing file or symlink at --out), so only the session file itself
    # needs an explicit exclusive create here.
    "$VERIFY" snapshot --repo "$ROOT" --out "$SNAP" >/dev/null
    if [[ -n "$SESSION_PATH" ]]; then
        create_exclusive "$SESSION_PATH"
        session_write "$SESSION_PATH" "$SNAP" 1
    fi
fi

INSTRUCTION="$(mktemp "${TMPDIR:-/tmp}/antigravity_implement_prompt.XXXXXX")"
cleanup() {
    [[ -n "$SESSION_PATH" ]] || rm -f "$SNAP"
    rm -f "$INSTRUCTION"
    release_lock
}
trap cleanup EXIT HUP INT TERM
# Opt-in command execution (issue #34). The wrapper validates the commands and the environment key
# (ANTIGRAVITY_ALLOW_DANGEROUS=1) and rejects before starting agy; this block only forwards the options
# and tells the agent what is allowed (read leniently: a file the wrapper will reject is simply not listed).
ALLOW_FOR_PROMPT=()
if [[ "$ALLOW_COMMAND_SET" -eq 1 && -n "$ALLOW_COMMAND" ]]; then ALLOW_FOR_PROMPT+=("$ALLOW_COMMAND"); fi
if [[ "$ALLOW_COMMAND_FILE_SET" -eq 1 && -f "$ALLOW_COMMAND_FILE" ]]; then
    allow_n=0
    while IFS= read -r allow_line || [[ -n "$allow_line" ]]; do
        allow_n=$((allow_n + 1))
        allow_line="${allow_line%$'\r'}"
        if [[ "$allow_n" -eq 1 ]]; then allow_line="${allow_line#$'\xef\xbb\xbf'}"; fi
        [[ -n "${allow_line//[ $'\t']/}" ]] || continue
        ALLOW_FOR_PROMPT+=("$allow_line")
    done <"$ALLOW_COMMAND_FILE"
fi
{
    cat -- "$SCRIPT_DIR/antigravity-implement-safety.txt"
    if [[ "${#ALLOW_FOR_PROMPT[@]}" -gt 0 || "$DANGEROUS" -eq 1 ]]; then
        printf '\n\n## 実行許可の追記(この呼び出しのみ。第 6 項の例外)\n'
        if [[ "$DANGEROUS" -eq 1 ]]; then
            printf '%s\n' '呼び出し元の明示的な指示により、この呼び出しではシェルコマンドの実行が承認なしで許可されている。'
        fi
        if [[ "${#ALLOW_FOR_PROMPT[@]}" -gt 0 ]]; then
            printf '%s\n' '呼び出し元の明示的な指示により、この呼び出しでは次のコマンドの実行が許可されている(完全一致のみ。引数や形を変えたものは拒否される)。'
            for allow_item in "${ALLOW_FOR_PROMPT[@]}"; do printf -- '- %s\n' "$allow_item"; done
        fi
        printf '%s\n' '許可されたコマンドは、依頼の検証に必要な範囲でだけ実行する。実行した場合は結果を報告し、実行しなかった・できなかったものは `### Verification Plan` に書く。'
        printf '%s' '第 1〜4 項の制約(対象リポジトリ外の変更、`.git`・認証情報・`.env` の変更、破壊的 Git 操作、commit、push、PR 作成、外部への送信、依存追加)は変わらない。許可されたコマンドの実行を口実にこれらを行わない。'
    fi
    printf '\n\n---\n\n'
    cat -- "$SPEC_FILE"
} >"$INSTRUCTION"
ARGS=(--prompt-file "$INSTRUCTION" --workdir "$ROOT" --timeout "$TIMEOUT" --sandbox --agent-mode accept-edits)
if [[ "$ALLOW_COMMAND_SET" -eq 1 ]]; then ARGS+=(--allow-command "$ALLOW_COMMAND"); fi
if [[ "$ALLOW_COMMAND_FILE_SET" -eq 1 ]]; then ARGS+=(--allow-command-file "$ALLOW_COMMAND_FILE"); fi
[[ "$DANGEROUS" -eq 0 ]] || ARGS+=(--dangerously-skip-permissions)
[[ -z "$MODEL" ]] || ARGS+=(--model "$MODEL")
for media in "${ATTACHMENTS[@]}"; do ARGS+=(--attachment "$media"); done
# Git execution guard (every run, every session round): record now (agy has not started), compare right
# after agy and before any git command.
declare -A GUARD_BEFORE=() GUARD_AFTER=()
# A failure to record (before) stops without starting agy: exit 7 [ANTIGRAVITY_GIT_GUARD_FAILED]. A failure to
# compare (after) is treated as a change: exit 6 [ANTIGRAVITY_GIT_CONFIG_CHANGED].
if ! guard_collect GUARD_BEFORE; then
    printf 'ANTIGRAVITY: git guard: cannot record the Git control files: %s\n' "$GUARD_ERR" >&2
    printf '[ANTIGRAVITY_GIT_GUARD_FAILED] The state of the files that control Git execution could not be recorded, so agy was not started and no further git command was run. %s\n' "$GUARD_ERR"
    exit 7
fi
run_code=0
"$WRAPPER" "${ARGS[@]}" || run_code=$?
if guard_collect GUARD_AFTER; then GUARD_CHANGES="$(guard_compare GUARD_BEFORE GUARD_AFTER)"
else GUARD_CHANGES="unverifiable: $GUARD_ERR"; fi
if [[ -n "$GUARD_CHANGES" ]]; then
    while IFS= read -r guard_line; do printf 'ANTIGRAVITY: git guard: %s\n' "$guard_line" >&2; done <<<"$GUARD_CHANGES"
    printf '[ANTIGRAVITY_GIT_CONFIG_CHANGED] Files that control Git execution changed during the run, so no git command was run (no verification, no session update; the working tree was left as is). Changed: %s\n' "$(printf '%s' "$GUARD_CHANGES" | tr '\n' ';' | sed 's/;/; /g; s/; $//')"
    exit 6
fi
check_code=0
"$VERIFY" check --repo "$ROOT" --snapshot "$SNAP" || check_code=$?

# Failure ordering precedence (most severe first):
#   1. session write failure -> exit 4, reporting the wrapper/verify codes too
#   2. verify (check) failure -> its own exit code
#   3. wrapper failure -> its own exit code
#   4. success -> exit 0
session_write_failed=0
if [[ -n "$SESSION_PATH" ]]; then
    dirty_paths FINAL_DIRTY
    NEW_OWNED_RAW=("${OWNED[@]}" "${FINAL_DIRTY[@]}")
    dedup_sorted NEW_OWNED_RAW NEW_OWNED
    if session_write "$SESSION_PATH" "$SNAP" "$ROUND" "${NEW_OWNED[@]}"; then
        printf '[ANTIGRAVITY_SESSION] round=%s owned=%s path=%s\n' "$ROUND" "${#NEW_OWNED[@]}" "$SESSION_PATH"
        printf 'ANTIGRAVITY: owned=%s\n' "$(display_join "${NEW_OWNED[@]}")" >&2
    else
        session_write_failed=1
    fi
fi

if [[ "$session_write_failed" -eq 1 ]]; then
    printf '%s Could not update session file %s (wrapper_exit=%s verify_exit=%s)\n' "$ERROR" "$SESSION_PATH" "$run_code" "$check_code" >&2
    exit 4
fi
[[ "$check_code" -eq 0 ]] || exit "$check_code"
if [[ "$run_code" -ne 0 ]]; then
    printf '%s Antigravity run failed with exit code %s. See the wrapper output above.
' "$ERROR" "$run_code"
    exit "$run_code"
fi
exit 0
