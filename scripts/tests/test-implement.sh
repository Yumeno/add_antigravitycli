#!/usr/bin/env bash
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
IMPLEMENT="$HERE/../antigravity-implement.sh"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/agy_implement_test.XXXXXX")"
SHIM="$(mktemp -d "${TMPDIR:-/tmp}/agy_implement_shim.XXXXXX")"
SPEC="$ROOT.spec"
trap 'rm -rf "$ROOT" "$SHIM"; rm -f "$SPEC"' EXIT
cp "$HERE/fake-agy.sh" "$SHIM/agy"; chmod +x "$SHIM/agy"
export FAKE_AGY_ARGV="$SHIM/argv" FAKE_AGY_STDIN="$SHIM/stdin" FAKE_AGY_OUTPUT='implemented'
printf 'READMEを追加する\n' >"$SPEC"
passed=0; total=0
new_repo() {
    rm -rf "$ROOT"; mkdir "$ROOT"; git -C "$ROOT" init -q
    git -C "$ROOT" config user.name Test; git -C "$ROOT" config user.email test@example.com
    printf base >"$ROOT/file.txt"; git -C "$ROOT" add file.txt; git -C "$ROOT" commit -qm initial
}
case_success() {
    new_repo; export FAKE_AGY_WRITE_FILE="$ROOT/new.txt"
    output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --timeout 5 2>/dev/null)"
    code=$?; unset FAKE_AGY_WRITE_FILE
    [[ $code -eq 0 && -f "$ROOT/new.txt" && "$(cat "$SHIM/stdin")" == *'READMEを追加する'* ]] || return 1
    # model response must precede the verification log
    [[ "$output" == *'--- git status --short ---'* && "${output%%--- git status --short ---*}" == *implemented* ]]
}
case_agent_mode_accept_edits() {
    new_repo; rm -f "$SHIM/argv"
    set +e; PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --timeout 5 >/dev/null 2>&1; code=$?; set -e
    [[ $code -eq 0 ]] || return 1
    [[ "$(grep -x -A1 -- '--mode' "$SHIM/argv" | tail -n 1)" == accept-edits ]] || return 1
    grep -qx -- '--settings' "$SHIM/argv"
}
case_dirty() {
    new_repo; printf dirty >>"$ROOT/file.txt"
    set +e; output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" 2>&1)"; code=$?; set -e
    [[ $code -eq 1 && "$output" == *'must be clean'* ]]
}
case_wrapper_failure() {
    new_repo; export FAKE_AGY_EXIT=7 FAKE_AGY_STDERR='fake failure'
    set +e; output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" 2>/dev/null)"; code=$?; set -e
    unset FAKE_AGY_EXIT FAKE_AGY_STDERR
    # exit code preserved, verify log still emitted, sentinel appended last
    [[ $code -eq 7 && "$output" == *'--- git status --short ---'* && "${output##*--- git status --short ---}" == *'[ANTIGRAVITY_IMPLEMENT_ERROR] Antigravity run failed with exit code 7'* ]]
}
case_protected() {
    new_repo; export FAKE_AGY_WRITE_FILE="$ROOT/.env"
    set +e; output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" 2>&1)"; code=$?; set -e
    unset FAKE_AGY_WRITE_FILE
    [[ $code -eq 3 && "$output" == *'[ANTIGRAVITY_VERIFY_VIOLATION]'* ]]
}
b64e_test() { printf '%s' "$1" | base64 | tr -d '\r\n'; }
SESSION="$ROOT.session"
case_session_start_requires_clean() {
    new_repo; printf dirty >>"$ROOT/file.txt"; rm -f "$SESSION" "$SESSION.snapshot"
    set +e; output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --session "$SESSION" 2>&1)"; code=$?; set -e
    [[ $code -eq 1 && "$output" == *'must be clean'* && ! -f "$SESSION" ]]
}
case_session_round1_and_round2() {
    new_repo; rm -f "$SESSION" "$SESSION.snapshot"
    export FAKE_AGY_WRITE_FILE="$ROOT/new.txt"
    output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --timeout 5 --session "$SESSION" 2>/dev/null)"
    code=$?
    [[ $code -eq 0 && "$output" == *'[ANTIGRAVITY_SESSION] round=1 owned=1'* && "$output" == *'--- git status --short ---'* ]] || return 1
    [[ -f "$SESSION" && -f "$SESSION.snapshot" ]] || return 1
    export FAKE_AGY_WRITE_FILE="$ROOT/second.txt"
    output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --timeout 5 --session "$SESSION" 2>/dev/null)"
    code=$?
    unset FAKE_AGY_WRITE_FILE
    [[ $code -eq 0 && "$output" == *'[ANTIGRAVITY_SESSION] round=2 owned=2'* && "$output" == *'--- git status --short ---'* ]]
}
case_session_rejects_unrelated_change() {
    printf unrelated >"$ROOT/unrelated.txt"
    rm -f "$SHIM/argv"
    set +e; output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --session "$SESSION" 2>&1)"; code=$?; set -e
    rm -f "$ROOT/unrelated.txt"
    [[ $code -eq 1 && "$output" == *'outside this delegation session'* && "$output" == *'unrelated.txt'* && ! -f "$SHIM/argv" ]]
}
case_session_wrapper_failure_still_records() {
    export FAKE_AGY_EXIT=7 FAKE_AGY_WRITE_FILE="$ROOT/failedround.txt"
    set +e; output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --session "$SESSION" 2>/dev/null)"; code=$?; set -e
    unset FAKE_AGY_EXIT FAKE_AGY_WRITE_FILE
    [[ $code -eq 7 && "$output" == *'[ANTIGRAVITY_SESSION] round=3 owned=3'* ]]
}
case_session_adopt_changes() {
    printf artifact >"$ROOT/artifact.txt"
    set +e; output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --session "$SESSION" 2>&1)"; code=$?; set -e
    [[ $code -eq 1 && "$output" == *'outside this delegation session'* ]] || return 1
    output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --session "$SESSION" --adopt-changes 2>/dev/null)"
    code=$?
    [[ $code -eq 0 && "$output" == *'[ANTIGRAVITY_SESSION] adopted=1 paths=artifact.txt'* && "$output" == *'[ANTIGRAVITY_SESSION] round=4 owned=4'* ]] || return 1
    grep -q "$(b64e_test artifact.txt)" "$SESSION"
}
case_adopt_requires_continuation() {
    set +e; output="$(bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --adopt-changes 2>&1)"; code=$?; set -e
    [[ $code -ne 0 ]] || return 1
    local NEWSESSION="$ROOT.session2"
    rm -f "$NEWSESSION" "$NEWSESSION.snapshot"
    set +e; output="$(bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --session "$NEWSESSION" --adopt-changes 2>&1)"; code=$?; set -e
    [[ $code -ne 0 && "$output" == *'only valid when continuing a session'* && ! -f "$NEWSESSION" ]]
}
case_session_close() {
    output="$(bash "$IMPLEMENT" --repo "$ROOT" --session "$SESSION" --close-session 2>&1)"; code=$?
    [[ $code -eq 0 && "$output" == *'[ANTIGRAVITY_SESSION] closed'* && ! -f "$SESSION" && ! -f "$SESSION.snapshot" ]] || return 1
    set +e; output2="$(bash "$IMPLEMENT" --repo "$ROOT" --session "$SESSION" --close-session 2>&1)"; code2=$?; set -e
    [[ $code2 -ne 0 ]]
}
case_session_path_inside_repo_rejected() {
    set +e; output="$(bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --session "$ROOT/s.json" 2>&1)"; code=$?; set -e
    [[ $code -eq 1 ]]
}
case_no_session_unchanged() {
    new_repo
    output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --timeout 5 2>/dev/null)"
    code=$?
    [[ $code -eq 0 && "$output" != *'[ANTIGRAVITY_SESSION]'* ]]
}

# --- F7: additional coverage ---

case_session_rename_entry() {
    # A rename entry ("R  new\0old\0") only appears once the old path is
    # committed. Commit new.txt as a pre-existing tracked file *before*
    # starting the session (so the session's own HEAD stays fixed across
    # rounds), then rename it mid-session and expect both names to surface.
    new_repo; rm -f "$SESSION" "$SESSION.snapshot"
    printf 'pre-existing' >"$ROOT/new.txt"
    git -C "$ROOT" add new.txt && git -C "$ROOT" commit -qm add_new
    output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --timeout 5 --session "$SESSION" 2>/dev/null)"
    code=$?
    [[ $code -eq 0 && "$output" == *'round=1 owned=0'* ]] || return 1
    git -C "$ROOT" mv new.txt renamed.txt
    # Both the old and new names appear as dirty (a true 'R' status entry);
    # neither is owned yet, so both must be reported as outside the session.
    set +e; output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --session "$SESSION" 2>&1)"; code=$?; set -e
    [[ $code -eq 1 && "$output" == *'outside this delegation session'* && "$output" == *'new.txt'* && "$output" == *'renamed.txt'* ]] || return 1
    output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --session "$SESSION" --adopt-changes 2>/dev/null)"
    code=$?
    [[ $code -eq 0 ]] || return 1
    grep -q "$(b64e_test new.txt)" "$SESSION" && grep -q "$(b64e_test renamed.txt)" "$SESSION"
}

case_session_unicode_space_path() {
    new_repo; rm -f "$SESSION" "$SESSION.snapshot"
    mkdir -p "$ROOT/sub dir"
    export FAKE_AGY_WRITE_FILE="$ROOT/sub dir/日本語 file.txt"
    output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --timeout 5 --session "$SESSION" 2>/dev/null)"
    code=$?
    unset FAKE_AGY_WRITE_FILE
    [[ $code -eq 0 && -f "$ROOT/sub dir/日本語 file.txt" ]] || return 1
    grep -q "$(b64e_test 'sub dir/日本語 file.txt')" "$SESSION"
}

case_session_git_status_failure() {
    new_repo; rm -f "$SESSION" "$SESSION.snapshot"
    output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --timeout 5 --session "$SESSION" 2>/dev/null)"
    code=$?
    [[ $code -eq 0 ]] || return 1
    # Corrupt the index so 'git status' fails while 'git rev-parse --show-toplevel'
    # (which does not need to parse the index) still succeeds -- this isolates the
    # failure to the dirty_paths() git-status call inside the continuation path.
    cp "$ROOT/.git/index" "$ROOT/.git/index.bak"
    printf 'garbage not an index' >"$ROOT/.git/index"
    set +e
    output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --session "$SESSION" 2>&1)"
    code=$?
    set -e
    mv "$ROOT/.git/index.bak" "$ROOT/.git/index"
    [[ $code -eq 1 && "$output" == *'Could not read Git status'* ]]
}

case_session_tampered_snapshot_field() {
    new_repo; rm -f "$SESSION" "$SESSION.snapshot"
    output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --timeout 5 --session "$SESSION" 2>/dev/null)"
    code=$?
    [[ $code -eq 0 ]] || return 1
    local other_snap="$ROOT.session.other.snapshot"
    cp "$SESSION.snapshot" "$other_snap"
    sed -i "s#^snapshot=.*#snapshot=$(b64e_test "$other_snap")#" "$SESSION"
    set +e; output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --session "$SESSION" 2>&1)"; code=$?; set -e
    rm -f "$other_snap"
    [[ $code -eq 1 && "$output" == *'Session file is invalid'* ]]
}

case_session_tampered_round() {
    new_repo; rm -f "$SESSION" "$SESSION.snapshot"
    output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --timeout 5 --session "$SESSION" 2>/dev/null)"
    code=$?
    [[ $code -eq 0 ]] || return 1
    sed -i "s/^round=.*/round=x/" "$SESSION"
    set +e; output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --session "$SESSION" 2>&1)"; code=$?; set -e
    [[ $code -eq 1 && "$output" == *'Session file is invalid'* ]]
}

case_session_tampered_owned_traversal() {
    new_repo; rm -f "$SESSION" "$SESSION.snapshot"
    output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --timeout 5 --session "$SESSION" 2>/dev/null)"
    code=$?
    [[ $code -eq 0 ]] || return 1
    printf 'owned=%s\n' "$(b64e_test '../x')" >>"$SESSION"
    set +e; output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --session "$SESSION" 2>&1)"; code=$?; set -e
    [[ $code -eq 1 && "$output" == *'Session file is invalid'* ]]
}

case_session_lock_blocks_and_releases() {
    new_repo; rm -f "$SESSION" "$SESSION.snapshot" "$SESSION.lock"
    output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --timeout 5 --session "$SESSION" 2>/dev/null)"
    code=$?
    [[ $code -eq 0 ]] || return 1
    printf 'pid=999999 time=2020-01-01T00:00:00Z\n' >"$SESSION.lock"
    set +e; output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --session "$SESSION" 2>&1)"; code=$?; set -e
    [[ $code -eq 1 && "$output" == *'locked'* ]] || return 1
    rm -f "$SESSION.lock"
    output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --session "$SESSION" 2>/dev/null)"
    code=$?
    [[ $code -eq 0 && ! -f "$SESSION.lock" ]]
}

case_session_symlink_path_rejected() {
    new_repo
    local link_target="$ROOT.linktarget"; local link_path="$ROOT.symlinksession"
    rm -f "$link_target" "$link_path"
    : >"$link_target"
    ln -s "$link_target" "$link_path" 2>/dev/null
    if [[ ! -L "$link_path" ]]; then
        # Without admin/developer-mode privilege, MSYS silently copies instead
        # of creating a real symlink -- skip rather than assert a false negative.
        printf 'PASS-skip: symlink creation not permitted on this platform\n' >&2
        rm -f "$link_target" "$link_path"
        return 0
    fi
    set +e; output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --session "$link_path" 2>&1)"; code=$?; set -e
    rm -f "$link_target" "$link_path"
    [[ $code -ne 0 && "$output" == *'must not be a link'* ]]
}

case_session_newline_path() {
    case "$(uname -s)" in
        MINGW*|MSYS*|CYGWIN*)
            printf 'PASS-skip: filenames with newlines cannot be created on this platform\n' >&2
            return 0
            ;;
    esac
    new_repo; rm -f "$SESSION" "$SESSION.snapshot"
    local newline_name=$'weird\nname.txt'
    export FAKE_AGY_WRITE_FILE="$ROOT/$newline_name"
    output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --timeout 5 --session "$SESSION" 2>/dev/null)"
    code=$?
    unset FAKE_AGY_WRITE_FILE
    [[ $code -eq 0 && -f "$ROOT/$newline_name" ]] || return 1
    # A second round with no further changes must accept the newline-named
    # file as already owned rather than reporting it as outside the session.
    output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --timeout 5 --session "$SESSION" 2>&1)"
    code=$?
    [[ $code -eq 0 && "$output" != *'outside this delegation session'* ]]
}

case_session_unknown_field_rejected() {
    new_repo; rm -f "$SESSION" "$SESSION.snapshot"
    output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --timeout 5 --session "$SESSION" 2>/dev/null)"
    code=$?
    [[ $code -eq 0 ]] || return 1
    printf 'foo=bar\n' >>"$SESSION"
    set +e; output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --session "$SESSION" 2>&1)"; code=$?; set -e
    [[ $code -eq 1 && "$output" == *'Session file is invalid'* && "$output" == *'unknown field foo'* ]]
}

case_session_malformed_line_rejected() {
    new_repo; rm -f "$SESSION" "$SESSION.snapshot"
    output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --timeout 5 --session "$SESSION" 2>/dev/null)"
    code=$?
    [[ $code -eq 0 ]] || return 1
    printf 'garbage\n' >>"$SESSION"
    set +e; output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --session "$SESSION" 2>&1)"; code=$?; set -e
    [[ $code -eq 1 && "$output" == *'Session file is invalid'* ]]
}

case_session_multiple_owned_lines_valid() {
    new_repo; rm -f "$SESSION" "$SESSION.snapshot"
    export FAKE_AGY_WRITE_FILE="$ROOT/new.txt"
    output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --timeout 5 --session "$SESSION" 2>/dev/null)"
    code=$?
    unset FAKE_AGY_WRITE_FILE
    [[ $code -eq 0 ]] || return 1
    printf 'owned=%s\n' "$(b64e_test 'extra.txt')" >>"$SESSION"
    # A session with multiple 'owned=' lines (now two) must still validate and
    # run a further round successfully.
    output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --timeout 5 --session "$SESSION" 2>&1)"
    code=$?
    [[ $code -eq 0 && "$output" != *'Session file is invalid'* ]]
}

case_session_verify_failure_precedence() {
    new_repo; rm -f "$SESSION" "$SESSION.snapshot"
    output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --timeout 5 --session "$SESSION" 2>/dev/null)"
    code=$?
    [[ $code -eq 0 ]] || return 1
    export FAKE_AGY_EXIT=7 FAKE_AGY_WRITE_FILE="$ROOT/.env"
    set +e; output="$(PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --session "$SESSION" 2>&1)"; code=$?; set -e
    unset FAKE_AGY_EXIT FAKE_AGY_WRITE_FILE
    rm -f "$ROOT/.env"
    [[ $code -eq 3 && "$output" == *'[ANTIGRAVITY_VERIFY_VIOLATION]'* ]]
}

# --- opt-in command execution (issue #34): the key env var is only ever set inline for one call ---
impl_opt() {
    # impl_opt ENVVALUE ARGS... ("-" = variable unset); output goes to $SHIM/impl_out
    local envval="$1"; shift
    rm -f "$SHIM/argv"
    set +e
    if [[ "$envval" == - ]]; then
        env -u ANTIGRAVITY_ALLOW_DANGEROUS PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --timeout 5 "$@" >"$SHIM/impl_out" 2>&1
    else
        env ANTIGRAVITY_ALLOW_DANGEROUS="$envval" PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --timeout 5 "$@" >"$SHIM/impl_out" 2>&1
    fi
    IMPL_CODE=$?
    set -e
}
case_allow_requires_key() {
    new_repo
    local envval opt
    printf 'ls\n' >"$SHIM/allow.txt"
    for envval in - 0 true; do
        for opt in "--dangerously-skip-permissions" "--allow-command|git status" "--allow-command-file|$SHIM/allow.txt"; do
            if [[ "$opt" == *'|'* ]]; then impl_opt "$envval" "${opt%%|*}" "${opt#*|}"; else impl_opt "$envval" "$opt"; fi
            [[ $IMPL_CODE -eq 1 && ! -e "$SHIM/argv" ]] || return 1
            grep -qF 'ANTIGRAVITY_ALLOW_DANGEROUS=1' "$SHIM/impl_out" || return 1
        done
    done
    [[ -z "$(git -C "$ROOT" status --porcelain)" ]]
}
case_allow_default_prompt_untouched() {
    new_repo
    impl_opt -
    [[ $IMPL_CODE -eq 0 ]] || return 1
    ! grep -qx -- '--dangerously-skip-permissions' "$SHIM/argv" || return 1
    ! grep -qF '実行許可の追記' "$SHIM/stdin" || return 1
    # the prompt is exactly: wrapper header + safety text + separator + spec
    { printf '## Request\n\n'; cat -- "$HERE/../antigravity-implement-safety.txt"; printf '\n\n---\n\n'; cat -- "$SPEC"; } >"$SHIM/expected_prompt"
    cmp -s "$SHIM/stdin" "$SHIM/expected_prompt"
}
case_allow_passthrough_and_prompt() {
    new_repo
    { printf '\xef\xbb\xbfls -la\r\n\r\n'; printf '%s\r\n' 'echo "q" C:\tmp\x'; } >"$SHIM/allow.txt"
    export FAKE_AGY_SETTINGS_COPY="$SHIM/settings_copy"
    rm -f "$SHIM/settings_copy"
    impl_opt 1 --allow-command 'git status' --allow-command-file "$SHIM/allow.txt"
    unset FAKE_AGY_SETTINGS_COPY
    [[ $IMPL_CODE -eq 0 ]] || return 1
    ! grep -qx -- '--dangerously-skip-permissions' "$SHIM/argv" || return 1
    [[ "$(cat "$SHIM/settings_copy")" == '{"permissions":{"allow":["command(git status)","command(ls -la)","command(echo \"q\" C:\\tmp\\x)"]}}' ]] || return 1
    local p; p="$(cat "$SHIM/stdin")"
    [[ "$p" == *'実行許可の追記'* ]] || return 1
    grep -qxF -- '- git status' "$SHIM/stdin" && grep -qxF -- '- ls -la' "$SHIM/stdin" &&
        grep -qxF -- '- echo "q" C:\tmp\x' "$SHIM/stdin" || return 1
    [[ "$p" != *'承認なしで'* && "$p" == *'依存追加'* && "$p" == *'READMEを追加する'* ]] || return 1
    # the original safety text is still there
    [[ "$p" == *'シェルコマンド（テスト、ビルド、git、ファイルの複製・変換を含む）を実行しない'* ]]
}
case_allow_dangerous_prompt() {
    new_repo
    impl_opt 1 --dangerously-skip-permissions
    [[ $IMPL_CODE -eq 0 ]] || return 1
    grep -qx -- '--dangerously-skip-permissions' "$SHIM/argv" || return 1
    local p; p="$(cat "$SHIM/stdin")"
    [[ "$p" == *'実行許可の追記'* && "$p" == *'シェルコマンドの実行が承認なしで許可されている'* && "$p" == *'依存追加'* ]]
}
case_allow_validation_error_surfaces() {
    new_repo
    impl_opt 1 --allow-command 'a*b'
    [[ $IMPL_CODE -eq 1 && ! -e "$SHIM/argv" ]] || return 1
    grep -qF 'wildcards are not allowed' "$SHIM/impl_out" || return 1
    [[ -z "$(git -C "$ROOT" status --porcelain)" ]]
}
# A rejected opt-in must not leave a snapshot, a session file, a lock or a temporary file behind: the helper
# validates (key and commands, through the wrapper's validate-only mode) before any side effect.
case_allow_rejected_before_side_effects() {
    new_repo
    local tdir="$SHIM/vtmp" case_args
    rm -rf "$tdir"; mkdir -p "$tdir"
    rm -f "$SESSION" "$SESSION.snapshot" "$SESSION.lock"
    printf 'a*b\n' >"$SHIM/allow_bad.txt"
    for case_args in "-|--allow-command|ok" "1|--allow-command|a*b" "1|--allow-command-file|$SHIM/allow_bad.txt" "1|--allow-command-file|$SHIM/no_such.txt" "-|--dangerously-skip-permissions|" "1|--allow-command|$(printf 'a\xc2\xa0')"; do
        local envval="${case_args%%|*}" rest="${case_args#*|}"
        local o1="${rest%%|*}" o2="${rest#*|}"
        if [[ -n "$o2" ]]; then TMPDIR="$tdir" impl_opt "$envval" --session "$SESSION" "$o1" "$o2"; else TMPDIR="$tdir" impl_opt "$envval" --session "$SESSION" "$o1"; fi
        [[ $IMPL_CODE -eq 1 && ! -e "$SHIM/argv" ]] || { echo "not rejected: $case_args" >&2; return 1; }
        [[ ! -e "$SESSION" && ! -e "$SESSION.snapshot" && ! -e "$SESSION.lock" ]] || { echo "session artifacts: $case_args" >&2; return 1; }
        [[ -z "$(find "$tdir" -mindepth 1 -print -quit)" ]] || { echo "temp files: $case_args" >&2; return 1; }
    done
    [[ -z "$(git -C "$ROOT" status --porcelain)" ]]
}
# The user's allow command file is read once: validation and the real run both get the same private copy, so
# swapping the original after the validation changes nothing. A stub wrapper swaps the original right before the real run.
# --close-session cannot be combined with the opt-in options (as in the ps1 helper): rejected before anything is created
case_allow_close_session_rejected() {
    new_repo
    local tdir="$SHIM/ctmp" o args
    rm -rf "$tdir"; mkdir -p "$tdir"; printf 'ls\n' >"$SHIM/allow_ok.txt"
    for args in "--allow-command|ls" "--allow-command-file|$SHIM/allow_ok.txt" "--dangerously-skip-permissions|"; do
        set +e
        if [[ -n "${args#*|}" ]]; then
            o="$(TMPDIR="$tdir" ANTIGRAVITY_ALLOW_DANGEROUS=1 bash "$IMPLEMENT" --repo "$ROOT" --session "$SESSION" --close-session "${args%%|*}" "${args#*|}" 2>&1)"
        else
            o="$(TMPDIR="$tdir" ANTIGRAVITY_ALLOW_DANGEROUS=1 bash "$IMPLEMENT" --repo "$ROOT" --session "$SESSION" --close-session "${args%%|*}" 2>&1)"
        fi
        local code=$?
        set -e
        [[ $code -eq 1 && "$o" == *'cannot be combined with --close-session'* ]] || { echo "not rejected: $args ($code) $o" >&2; return 1; }
        [[ -z "$(find "$tdir" -mindepth 1 -print -quit)" && ! -e "$SESSION.lock" ]] || { echo "side effects: $args" >&2; return 1; }
    done
}
# The allow file reaches the wrapper byte for byte: these must be rejected through the helper exactly as the wrapper does
case_allow_file_odd_bytes_rejected() {
    new_repo
    local f="$SHIM/allow_odd.txt" name
    for name in cr_cr_lf bom_second_line double_bom; do
        case "$name" in
            cr_cr_lf) printf 'git status\r\r\necho ok\n' >"$f" ;;
            bom_second_line) printf '\n\xef\xbb\xbfgit status\n' >"$f" ;;
            double_bom) printf '\xef\xbb\xbf\xef\xbb\xbfgit status\n' >"$f" ;;
        esac
        impl_opt 1 --allow-command-file "$f"
        [[ $IMPL_CODE -eq 1 && ! -e "$SHIM/argv" ]] || { echo "not rejected: $name ($IMPL_CODE)" >&2; return 1; }
    done
}
case_allow_file_read_once() {
    new_repo
    local d="$SHIM/ctx" tdir="$SHIM/rtmp" orig="$SHIM/allow_swap.txt"
    rm -rf "$d" "$tdir"; mkdir -p "$d" "$tdir"
    cp "$HERE/../antigravity-implement.sh" "$HERE/../antigravity-verify.sh" "$HERE/../antigravity-implement-safety.txt" "$d/"
    cat >"$d/antigravity-wrapper.sh" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >>"$SHIM/stub_calls"
if [[ " \$* " != *" --validate-exec-opt-in-only "* ]]; then printf 'a*b\n' >"$orig"; fi
exec bash "$HERE/../antigravity-wrapper.sh" "\$@"
EOF
    chmod +x "$d/antigravity-wrapper.sh" "$d/antigravity-implement.sh" "$d/antigravity-verify.sh"
    printf 'ls -la\n' >"$orig"; rm -f "$SHIM/stub_calls" "$SHIM/argv"
    export FAKE_AGY_SETTINGS_COPY="$SHIM/settings_copy_once"
    rm -f "$SHIM/settings_copy_once"
    set +e
    TMPDIR="$tdir" ANTIGRAVITY_ALLOW_DANGEROUS=1 PATH="$SHIM:$PATH" bash "$d/antigravity-implement.sh" --spec-file "$SPEC" --repo "$ROOT" --timeout 5 --allow-command-file "$orig" >"$SHIM/impl_out" 2>&1
    IMPL_CODE=$?
    set -e
    unset FAKE_AGY_SETTINGS_COPY
    [[ $IMPL_CODE -eq 0 ]] || return 1
    [[ "$(cat "$SHIM/settings_copy_once")" == '{"permissions":{"allow":["command(ls -la)"]}}' ]] || return 1
    local files; files="$(sed -n 's/.*--allow-command-file \([^ ]*\).*/\1/p' "$SHIM/stub_calls" | sort -u)"
    [[ "$(printf '%s\n' "$files" | wc -l)" -eq 1 && "$files" != "$orig" ]] || return 1
    [[ "$(wc -l <"$SHIM/stub_calls")" -eq 2 ]] || return 1
    # the private copy is gone afterwards
    [[ -z "$(find "$tdir" -name 'antigravity_allow.*' -print -quit)" ]]
}
# Git execution guard: when agy changes .git/config or anything under .git/hooks, the helper must stop with
# exit 6 and [ANTIGRAVITY_GIT_CONFIG_CHANGED] WITHOUT running any git command. A git shim logs every git call made
# once the trigger file holds the fake agy's marker text.
guard_run() {
    # guard_run TARGET [extra helper args...]   (TARGET is a path relative to the repository)
    local target="$1"; shift
    local gshim="$SHIM/gitshim" real_git; real_git="$(command -v git)"
    rm -rf "$gshim"; mkdir -p "$gshim"
    cat >"$gshim/git" <<EOF
#!/usr/bin/env bash
if [[ -e "\$GIT_SHIM_TRIGGER" ]] && grep -q -e "\${GIT_SHIM_PATTERN:-fake change}" "\$GIT_SHIM_TRIGGER" 2>/dev/null; then printf '%s\n' "\$*" >>"$SHIM/git_after_agy.log"; fi
exec "$real_git" "\$@"
EOF
    chmod +x "$gshim/git"
    rm -f "$SHIM/git_after_agy.log" "$SHIM/argv"
    set +e
    # optional: GUARD_MARKER (relative path of the file the fake agy writes instead of TARGET, also the git shim
    # trigger), GUARD_CONTENT / GUARD_PATTERN (what it writes / what the git shim looks for), GUARD_LINK (a
    # symlink the fake agy creates: "<path relative to the repo>|<target>"), GUARD_PATH_PREFIX (extra PATH dir)
    local marker="${GUARD_MARKER:-$target}" link=''
    [[ -z "${GUARD_LINK:-}" ]] || link="$ROOT/${GUARD_LINK%%|*}|${GUARD_LINK#*|}"
    local mpath="$ROOT/$marker"; [[ "$marker" != /* ]] || mpath="$marker"      # an absolute marker (outside the repository) is used as is
    local genv=(FAKE_AGY_WRITE_FILE="$mpath" GIT_SHIM_TRIGGER="$mpath" GIT_SHIM_PATTERN="${GUARD_PATTERN:-fake change}" PATH="${GUARD_PATH_PREFIX:+$GUARD_PATH_PREFIX:}$gshim:$SHIM:$PATH")
    [[ -z "${GUARD_HOME:-}" ]] || genv+=(HOME="$GUARD_HOME")
    [[ -z "${GUARD_CONTENT:-}" ]] || genv+=(FAKE_AGY_WRITE_CONTENT="$GUARD_CONTENT")
    [[ -z "$link" ]] || genv+=(FAKE_AGY_LINK="$link")
    [[ -z "${GUARD_MKDIR:-}" ]] || genv+=(FAKE_AGY_MKDIR="$ROOT/$GUARD_MKDIR")
    [[ -z "${GUARD_RMDIR:-}" ]] || genv+=(FAKE_AGY_RMDIR="$ROOT/$GUARD_RMDIR")
    [[ -z "${GUARD_CHMODX:-}" ]] || genv+=(FAKE_AGY_CHMODX="$ROOT/$GUARD_CHMODX")
    env "${genv[@]}" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --timeout 5 "$@" >"$SHIM/impl_out" 2>"$SHIM/impl_err"
    IMPL_CODE=$?
    set -e
}
guard_expect_stop() {
    [[ $IMPL_CODE -eq 6 && -e "$SHIM/argv" ]] || return 1
    grep -qF '[ANTIGRAVITY_GIT_CONFIG_CHANGED]' "$SHIM/impl_out" || return 1
    grep -qF "$1" "$SHIM/impl_err" || return 1
    [[ ! -s "$SHIM/git_after_agy.log" ]] || { echo "git was run after agy:" >&2; cat "$SHIM/git_after_agy.log" >&2; return 1; }
    ! grep -qF -- '--- git status --short ---' "$SHIM/impl_out"
}
case_guard_config_changed() {
    new_repo
    GUARD_CONTENT="[user]
 name = Y" GUARD_PATTERN="name = Y" guard_run .git/config && guard_expect_stop 'modified:' && grep -qF '/.git/config' "$SHIM/impl_err"
}
case_guard_hook_added() {
    new_repo
    guard_run .git/hooks/post-checkout && guard_expect_stop 'added:' && grep -qF 'post-checkout' "$SHIM/impl_err"
}
case_guard_hook_modified() {
    new_repo; printf 'original\n' >"$ROOT/.git/hooks/pre-commit"
    guard_run .git/hooks/pre-commit && guard_expect_stop 'modified:' && grep -qF 'pre-commit' "$SHIM/impl_err"
}
case_guard_session_round() {
    # a continuation round gets the same check; the session file is not updated, the working tree is kept
    new_repo; rm -f "$SESSION" "$SESSION.snapshot" "$SESSION.lock"
    PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --timeout 5 --session "$SESSION" >/dev/null 2>&1 || return 1
    [[ "$(grep -c '^round=1$' "$SESSION")" -eq 1 ]] || return 1
    guard_run .git/hooks/post-commit --session "$SESSION"
    guard_expect_stop 'added:' || return 1
    [[ "$(grep -c '^round=1$' "$SESSION")" -eq 1 && ! -e "$SESSION.lock" ]] || return 1
    ! grep -qF '[ANTIGRAVITY_SESSION] round' "$SHIM/impl_out"
}
case_guard_quiet_when_unchanged() {
    new_repo
    PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --timeout 5 >"$SHIM/impl_out" 2>"$SHIM/impl_err"
    local code=$?
    [[ $code -eq 0 ]] && ! grep -qF 'ANTIGRAVITY_GIT_CONFIG_CHANGED' "$SHIM/impl_out" "$SHIM/impl_err"
}
guard_can_link() {
    local t="$SHIM/lnk_probe"; rm -rf "$t"
    MSYS=winsymlinks:nativestrict ln -s "$SHIM" "$t" 2>/dev/null && [[ -L "$t" ]]
    local r=$?; rm -rf "$t"; return $r
}
guard_mk_link() { MSYS=winsymlinks:nativestrict ln -s -- "$2" "$1"; }
case_guard_symlink_hook_added() {
    guard_can_link || { echo "SKIP: this host cannot create native symbolic links" >&2; return 0; }
    new_repo
    GUARD_MARKER=.git/guard_marker GUARD_LINK=".git/hooks/post-merge|$ROOT/nowhere" guard_run .git/hooks/post-merge
    guard_expect_stop 'added:' && grep -qF 'post-merge' "$SHIM/impl_err"
}
case_guard_symlink_retarget() {
    guard_can_link || { echo "SKIP: this host cannot create native symbolic links" >&2; return 0; }
    new_repo; guard_mk_link "$ROOT/.git/hooks/pre-push" "$ROOT/target_a"
    GUARD_MARKER=.git/guard_marker GUARD_LINK=".git/hooks/pre-push|$ROOT/target_b" guard_run .git/hooks/pre-push
    guard_expect_stop 'modified:' && grep -qF 'pre-push' "$SHIM/impl_err"
}
case_guard_symlink_dir_added() {
    guard_can_link || { echo "SKIP: this host cannot create native symbolic links" >&2; return 0; }
    new_repo
    # a link to a directory (here: the repository itself) is one entry and is not descended into
    GUARD_MARKER=.git/guard_marker GUARD_LINK=".git/hooks/linkdir|$ROOT" guard_run .git/hooks/linkdir
    guard_expect_stop 'added:' && grep -qF 'linkdir' "$SHIM/impl_err"
}
case_guard_symlink_unchanged() {
    guard_can_link || { echo "SKIP: this host cannot create native symbolic links" >&2; return 0; }
    new_repo; guard_mk_link "$ROOT/.git/hooks/pre-push" "$ROOT"
    PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --timeout 5 >"$SHIM/impl_out" 2>"$SHIM/impl_err"
    [[ $? -eq 0 ]] && ! grep -qF 'ANTIGRAVITY_GIT_' "$SHIM/impl_out" "$SHIM/impl_err"
}
# .git/config as a link: the content behind the link is recorded too (a link's target string alone would miss a
# change made through the link). The fake agy writes through the link, so the link itself is untouched.
case_guard_config_link_content() {
    guard_can_link || { echo "SKIP: this host cannot create native symbolic links (guard_config_link_content)" >&2; return 0; }
    new_repo; mv "$ROOT/.git/config" "$SHIM/cfg_real"; guard_mk_link "$ROOT/.git/config" "$SHIM/cfg_real"
    guard_plain_run_ok || return 1                                  # a legitimate layout: success
    GUARD_CONTENT="[user]
 name = Y" GUARD_PATTERN="name = Y" guard_run .git/config
    guard_expect_stop 'modified:' && grep -qF 'link content' "$SHIM/impl_err" && grep -qF 'name = Y' "$SHIM/cfg_real"
}
case_guard_config_worktree_link_content() {
    guard_can_link || { echo "SKIP: this host cannot create native symbolic links (guard_config_worktree_link_content)" >&2; return 0; }
    new_repo; printf '[user]\n name = X\n' >"$SHIM/cfgwt_real"; guard_mk_link "$ROOT/.git/config.worktree" "$SHIM/cfgwt_real"
    GUARD_CONTENT="[user]
 name = Y" GUARD_PATTERN="name = Y" guard_run .git/config.worktree
    guard_expect_stop 'modified:' && grep -qF 'link content' "$SHIM/impl_err"
}
guard_hash_shim() {
    # sha256sum shim that fails for paths containing "pre-commit"; $1 = "always" or "after" (only once the fake agy wrote its marker)
    local d="$SHIM/hshim" real; real="$(command -v sha256sum)"
    rm -rf "$d"; mkdir -p "$d"
    cat >"$d/sha256sum" <<EOS
#!/usr/bin/env bash
if [[ "\$*" == *pre-commit* && ( "$1" == always || -e "$ROOT/.git/guard_marker" ) ]]; then echo "injected failure" >&2; exit 1; fi
exec "$real" "\$@"
EOS
    chmod +x "$d/sha256sum"
}
case_guard_record_failure_before() {
    new_repo; printf 'original\n' >"$ROOT/.git/hooks/pre-commit"; guard_hash_shim always
    GUARD_PATH_PREFIX="$SHIM/hshim" guard_run .git/guard_marker
    [[ $IMPL_CODE -eq 7 && ! -e "$SHIM/argv" ]] || return 1          # agy was not started
    grep -qF '[ANTIGRAVITY_GIT_GUARD_FAILED]' "$SHIM/impl_out" || return 1
    [[ ! -s "$SHIM/git_after_agy.log" ]]
}
case_guard_record_failure_after() {
    new_repo; printf 'original\n' >"$ROOT/.git/hooks/pre-commit"; guard_hash_shim after
    GUARD_PATH_PREFIX="$SHIM/hshim" guard_run .git/guard_marker
    [[ $IMPL_CODE -eq 6 && -e "$SHIM/argv" ]] || return 1
    grep -qF '[ANTIGRAVITY_GIT_CONFIG_CHANGED]' "$SHIM/impl_out" || return 1
    grep -qF 'unverifiable' "$SHIM/impl_err" || return 1
    [[ ! -s "$SHIM/git_after_agy.log" ]] && ! grep -qF -- '--- git status --short ---' "$SHIM/impl_out"
}
case_guard_commondir_replaced() {
    new_repo; printf '.\n' >"$ROOT/.git/commondir"
    GUARD_CONTENT='./' GUARD_PATTERN='^\./$' guard_run .git/commondir
    guard_expect_stop 'modified:' && grep -qF 'commondir' "$SHIM/impl_err"
}
guard_plain_run_ok() {
    PATH="$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "$ROOT" --timeout 5 >"$SHIM/impl_out" 2>"$SHIM/impl_err"
    [[ $? -eq 0 ]] && ! grep -qF 'ANTIGRAVITY_GIT_' "$SHIM/impl_out" "$SHIM/impl_err"
}
case_guard_hooks_empty_ok() {
    new_repo; rm -rf "$ROOT/.git/hooks"; mkdir "$ROOT/.git/hooks"
    guard_plain_run_ok
}
case_guard_hooks_created() {
    new_repo; rm -rf "$ROOT/.git/hooks"
    GUARD_MARKER=.git/guard_marker GUARD_MKDIR=.git/hooks guard_run .git/guard_marker
    guard_expect_stop 'added:' && grep -qF '/.git/hooks' "$SHIM/impl_err"
}
case_guard_hooks_deleted() {
    new_repo; rm -rf "$ROOT/.git/hooks"; mkdir "$ROOT/.git/hooks"
    GUARD_MARKER=.git/guard_marker GUARD_RMDIR=.git/hooks guard_run .git/guard_marker
    guard_expect_stop 'removed:' && grep -qF '/.git/hooks' "$SHIM/impl_err"
}
case_guard_hooks_link_to_dir() {
    guard_can_link || { echo "SKIP: this host cannot create native symbolic links" >&2; return 0; }
    new_repo; mkdir -p "$SHIM/hooks_real_a" "$SHIM/hooks_real_b"; printf 'x\n' >"$SHIM/hooks_real_a/pre-commit"
    rm -rf "$ROOT/.git/hooks"; guard_mk_link "$ROOT/.git/hooks" "$SHIM/hooks_real_a"
    guard_plain_run_ok || return 1                                  # a legitimate layout: success
    # retargeting the link is still reported (the link entry itself changed); what is behind the link is recorded
    # too since issue #43 (see case_guard_hooks_dir_symlink_content)
    GUARD_MARKER=.git/guard_marker GUARD_LINK=".git/hooks|$SHIM/hooks_real_b" guard_run .git/guard_marker
    guard_expect_stop 'modified:' && grep -qF '/.git/hooks' "$SHIM/impl_err"
}
case_guard_hooks_link_to_file() {
    guard_can_link || { echo "SKIP: this host cannot create native symbolic links" >&2; return 0; }
    new_repo; printf 'a\n' >"$SHIM/hooks_file_a"; printf 'b\n' >"$SHIM/hooks_file_b"
    rm -rf "$ROOT/.git/hooks"; guard_mk_link "$ROOT/.git/hooks" "$SHIM/hooks_file_a"
    guard_plain_run_ok || return 1                                  # not a directory but a legitimate (odd) layout: no exit 7
    GUARD_MARKER=.git/guard_marker GUARD_LINK=".git/hooks|$SHIM/hooks_file_b" guard_run .git/guard_marker
    guard_expect_stop 'modified:' && grep -qF '/.git/hooks' "$SHIM/impl_err"
}
guard_cfg() { printf '%s\n' "$@" >>"$ROOT/.git/config"; }    # appends one line per argument to .git/config
guard_file() { local f="$1"; shift; printf '%s\n' "$@" >"$ROOT/.git/$f"; }
GUARD_NEW_CFG='[user]
 name = Y'
case_guard_include_unchanged() {
    new_repo; guard_file extra.cfg '[user]' ' name = X'; guard_cfg '[include]' ' path = extra.cfg'
    guard_plain_run_ok
}
case_guard_include_changed() {
    new_repo; guard_file extra.cfg '[user]' ' name = X'; guard_cfg '[include]' ' path = extra.cfg'
    GUARD_CONTENT="$GUARD_NEW_CFG" GUARD_PATTERN='name = Y' guard_run .git/extra.cfg
    guard_expect_stop 'modified:' && grep -qF 'extra.cfg' "$SHIM/impl_err"
}
case_guard_includeif_changed() {
    new_repo; guard_file extra.cfg '[user]' ' name = X'; guard_cfg '[includeIf "gitdir:/nowhere/"]' ' path = extra.cfg'
    GUARD_CONTENT="$GUARD_NEW_CFG" GUARD_PATTERN='name = Y' guard_run .git/extra.cfg
    guard_expect_stop 'modified:' && grep -qF 'extra.cfg' "$SHIM/impl_err"
}
case_guard_include_missing_then_created() {
    new_repo; guard_cfg '[include]' ' path = later.cfg'
    guard_plain_run_ok || return 1                               # a missing include target is fine by itself
    GUARD_CONTENT="$GUARD_NEW_CFG" GUARD_PATTERN='name = Y' guard_run .git/later.cfg
    guard_expect_stop 'modified:' && grep -qF 'later.cfg' "$SHIM/impl_err"
}
case_guard_include_nested_changed() {
    new_repo; guard_file extra.cfg '[include]' ' path = deep.cfg'; guard_file deep.cfg '[user]' ' name = X'
    guard_cfg '[include]' ' path = extra.cfg'
    guard_plain_run_ok || return 1
    GUARD_CONTENT="$GUARD_NEW_CFG" GUARD_PATTERN='name = Y' guard_run .git/deep.cfg
    guard_expect_stop 'modified:' && grep -qF 'deep.cfg' "$SHIM/impl_err"
}
guard_expect_record_failure() {
    [[ $IMPL_CODE -eq 7 && ! -e "$SHIM/argv" ]] || return 1          # agy was not started
    grep -qF '[ANTIGRAVITY_GIT_GUARD_FAILED]' "$SHIM/impl_out" || return 1
    grep -qF -- "$1" "$SHIM/impl_out" || return 1
    [[ ! -s "$SHIM/git_after_agy.log" ]]
}
case_guard_include_cycle() {
    # the condition is false, so git itself never loads the files; the guard follows them anyway and stops on the cycle
    new_repo; guard_cfg '[includeIf "gitdir:/nowhere/"]' ' path = cyc.cfg'; guard_file cyc.cfg '[include]' ' path = cyc.cfg'
    guard_run .git/guard_marker
    guard_expect_record_failure 'cycle'
}
case_guard_include_unparsable() {
    new_repo; guard_cfg '[includeIf "gitdir:/nowhere/"]' ' path = bad.cfg'; guard_file bad.cfg '[include' ' path = x'
    guard_run .git/guard_marker
    guard_expect_record_failure 'cannot parse'
}
case_guard_include_unsupported_prefix() {
    new_repo; guard_cfg '[includeIf "gitdir:/nowhere/"]' ' path = %(prefix)/etc/x.cfg'
    guard_run .git/guard_marker
    guard_expect_record_failure 'cannot resolve'
}
# --- hooks outside .git/hooks (core.hooksPath), links, executable bit (issue #43) ---
guard_setup_hookspath() {
    new_repo
    mkdir "$ROOT/.githooks"
    printf '#!/bin/sh\nexit 0\n' >"$ROOT/.githooks/pre-commit"
    git -C "$ROOT" add .githooks 2>/dev/null; git -C "$ROOT" commit -qm hooks
    git -C "$ROOT" config core.hooksPath .githooks
}
case_guard_hookspath_added() {
    guard_setup_hookspath
    guard_run .githooks/post-checkout && guard_expect_stop 'added:' && grep -qF '/.githooks/post-checkout' "$SHIM/impl_err"
}
case_guard_hookspath_modified() {
    guard_setup_hookspath
    guard_run .githooks/pre-commit && guard_expect_stop 'modified:' && grep -qF '/.githooks/pre-commit' "$SHIM/impl_err"
}
case_guard_hookspath_unchanged() {
    guard_setup_hookspath
    guard_plain_run_ok
}
case_guard_hookspath_missing_then_created() {
    new_repo; git -C "$ROOT" config core.hooksPath .nohooks
    guard_plain_run_ok || return 1                                  # a missing hooks directory is fine by itself
    # agy creates the directory and a hook in it: the directory was recorded as "missing", so it is a change
    GUARD_MKDIR=.nohooks guard_run .nohooks/post-checkout
    guard_expect_stop 'modified:' && grep -qF '/.nohooks' "$SHIM/impl_err" && grep -qF 'post-checkout' "$SHIM/impl_err"
}
case_guard_hookspath_unresolvable() {
    # (~user/ makes git itself fail in preflight, so %(prefix)/ is used: git accepts it, the guard does not)
    new_repo; git -C "$ROOT" config core.hooksPath '%(prefix)/nonexistent-hooks'
    guard_run .git/guard_marker
    guard_expect_record_failure 'cannot resolve core.hooksPath'
}
case_guard_hookspath_bad_values_in_include() {
    # includeIf with a false condition: git itself never loads the file, the guard follows it anyway.
    # Every value the guard cannot resolve, and a valueless key, stops the run before agy is called.
    local v
    for v in '%(prefix)/x' '~someone/x' ''; do
        new_repo; guard_cfg '[includeIf "gitdir:/nowhere/"]' ' path = bad.cfg'
        guard_file bad.cfg '[core]' " hooksPath = $v"
        guard_run .git/guard_marker
        guard_expect_record_failure 'cannot resolve core.hooksPath' || { echo "not rejected: '$v'" >&2; return 1; }
    done
    new_repo; guard_cfg '[includeIf "gitdir:/nowhere/"]' ' path = bad.cfg'
    guard_file bad.cfg '[core]' ' hooksPath'
    guard_run .git/guard_marker
    guard_expect_record_failure 'cannot parse'
}
case_guard_hookspath_subsection_ignored() {
    # only the plain [core] section counts: core.<sub>.hookspath is not core.hooksPath
    new_repo; guard_cfg '[core "sub"]' ' hooksPath = %(prefix)/x'
    guard_plain_run_ok
}
case_guard_hookspath_in_include() {
    # a core.hooksPath inside an included file is found too
    new_repo; mkdir "$ROOT/.githooks"; printf '#!/bin/sh\nexit 0\n' >"$ROOT/.githooks/pre-commit"
    printf '[core]\n\thooksPath = .githooks\n' >"$ROOT/inc.cfg"
    git -C "$ROOT" add .githooks inc.cfg 2>/dev/null; git -C "$ROOT" commit -qm hooks
    git -C "$ROOT" config --add include.path ../inc.cfg
    guard_run .githooks/pre-commit && guard_expect_stop 'modified:' && grep -qF '/.githooks/pre-commit' "$SHIM/impl_err"
}
case_guard_hookspath_absolute() {
    # an absolute value outside the repository is guarded too (guard_run takes an absolute marker path as is)
    new_repo; rm -rf "$SHIM/abs_hooks"; mkdir "$SHIM/abs_hooks"; printf 'a\n' >"$SHIM/abs_hooks/pre-commit"
    git -C "$ROOT" config core.hooksPath "$SHIM/abs_hooks"
    guard_plain_run_ok || return 1
    guard_run "$SHIM/abs_hooks/post-checkout"
    guard_expect_stop 'added:' && grep -qF '/abs_hooks/post-checkout' "$SHIM/impl_err"
}
case_guard_hookspath_drive_form_is_relative() {
    # outside Windows, git treats "C:/hk" as a relative name: the guard must record <root>/C:/hk, not ./C:/hk
    case "${OSTYPE:-}" in msys*|cygwin*) echo "SKIP: drive-letter paths are absolute on this host (guard_hookspath_drive_form_is_relative)" >&2; return 0 ;; esac
    new_repo; git -C "$ROOT" config core.hooksPath 'C:/hk'
    guard_plain_run_ok || return 1
    GUARD_MKDIR='C:/hk' guard_run 'C:/hk/post-checkout'
    guard_expect_stop 'modified:' && grep -qF "$ROOT/C:/hk" "$SHIM/impl_err"
}
case_guard_hookspath_home() {
    # ~/ is resolved against HOME
    new_repo; rm -rf "$SHIM/home_dir"; mkdir -p "$SHIM/home_dir/hk"; printf 'a\n' >"$SHIM/home_dir/hk/pre-commit"
    git -C "$ROOT" config core.hooksPath '~/hk'
    GUARD_HOME="$SHIM/home_dir" guard_run "$SHIM/home_dir/hk/pre-commit"
    guard_expect_stop 'modified:' && grep -qF '/home_dir/hk/pre-commit' "$SHIM/impl_err"
}
case_guard_hook_exec_bit() {
    guard_setup_hookspath
    # does chmod change the -x test on this file system? (not everywhere: skip when it does not)
    local probe="$ROOT/.githooks/xprobe" before=0 after=0             # same directory as the hook under test
    printf 'exit 0\n' >"$probe"; chmod -x "$probe"; [[ -x "$probe" ]] && before=1
    chmod +x "$probe"; [[ -x "$probe" ]] && after=1; rm -f "$probe"
    if [[ $before -ne 0 || $after -ne 1 ]]; then echo "SKIP: chmod does not change the executable test on this file system (guard_hook_exec_bit)" >&2; return 0; fi
    printf 'exit 0\n' >"$ROOT/.githooks/pre-commit"
    git -C "$ROOT" add .githooks 2>/dev/null; git -C "$ROOT" commit -qm hooks2
    git -C "$ROOT" config core.fileMode false                          # keep the working tree clean whatever the mode
    chmod -x "$ROOT/.githooks/pre-commit"
    GUARD_MARKER=.git/guard_marker GUARD_CHMODX=.githooks/pre-commit guard_run .git/guard_marker
    # the content is identical: only the executable bit differs
    guard_expect_stop 'modified:' && grep -qF '/.githooks/pre-commit' "$SHIM/impl_err"
}
case_guard_hooks_dir_symlink_content() {
    guard_can_link || { echo "SKIP: this host cannot create native symbolic links (guard_hooks_dir_symlink_content)" >&2; return 0; }
    new_repo; mkdir "$ROOT/realhooks"; printf 'exit 0\n' >"$ROOT/realhooks/pre-commit"
    git -C "$ROOT" add realhooks 2>/dev/null; git -C "$ROOT" commit -qm realhooks
    rm -rf "$ROOT/.git/hooks"; guard_mk_link "$ROOT/.git/hooks" "$ROOT/realhooks"
    guard_plain_run_ok || return 1
    # a change made behind the link is reported, keyed below the link path
    guard_run realhooks/pre-commit
    guard_expect_stop 'modified:' && grep -qF '/.git/hooks/pre-commit' "$SHIM/impl_err"
}
case_guard_hooks_dir_symlink_added() {
    guard_can_link || { echo "SKIP: this host cannot create native symbolic links (guard_hooks_dir_symlink_added)" >&2; return 0; }
    new_repo; mkdir "$ROOT/realhooks"; printf 'exit 0\n' >"$ROOT/realhooks/pre-commit"
    git -C "$ROOT" add realhooks 2>/dev/null; git -C "$ROOT" commit -qm realhooks
    rm -rf "$ROOT/.git/hooks"; guard_mk_link "$ROOT/.git/hooks" "$ROOT/realhooks"
    guard_run realhooks/post-checkout
    guard_expect_stop 'added:' && grep -qF '/.git/hooks/post-checkout' "$SHIM/impl_err"
}
case_guard_hook_symlink_content() {
    # a single hook that is a link to a file: a change of the file behind it is detected
    guard_can_link || { echo "SKIP: this host cannot create native symbolic links (guard_hook_symlink_content)" >&2; return 0; }
    new_repo; mkdir "$ROOT/realhooks"; printf 'exit 0\n' >"$ROOT/realhooks/pre-commit"
    git -C "$ROOT" add realhooks 2>/dev/null; git -C "$ROOT" commit -qm realhooks
    guard_mk_link "$ROOT/.git/hooks/pre-commit" "$ROOT/realhooks/pre-commit"
    guard_plain_run_ok || return 1
    guard_run realhooks/pre-commit
    guard_expect_stop 'modified:' && grep -qF '/.git/hooks/pre-commit (link content)' "$SHIM/impl_err"
}
case_guard_hookspath_symlink_content() {
    guard_can_link || { echo "SKIP: this host cannot create native symbolic links (guard_hookspath_symlink_content)" >&2; return 0; }
    new_repo; mkdir "$ROOT/realhooks"; printf 'exit 0\n' >"$ROOT/realhooks/pre-commit"
    git -C "$ROOT" add realhooks 2>/dev/null; git -C "$ROOT" commit -qm realhooks
    guard_mk_link "$ROOT/.git/hooklink" "$ROOT/realhooks"
    git -C "$ROOT" config core.hooksPath .git/hooklink
    guard_plain_run_ok || return 1
    guard_run realhooks/pre-commit
    guard_expect_stop 'modified:' && grep -qF '/.git/hooklink/pre-commit' "$SHIM/impl_err"
}
case_allow_dangerous_twice_rejected() {
    new_repo
    impl_opt 1 --dangerously-skip-permissions --dangerously-skip-permissions
    [[ $IMPL_CODE -eq 1 && ! -e "$SHIM/argv" ]] && grep -qF 'only once' "$SHIM/impl_out"
}
case_allow_and_dangerous_together() {
    new_repo
    export FAKE_AGY_SETTINGS_COPY="$SHIM/settings_copy_both"
    rm -f "$SHIM/settings_copy_both"
    impl_opt 1 --allow-command 'git status' --dangerously-skip-permissions
    unset FAKE_AGY_SETTINGS_COPY
    [[ $IMPL_CODE -eq 0 ]] || return 1
    grep -qx -- '--dangerously-skip-permissions' "$SHIM/argv" || return 1
    [[ "$(cat "$SHIM/settings_copy_both")" == '{"permissions":{"allow":["command(git status)"]}}' ]] || return 1
    grep -qF 'allow_commands=1 dangerous=1' "$SHIM/impl_out" &&
        grep -qxF -- '- git status' "$SHIM/stdin" && grep -qF 'シェルコマンドの実行が承認なしで許可されている' "$SHIM/stdin"
}
# --- issue #46: session hardening -------------------------------------------------------------------------------
# Checks around the run (snapshot / session file fingerprints), the snapshot checksum between rounds, --close-session,
# the lock, session_write, the status options and the failures after agy ran. Every case uses its own TMPDIR ($TDIR) so
# that leftover temporary files are visible. Skips print "SKIP: ..." and count as passed (as the guard cases do).
TDIR="$SHIM/s46tmp"
s_new() { new_repo; rm -rf "$SESSION" "$SESSION.snapshot" "$SESSION.lock" "$SESSION".tmp.* "$TDIR"; mkdir -p "$TDIR"; rm -f "$SHIM/argv"; }
s_run() {
    # s_run [helper args...]: one run of the helper with the shim agy; environment overrides can be put in front of the call
    set +e
    TMPDIR="$TDIR" PATH="${S_PATH_PREFIX:+$S_PATH_PREFIX:}$SHIM:$PATH" bash "$IMPLEMENT" --spec-file "$SPEC" --repo "${S_REPO:-$ROOT}" --timeout 5 "$@" >"$SHIM/s_out" 2>"$SHIM/s_err"
    S_CODE=$?
    set -e
    S_OUT="$(cat "$SHIM/s_out")"; S_ERR="$(cat "$SHIM/s_err")"
}
s_close() {
    set +e
    TMPDIR="$TDIR" PATH="$SHIM:$PATH" bash "$IMPLEMENT" --repo "${S_REPO:-$ROOT}" --session "$SESSION" --close-session >"$SHIM/s_out" 2>"$SHIM/s_err"
    S_CODE=$?
    set -e
    S_OUT="$(cat "$SHIM/s_out")"; S_ERR="$(cat "$SHIM/s_err")"
}
s_fail() { printf '  exit=%s\n  out=%s\n  err=%s\n' "$S_CODE" "$S_OUT" "$S_ERR" >&2; return 1; }
s_agy_ran() { [[ -e "$SHIM/argv" ]]; }
s_no_lock() { [[ ! -e "$SESSION.lock" ]]; }
# (the wrapper leaves its own empty antigravity_out.* file in TMPDIR; only the snapshot of the helper is checked here)
s_tmp_clean() { [[ -z "$(find "$TDIR" -name 'antigravity_implement_snapshot.*' -print -quit)" ]]; }
s_sha_of() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi; }
s_can_link() {
    local t="$SHIM/s_lnk_probe"; rm -rf "$t"
    MSYS=winsymlinks:nativestrict ln -s "$SHIM" "$t" 2>/dev/null && [[ -L "$t" ]]
    local r=$?; rm -rf "$t"; return $r
}

# 1. the check before the verification: snapshot and session file are fingerprinted in memory
case_s46_plain_default_checks() {
    # no --session: a normal run is unchanged (verification output, exit 0, no temporary file left behind)
    s_new
    FAKE_AGY_WRITE_FILE="$ROOT/new.txt" s_run
    [[ $S_CODE -eq 0 && -f "$ROOT/new.txt" && "$S_OUT" == *'--- git status --short ---'* ]] || { s_fail; return 1; }
    [[ "$S_OUT$S_ERR" != *'The snapshot changed'* && "$S_OUT" != *'[ANTIGRAVITY_SESSION]'* ]] || { s_fail; return 1; }
    s_tmp_clean
}
case_s46_plain_snapshot_changed() {
    # agy rewrites the temporary snapshot of a plain run: it is not trusted, the check is not run, exit 1
    s_new
    FAKE_AGY_CLOBBER_GLOB="$TDIR/antigravity_implement_snapshot.*" s_run
    [[ $S_CODE -eq 1 ]] || { s_fail; return 1; }
    [[ "$S_ERR" == *'[ANTIGRAVITY_VERIFY_ERROR] The snapshot changed during the run; verification was not performed.'* ]] || { s_fail; return 1; }
    [[ "$S_OUT" != *'--- git status --short ---'* && "$S_OUT" != *'[ANTIGRAVITY_VERIFY_ALLOWED]'* ]] || { s_fail; return 1; }
    s_tmp_clean
}
case_s46_snapshot_changed_new_session() {
    s_new
    FAKE_AGY_WRITE_FILE="$SESSION.snapshot" s_run --session "$SESSION"
    [[ $S_CODE -eq 4 ]] || { s_fail; return 1; }
    [[ "$S_ERR" == *'[ANTIGRAVITY_VERIFY_ERROR] The snapshot changed during the run'* && "$S_ERR" == *'Could not update session file'* && "$S_ERR" == *'the snapshot changed during the run'* ]] || { s_fail; return 1; }
    [[ "$S_OUT" != *'--- git status --short ---'* && "$S_OUT" != *'[ANTIGRAVITY_SESSION] round='* ]] || { s_fail; return 1; }
    # the session is left as round 1 (no owned entry was added) and the lock is released
    grep -q '^round=1$' "$SESSION" && ! grep -q '^owned=' "$SESSION" && s_no_lock
}
case_s46_snapshot_changed_continuation() {
    s_new; s_run --session "$SESSION"; [[ $S_CODE -eq 0 ]] || { s_fail; return 1; }
    cp "$SESSION" "$SHIM/sess.before"
    FAKE_AGY_WRITE_FILE="$SESSION.snapshot" FAKE_AGY_WRITE_CONTENT=changed s_run --session "$SESSION"
    [[ $S_CODE -eq 4 && "$S_ERR" == *'the snapshot changed during the run'* && "$S_OUT" != *'[ANTIGRAVITY_SESSION] round='* ]] || { s_fail; return 1; }
    cmp -s "$SESSION" "$SHIM/sess.before" && s_no_lock
}
case_s46_session_file_changed() {
    # agy rewrites the session file: the check still runs, the file is not written over (exit 4)
    s_new; s_run --session "$SESSION"; [[ $S_CODE -eq 0 ]] || { s_fail; return 1; }
    FAKE_AGY_WRITE_FILE="$SESSION" s_run --session "$SESSION"
    [[ $S_CODE -eq 4 && "$S_OUT" == *'--- git status --short ---'* ]] || { s_fail; return 1; }
    [[ "$S_ERR" == *'Could not update session file'* && "$S_ERR" == *'the session file changed during the run'* && "$S_OUT" != *'[ANTIGRAVITY_SESSION] round='* ]] || { s_fail; return 1; }
    [[ "$(cat "$SESSION")" == 'fake change' ]] && s_no_lock && [[ -z "$(ls "$SESSION".tmp.* 2>/dev/null)" ]]
}
case_s46_session_file_replaced_by_dir() {
    # the session file becomes a directory during the run: nothing is moved into it
    s_new; s_run --session "$SESSION"; [[ $S_CODE -eq 0 ]] || { s_fail; return 1; }
    FAKE_AGY_DIRREP="$SESSION" s_run --session "$SESSION"
    [[ $S_CODE -eq 4 && "$S_OUT" != *'[ANTIGRAVITY_SESSION] round='* ]] || { s_fail; return 1; }
    [[ -d "$SESSION" && -z "$(ls -A "$SESSION")" && -z "$(ls "$SESSION".tmp.* 2>/dev/null)" ]] && s_no_lock
}
# 2. the lock: removed only when it still holds exactly what this run wrote
case_s46_lock_removed_normally() {
    s_new; s_run --session "$SESSION"
    [[ $S_CODE -eq 0 && "$S_ERR" != *'session lock'* ]] && s_no_lock
}
case_s46_lock_replaced() {
    s_new
    FAKE_AGY_WRITE_FILE="$SESSION.lock" s_run --session "$SESSION"
    [[ $S_CODE -eq 0 && "$S_OUT" == *'[ANTIGRAVITY_SESSION] round=1 '* ]] || { s_fail; return 1; }
    [[ -f "$SESSION.lock" && "$(cat "$SESSION.lock")" == 'fake change' && "$S_ERR" == *'session lock was changed'* ]]
}
case_s46_lock_extra_content() {
    # a lock that still holds this run's text but has more in it is not removed either
    s_new
    FAKE_AGY_APPEND_FILE="$SESSION.lock" s_run --session "$SESSION"
    [[ $S_CODE -eq 0 && "$S_ERR" == *'session lock was changed'* ]] || { s_fail; return 1; }
    [[ -f "$SESSION.lock" && "$(grep -c . "$SESSION.lock")" -eq 2 ]]
}
case_s46_lock_blocks_close() {
    s_new; s_run --session "$SESSION"; [[ $S_CODE -eq 0 ]] || { s_fail; return 1; }
    printf 'pid=1 time=t token=zzz\n' >"$SESSION.lock"
    s_close
    [[ $S_CODE -eq 1 && "$S_ERR" == *'locked'* && "$S_ERR" == *'token=zzz'* ]] || { s_fail; return 1; }
    [[ -f "$SESSION" && -f "$SESSION.snapshot" && "$(cat "$SESSION.lock")" == 'pid=1 time=t token=zzz' ]]
}

# 3. snapshot_sha256: recorded in round 1, kept by every round, checked before a continuation and by --close-session
case_s46_sha_recorded() {
    s_new; s_run --session "$SESSION"; [[ $S_CODE -eq 0 ]] || { s_fail; return 1; }
    local want; want="$(s_sha_of "$SESSION.snapshot")"
    [[ "$(grep -c '^snapshot_sha256=' "$SESSION")" -eq 1 && "$(grep '^snapshot_sha256=' "$SESSION")" == "snapshot_sha256=$want" ]] || return 1
    [[ "$(grep -c '^version=1$' "$SESSION")" -eq 1 ]] || return 1
    FAKE_AGY_WRITE_FILE="$ROOT/second.txt" s_run --session "$SESSION"; [[ $S_CODE -eq 0 ]] || { s_fail; return 1; }
    [[ "$(grep -c '^snapshot_sha256=' "$SESSION")" -eq 1 && "$(grep '^snapshot_sha256=' "$SESSION")" == "snapshot_sha256=$want" ]]
}
m_no_sha() { sed -i '/^snapshot_sha256=/d' "$SESSION"; }
m_bad_sha() { sed -i 's/^snapshot_sha256=.*/snapshot_sha256=XYZ/' "$SESSION"; }
m_upper_sha() { sed -i "s/^snapshot_sha256=.*/snapshot_sha256=$(printf 'A%.0s' $(seq 1 64))/" "$SESSION"; }
m_dup_sha() { local l; l="$(grep '^snapshot_sha256=' "$SESSION")"; printf '%s\n' "$l" >>"$SESSION"; }
m_sidecar_replaced() { printf 'another regular file\n' >"$SESSION.snapshot"; }
m_sidecar_dir() { rm -f "$SESSION.snapshot"; mkdir "$SESSION.snapshot"; }
m_sidecar_missing() { rm -f "$SESSION.snapshot"; }
m_owned_empty() { printf 'owned=\n' >>"$SESSION"; }
m_owned_undecodable() { printf 'owned=!!!\n' >>"$SESSION"; }
s_corrupt() {
    # s_corrupt continue|close EXPECTED_TEXT MUTATION: a valid session (and snapshot) is mutated; the helper must stop
    # with exit 1 saying EXPECTED_TEXT, must not start agy, and must change or remove nothing
    local mode="$1" expect="$2" mut="$3"
    s_new; s_run --session "$SESSION"; [[ $S_CODE -eq 0 ]] || { s_fail; return 1; }
    "$mut"
    cp "$SESSION" "$SHIM/sess.before"; if [[ -f "$SESSION.snapshot" ]]; then cp "$SESSION.snapshot" "$SHIM/snap.before"; else rm -f "$SHIM/snap.before"; fi
    rm -f "$SHIM/argv"
    if [[ "$mode" == close ]]; then s_close; else s_run --session "$SESSION"; fi
    [[ $S_CODE -eq 1 && "$S_ERR" == *"$expect"* ]] || { echo "  expected: $expect" >&2; s_fail; return 1; }
    [[ "$S_OUT" != *'closed path='* ]] || return 1
    s_agy_ran && return 1
    cmp -s "$SESSION" "$SHIM/sess.before" || return 1
    if [[ -f "$SHIM/snap.before" ]]; then cmp -s "$SESSION.snapshot" "$SHIM/snap.before" || return 1; fi
    s_no_lock
}
case_s46_cont_no_sha() { s_corrupt continue 'no snapshot_sha256 field' m_no_sha && [[ "$S_ERR" == *'older version'* && "$S_ERR" == *'by hand'* ]]; }
case_s46_cont_bad_sha() { s_corrupt continue 'not a sha256 value' m_bad_sha; }
case_s46_cont_upper_sha() { s_corrupt continue 'not a sha256 value' m_upper_sha; }
case_s46_cont_dup_sha() { s_corrupt continue "duplicated or missing 'snapshot_sha256'" m_dup_sha; }
case_s46_cont_sidecar_replaced() { s_corrupt continue 'does not match the checksum' m_sidecar_replaced; }
case_s46_cont_sidecar_dir() { s_corrupt continue 'not a regular file' m_sidecar_dir; }
case_s46_cont_sidecar_missing() { s_corrupt continue 'Session snapshot not found' m_sidecar_missing; }
case_s46_cont_owned_empty() { s_corrupt continue 'empty owned entry' m_owned_empty; }
case_s46_cont_owned_undecodable() { s_corrupt continue 'unreadable owned entry' m_owned_undecodable; }
case_s46_sidecar_replaced_keeps_files() {
    # the replaced sidecar is exactly what was left there: the helper changes nothing (checked by s_corrupt) and does not
    # replace it with a fresh snapshot
    s_new; s_run --session "$SESSION"; [[ $S_CODE -eq 0 ]] || { s_fail; return 1; }
    m_sidecar_replaced
    s_run --session "$SESSION"
    [[ $S_CODE -eq 1 && "$(cat "$SESSION.snapshot")" == 'another regular file' ]]
}

# 4. --close-session: the same validation as a continuation; nothing is deleted unless everything matches
case_s46_close_ok() {
    s_new; s_run --session "$SESSION"; [[ $S_CODE -eq 0 ]] || { s_fail; return 1; }
    FAKE_AGY_WRITE_FILE="$ROOT/second.txt" s_run --session "$SESSION"; [[ $S_CODE -eq 0 ]] || { s_fail; return 1; }
    s_close
    [[ $S_CODE -eq 0 && "$S_OUT" == "[ANTIGRAVITY_SESSION] closed path=$SESSION" ]] || { s_fail; return 1; }
    [[ ! -e "$SESSION" && ! -e "$SESSION.snapshot" ]] && s_no_lock
}
case_s46_close_sidecar_missing() {
    s_new; s_run --session "$SESSION"; [[ $S_CODE -eq 0 ]] || { s_fail; return 1; }
    rm -f "$SESSION.snapshot"
    s_close
    [[ $S_CODE -eq 0 && "$S_OUT" == *'[ANTIGRAVITY_SESSION] closed'* && "$S_ERR" == *'already missing'* ]] || { s_fail; return 1; }
    [[ ! -e "$SESSION" && ! -e "$SESSION.snapshot" ]] && s_no_lock
}
case_s46_close_sidecar_replaced() { s_corrupt close 'does not match the checksum' m_sidecar_replaced && [[ "$S_ERR" == *'by hand'* ]]; }
case_s46_close_sidecar_dir() { s_corrupt close 'not a regular file' m_sidecar_dir; }
case_s46_close_no_sha() { s_corrupt close 'no snapshot_sha256 field' m_no_sha; }
case_s46_close_bad_sha() { s_corrupt close 'not a sha256 value' m_bad_sha; }
case_s46_close_non_session() {
    # a file that is not a session of this helper is never removed (and its neighbour .snapshot stays)
    s_new; printf 'hello\n' >"$SESSION"; printf 'snap\n' >"$SESSION.snapshot"
    s_close
    [[ $S_CODE -eq 1 && "$S_ERR" == *'Session file is invalid'* ]] || { s_fail; return 1; }
    [[ "$(cat "$SESSION")" == hello && "$(cat "$SESSION.snapshot")" == snap ]] && s_no_lock
}
s46_session_as_link() {
    # round 1, then the session file is moved away and a link to it is put at the session path
    s_new; rm -f "$SESSION.moved"; s_run --session "$SESSION"; [[ $S_CODE -eq 0 ]] || return 1
    mv -- "$SESSION" "$SESSION.moved"
    MSYS=winsymlinks:nativestrict ln -s -- "$SESSION.moved" "$SESSION"
    S46_MOVED_BEFORE="$(cat "$SESSION.moved")"; S46_SNAP_BEFORE="$(cat "$SESSION.snapshot")"; rm -f "$SHIM/argv"
}
s46_session_link_untouched() {
    [[ $S_CODE -eq 1 && "$S_ERR" == *'Session file must not be a link'* ]] || { s_fail; return 1; }
    [[ -L "$SESSION" && "$(cat "$SESSION.moved")" == "$S46_MOVED_BEFORE" && "$(cat "$SESSION.snapshot")" == "$S46_SNAP_BEFORE" ]] || { s_fail; return 1; }
    ! s_agy_ran && s_no_lock
}
case_s46_close_session_link() {
    s_can_link || { echo "SKIP: this host cannot create native symbolic links (s46_close_session_link)" >&2; return 0; }
    s46_session_as_link || { s_fail; return 1; }
    s_close
    local rc=0; s46_session_link_untouched || rc=1
    rm -f "$SESSION" "$SESSION.moved"; return $rc
}
case_s46_cont_session_link() {
    s_can_link || { echo "SKIP: this host cannot create native symbolic links (s46_cont_session_link)" >&2; return 0; }
    s46_session_as_link || { s_fail; return 1; }
    s_run --session "$SESSION"
    local rc=0; s46_session_link_untouched || rc=1
    rm -f "$SESSION" "$SESSION.moved"; return $rc
}
case_s46_close_unknown_field() {
    s_new; s_run --session "$SESSION"; [[ $S_CODE -eq 0 ]] || { s_fail; return 1; }
    printf 'foo=bar\n' >>"$SESSION"
    s_close
    [[ $S_CODE -eq 1 && "$S_ERR" == *'unknown field foo'* && -f "$SESSION" && -f "$SESSION.snapshot" ]]
}
case_s46_close_other_repo() {
    s_new; s_run --session "$SESSION"; [[ $S_CODE -eq 0 ]] || { s_fail; return 1; }
    local r2="$SHIM/s46repo2"; rm -rf "$r2"; mkdir -p "$r2"; git -C "$r2" init -q
    S_REPO="$r2" s_close
    [[ $S_CODE -eq 1 && "$S_ERR" == *'different repository'* ]] || { s_fail; return 1; }
    [[ -f "$SESSION" && -f "$SESSION.snapshot" ]] && s_no_lock
}

# 5. git status options: --ignore-submodules=none and --untracked-files=all
s46_sub_add() {
    local src="$SHIM/s46subsrc"
    rm -rf "$src"; mkdir -p "$src"
    git -C "$src" init -q
    git -C "$src" config user.email test@example.com; git -C "$src" config user.name Test; git -C "$src" config core.autocrlf false
    printf 'one\n' >"$src/f.txt"; git -C "$src" add f.txt; git -C "$src" commit -qm one
    git -C "$ROOT" -c protocol.file.allow=always submodule add -q "$src" sub >/dev/null 2>&1 || return 1
    git -C "$ROOT" commit -qm sub >/dev/null 2>&1 || return 1
    git -C "$ROOT" config diff.ignoreSubmodules all
}
s46_sub_dirty() {
    printf 'two\n' >>"$ROOT/sub/f.txt"
    # as intended, the default view hides the change and the explicit option shows it
    [[ -z "$(git -C "$ROOT" status --porcelain -- sub)" && -n "$(git -C "$ROOT" status --porcelain --ignore-submodules=none -- sub)" ]]
}
case_s46_submodule_plain() {
    s_new
    { s46_sub_add && s46_sub_dirty; } || { echo "SKIP: cannot build the submodule test repository (s46_submodule_plain)" >&2; return 0; }
    s_run
    [[ $S_CODE -eq 1 && "$S_ERR" == *'must be clean'* ]] && ! s_agy_ran
}
case_s46_submodule_session_start() {
    s_new
    { s46_sub_add && s46_sub_dirty; } || { echo "SKIP: cannot build the submodule test repository (s46_submodule_session_start)" >&2; return 0; }
    s_run --session "$SESSION"
    [[ $S_CODE -eq 1 && "$S_ERR" == *'must be clean'* && ! -e "$SESSION" && ! -e "$SESSION.snapshot" ]] && ! s_agy_ran && s_no_lock
}
case_s46_submodule_outside() {
    s_new
    s46_sub_add || { echo "SKIP: cannot build the submodule test repository (s46_submodule_outside)" >&2; return 0; }
    s_run --session "$SESSION"; [[ $S_CODE -eq 0 ]] || { s_fail; return 1; }
    s46_sub_dirty || { echo "SKIP: the submodule change is not hidden here (s46_submodule_outside)" >&2; return 0; }
    rm -f "$SHIM/argv"
    s_run --session "$SESSION"
    [[ $S_CODE -eq 1 && "$S_ERR" == *'outside this delegation session: sub'* ]] && ! s_agy_ran && s_no_lock
}
case_s46_untracked_hidden() {
    # status.showUntrackedFiles=no must not hide an untracked file from the clean-tree check (plain run and new session)
    s_new; git -C "$ROOT" config status.showUntrackedFiles no
    echo x >"$ROOT/untracked.txt"
    [[ -z "$(git -C "$ROOT" status --porcelain)" ]] || { echo "SKIP: showUntrackedFiles=no does not hide the file here (s46_untracked_hidden)" >&2; return 0; }
    s_run
    [[ $S_CODE -eq 1 && "$S_ERR" == *'must be clean'* ]] || { s_fail; return 1; }
    s_run --session "$SESSION"
    [[ $S_CODE -eq 1 && "$S_ERR" == *'must be clean'* && ! -e "$SESSION" ]] && ! s_agy_ran
}

# 6. failures after agy ran are a session update failure (exit 4), not an exit 1 from a die
s46_make_shims() {
    local d="$SHIM/s46shim" real_git real_mktemp
    real_git="$(command -v git)"; real_mktemp="$(command -v mktemp)"
    rm -rf "$d"; mkdir -p "$d"
    cat >"$d/git" <<EOF
#!/usr/bin/env bash
# fails "git ... -z ..." on demand (only the session code reads the status with -z)
for a in "\$@"; do
    if [[ "\$a" == "-z" && -n "\${S46_GIT_FAIL_Z:-}" ]]; then echo "simulated failure" >&2; exit 128; fi
done
exec "$real_git" "\$@"
EOF
    cat >"$d/mktemp" <<EOF
#!/usr/bin/env bash
# fails the temporary file of the status listing on demand
if [[ -n "\${S46_MKTEMP_FAIL:-}" && "\$*" == *antigravity_status* ]]; then echo "simulated failure" >&2; exit 1; fi
exec "$real_mktemp" "\$@"
EOF
    chmod +x "$d/git" "$d/mktemp"
    S46_SHIM="$d"
}
case_s46_post_run_status_failure() {
    s_new; s46_make_shims
    S_PATH_PREFIX="$S46_SHIM" S46_GIT_FAIL_Z=1 s_run --session "$SESSION"
    [[ $S_CODE -eq 4 ]] || { s_fail; return 1; }
    [[ "$S_ERR" == *'Could not update session file'* && "$S_ERR" == *'Could not read Git status'* && "$S_OUT" != *'[ANTIGRAVITY_SESSION] round='* ]] || { s_fail; return 1; }
    s_agy_ran && grep -q '^round=1$' "$SESSION" && s_no_lock
}
case_s46_post_run_mktemp_failure() {
    s_new; s46_make_shims
    S_PATH_PREFIX="$S46_SHIM" S46_MKTEMP_FAIL=1 s_run --session "$SESSION"
    [[ $S_CODE -eq 4 ]] || { s_fail; return 1; }
    [[ "$S_ERR" == *'Could not update session file'* && "$S_ERR" == *'temporary file'* && "$S_OUT" != *'[ANTIGRAVITY_SESSION] round='* ]] || { s_fail; return 1; }
    s_agy_ran && s_no_lock
}
case_s46_pre_run_status_failure_still_dies() {
    # before agy the failure is still a die (exit 1) and agy is not started
    s_new; s_run --session "$SESSION"; [[ $S_CODE -eq 0 ]] || { s_fail; return 1; }
    s46_make_shims; rm -f "$SHIM/argv"
    S_PATH_PREFIX="$S46_SHIM" S46_GIT_FAIL_Z=1 s_run --session "$SESSION"
    [[ $S_CODE -eq 1 && "$S_ERR" == *'Could not read Git status'* ]] && ! s_agy_ran && s_no_lock
}
case_s46_pre_run_mktemp_failure_still_dies() {
    s_new; s_run --session "$SESSION"; [[ $S_CODE -eq 0 ]] || { s_fail; return 1; }
    s46_make_shims; rm -f "$SHIM/argv"
    S_PATH_PREFIX="$S46_SHIM" S46_MKTEMP_FAIL=1 s_run --session "$SESSION"
    [[ $S_CODE -eq 1 && "$S_ERR" == *'temporary file'* ]] && ! s_agy_ran && s_no_lock
}

# 7. session_write on its own (its definition is read from the script)
S46_SHA="$(printf '%064d' 0 | tr '0' 'a')"
s46_sw_load() {
    ROOT="/r"
    eval "$(sed -n '/^b64e() /p' "$IMPLEMENT")"
    eval "$(sed -n '/^session_write() {/,/^}/p' "$IMPLEMENT")"
}
case_s46_write_ok() {
    local d="$SHIM/s46sw"; rm -rf "$d"; mkdir -p "$d"; : >"$d/dest"
    ( s46_sw_load; session_write "$d/dest" "$d/dest.snapshot" "$S46_SHA" 3 a.txt "b c.txt" ) || return 1
    grep -q '^version=1$' "$d/dest" && grep -q '^round=3$' "$d/dest" && grep -q "^snapshot_sha256=$S46_SHA\$" "$d/dest" || return 1
    [[ "$(grep -c '^owned=' "$d/dest")" -eq 2 && "$(ls -A "$d")" == "dest" ]]
}
case_s46_write_replaces_existing() {
    local d="$SHIM/s46sw"; rm -rf "$d"; mkdir -p "$d"; printf 'old\n' >"$d/dest"
    ( s46_sw_load; session_write "$d/dest" "$d/dest.snapshot" "$S46_SHA" 2 ) || return 1
    grep -q '^round=2$' "$d/dest" && [[ "$(ls -A "$d")" == "dest" ]]
}
case_s46_write_bad_sha() {
    local d="$SHIM/s46sw"; rm -rf "$d"; mkdir -p "$d"; printf 'old\n' >"$d/dest"
    if ( s46_sw_load; session_write "$d/dest" "$d/dest.snapshot" "XYZ" 1 ); then return 1; fi
    [[ "$(cat "$d/dest")" == old && "$(ls -A "$d")" == "dest" ]]
}
case_s46_write_dest_dir() {
    local d="$SHIM/s46sw"; rm -rf "$d"; mkdir -p "$d/dest"
    if ( s46_sw_load; session_write "$d/dest" "$d/dest.snapshot" "$S46_SHA" 1 a.txt ); then return 1; fi
    [[ -d "$d/dest" && -z "$(ls -A "$d/dest")" && "$(ls -A "$d")" == "dest" ]]
}
case_s46_write_dest_link() {
    s_can_link || { echo "SKIP: this host cannot create native symbolic links (s46_write_dest_link)" >&2; return 0; }
    local d="$SHIM/s46sw"; rm -rf "$d"; mkdir -p "$d"; printf 'target\n' >"$d/real"
    MSYS=winsymlinks:nativestrict ln -s -- "$d/real" "$d/dest"
    if ( s46_sw_load; session_write "$d/dest" "$d/dest.snapshot" "$S46_SHA" 1 a.txt ); then return 1; fi
    [[ -L "$d/dest" && "$(cat "$d/real")" == target && -z "$(ls "$d"/dest.tmp.* 2>/dev/null)" ]]
}
case_s46_write_readonly_dir() {
    # the temporary file cannot be created: the existing file stays as it was
    local d="$SHIM/s46sw"; rm -rf "$d"; mkdir -p "$d"; printf 'old\n' >"$d/dest"; chmod a-w "$d"
    if ( : >"$d/probe" ) 2>/dev/null; then rm -f "$d/probe"; chmod u+w "$d"; echo "SKIP: the directory cannot be made read-only here (s46_write_readonly_dir)" >&2; return 0; fi
    local rc=0
    if ( s46_sw_load; session_write "$d/dest" "$d/dest.snapshot" "$S46_SHA" 1 a.txt ); then rc=1; fi
    chmod u+w "$d"
    [[ $rc -eq 0 && "$(cat "$d/dest")" == old && "$(ls -A "$d")" == "dest" ]]
}
testcase() {
    local name="$1"; shift; total=$((total+1))
    if "$@"; then printf 'PASS: %s\n' "$name"; passed=$((passed+1)); else printf 'FAIL: %s\n' "$name"; fi
}
testcase normal_edit case_success
testcase wrapper_failure_exit_code case_wrapper_failure
testcase dirty_tree_refused case_dirty
testcase implement_passes_accept_edits case_agent_mode_accept_edits
testcase protected_file_violation case_protected
testcase session_start_requires_clean case_session_start_requires_clean
testcase session_round1_and_round2 case_session_round1_and_round2
testcase session_rejects_unrelated_change case_session_rejects_unrelated_change
testcase session_wrapper_failure_still_records case_session_wrapper_failure_still_records
testcase session_adopt_changes case_session_adopt_changes
testcase adopt_requires_continuation case_adopt_requires_continuation
testcase session_close case_session_close
testcase session_path_inside_repo_rejected case_session_path_inside_repo_rejected
testcase no_session_unchanged case_no_session_unchanged
testcase session_rename_entry case_session_rename_entry
testcase session_unicode_space_path case_session_unicode_space_path
testcase session_git_status_failure case_session_git_status_failure
testcase session_tampered_snapshot_field case_session_tampered_snapshot_field
testcase session_tampered_round case_session_tampered_round
testcase session_tampered_owned_traversal case_session_tampered_owned_traversal
testcase session_lock_blocks_and_releases case_session_lock_blocks_and_releases
testcase session_symlink_path_rejected case_session_symlink_path_rejected
testcase session_newline_path case_session_newline_path
testcase session_unknown_field_rejected case_session_unknown_field_rejected
testcase session_malformed_line_rejected case_session_malformed_line_rejected
testcase session_multiple_owned_lines_valid case_session_multiple_owned_lines_valid
testcase session_verify_failure_precedence case_session_verify_failure_precedence
testcase allow_requires_key case_allow_requires_key
testcase allow_default_prompt_untouched case_allow_default_prompt_untouched
testcase allow_passthrough_and_prompt case_allow_passthrough_and_prompt
testcase allow_dangerous_prompt case_allow_dangerous_prompt
testcase allow_validation_error_surfaces case_allow_validation_error_surfaces
testcase allow_rejected_before_side_effects case_allow_rejected_before_side_effects
testcase allow_file_read_once case_allow_file_read_once
testcase allow_close_session_rejected case_allow_close_session_rejected
testcase allow_file_odd_bytes_rejected case_allow_file_odd_bytes_rejected
testcase guard_config_link_content case_guard_config_link_content
testcase guard_config_worktree_link_content case_guard_config_worktree_link_content
testcase guard_config_changed case_guard_config_changed
testcase guard_hook_added case_guard_hook_added
testcase guard_hook_modified case_guard_hook_modified
testcase guard_session_round case_guard_session_round
testcase guard_quiet_when_unchanged case_guard_quiet_when_unchanged
testcase guard_symlink_hook_added case_guard_symlink_hook_added
testcase guard_symlink_retarget case_guard_symlink_retarget
testcase guard_symlink_dir_added case_guard_symlink_dir_added
testcase guard_symlink_unchanged case_guard_symlink_unchanged
testcase guard_record_failure_before case_guard_record_failure_before
testcase guard_record_failure_after case_guard_record_failure_after
testcase guard_commondir_replaced case_guard_commondir_replaced
testcase guard_hooks_empty_ok case_guard_hooks_empty_ok
testcase guard_hooks_created case_guard_hooks_created
testcase guard_hooks_deleted case_guard_hooks_deleted
testcase guard_hooks_link_to_dir case_guard_hooks_link_to_dir
testcase guard_hooks_link_to_file case_guard_hooks_link_to_file
testcase guard_include_unchanged case_guard_include_unchanged
testcase guard_include_changed case_guard_include_changed
testcase guard_includeif_changed case_guard_includeif_changed
testcase guard_include_missing_then_created case_guard_include_missing_then_created
testcase guard_include_nested_changed case_guard_include_nested_changed
testcase guard_include_cycle case_guard_include_cycle
testcase guard_include_unparsable case_guard_include_unparsable
testcase guard_include_unsupported_prefix case_guard_include_unsupported_prefix
testcase guard_hookspath_added case_guard_hookspath_added
testcase guard_hookspath_modified case_guard_hookspath_modified
testcase guard_hookspath_unchanged case_guard_hookspath_unchanged
testcase guard_hookspath_missing_then_created case_guard_hookspath_missing_then_created
testcase guard_hookspath_unresolvable case_guard_hookspath_unresolvable
testcase guard_hookspath_bad_values_in_include case_guard_hookspath_bad_values_in_include
testcase guard_hookspath_subsection_ignored case_guard_hookspath_subsection_ignored
testcase guard_hookspath_in_include case_guard_hookspath_in_include
testcase guard_hookspath_absolute case_guard_hookspath_absolute
testcase guard_hookspath_drive_form_is_relative case_guard_hookspath_drive_form_is_relative
testcase guard_hookspath_home case_guard_hookspath_home
testcase guard_hook_exec_bit case_guard_hook_exec_bit
testcase guard_hooks_dir_symlink_content case_guard_hooks_dir_symlink_content
testcase guard_hooks_dir_symlink_added case_guard_hooks_dir_symlink_added
testcase guard_hook_symlink_content case_guard_hook_symlink_content
testcase guard_hookspath_symlink_content case_guard_hookspath_symlink_content
testcase allow_dangerous_twice_rejected case_allow_dangerous_twice_rejected
testcase allow_and_dangerous_together case_allow_and_dangerous_together
testcase s46_plain_default_checks case_s46_plain_default_checks
testcase s46_plain_snapshot_changed case_s46_plain_snapshot_changed
testcase s46_snapshot_changed_new_session case_s46_snapshot_changed_new_session
testcase s46_snapshot_changed_continuation case_s46_snapshot_changed_continuation
testcase s46_session_file_changed case_s46_session_file_changed
testcase s46_session_file_replaced_by_dir case_s46_session_file_replaced_by_dir
testcase s46_lock_removed_normally case_s46_lock_removed_normally
testcase s46_lock_replaced case_s46_lock_replaced
testcase s46_lock_extra_content case_s46_lock_extra_content
testcase s46_lock_blocks_close case_s46_lock_blocks_close
testcase s46_sha_recorded case_s46_sha_recorded
testcase s46_cont_no_sha case_s46_cont_no_sha
testcase s46_cont_bad_sha case_s46_cont_bad_sha
testcase s46_cont_upper_sha case_s46_cont_upper_sha
testcase s46_cont_dup_sha case_s46_cont_dup_sha
testcase s46_cont_sidecar_replaced case_s46_cont_sidecar_replaced
testcase s46_cont_sidecar_dir case_s46_cont_sidecar_dir
testcase s46_cont_sidecar_missing case_s46_cont_sidecar_missing
testcase s46_cont_owned_empty case_s46_cont_owned_empty
testcase s46_cont_owned_undecodable case_s46_cont_owned_undecodable
testcase s46_sidecar_replaced_keeps_files case_s46_sidecar_replaced_keeps_files
testcase s46_close_ok case_s46_close_ok
testcase s46_close_sidecar_missing case_s46_close_sidecar_missing
testcase s46_close_sidecar_replaced case_s46_close_sidecar_replaced
testcase s46_close_sidecar_dir case_s46_close_sidecar_dir
testcase s46_close_no_sha case_s46_close_no_sha
testcase s46_close_bad_sha case_s46_close_bad_sha
testcase s46_close_non_session case_s46_close_non_session
testcase s46_close_session_link case_s46_close_session_link
testcase s46_cont_session_link case_s46_cont_session_link
testcase s46_close_unknown_field case_s46_close_unknown_field
testcase s46_close_other_repo case_s46_close_other_repo
testcase s46_submodule_plain case_s46_submodule_plain
testcase s46_submodule_session_start case_s46_submodule_session_start
testcase s46_submodule_outside case_s46_submodule_outside
testcase s46_untracked_hidden case_s46_untracked_hidden
testcase s46_post_run_status_failure case_s46_post_run_status_failure
testcase s46_post_run_mktemp_failure case_s46_post_run_mktemp_failure
testcase s46_pre_run_status_failure_still_dies case_s46_pre_run_status_failure_still_dies
testcase s46_pre_run_mktemp_failure_still_dies case_s46_pre_run_mktemp_failure_still_dies
testcase s46_write_ok case_s46_write_ok
testcase s46_write_replaces_existing case_s46_write_replaces_existing
testcase s46_write_bad_sha case_s46_write_bad_sha
testcase s46_write_dest_dir case_s46_write_dest_dir
testcase s46_write_dest_link case_s46_write_dest_link
testcase s46_write_readonly_dir case_s46_write_readonly_dir
printf 'Passed: %d / %d\n' "$passed" "$total"
[[ "$passed" -eq "$total" ]]
