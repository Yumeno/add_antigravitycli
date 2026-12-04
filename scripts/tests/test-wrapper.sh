#!/usr/bin/env bash
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
WRAPPER="$HERE/../antigravity-wrapper.sh"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/agy_wrapper_test.XXXXXX")"
trap 'rm -rf "$ROOT"' EXIT
mkdir "$ROOT/bin" "$ROOT/work"
cp "$HERE/fake-agy.sh" "$ROOT/bin/agy"; chmod +x "$ROOT/bin/agy"
export FAKE_AGY_ARGV="$ROOT/argv" FAKE_AGY_STDIN="$ROOT/stdin"
export ANTIGRAVITY_WRAPPER_CONFIG="$ROOT/config"
passed=0; total=0
check() {
    local name="$1"; shift
    total=$((total+1))
    if "$@"; then printf 'PASS: %s\n' "$name"; passed=$((passed+1)); else printf 'FAIL: %s\n' "$name"; fi
}

t_stdin() {
    export FAKE_AGY_OUTPUT=ok
    payload=$'日本語 "quote"\nsecond line'
    PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt "$payload" --workdir "$ROOT/work" >/dev/null 2>/dev/null &&
        [[ "$(cat "$ROOT/stdin")" == $'## Request\n\n'"$payload" ]] && ! grep -qF '日本語' "$ROOT/argv"
}
t_args() {
    export FAKE_AGY_OUTPUT=ok
    PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi --model gemini/test --sandbox --timeout 9 >/dev/null 2>/dev/null &&
        ! grep -qx -- '--print' "$ROOT/argv" && grep -qx -- '--print-timeout' "$ROOT/argv" &&
        grep -qx -- '9s' "$ROOT/argv" && grep -qx -- 'gemini/test' "$ROOT/argv" &&
        grep -qx -- '--sandbox' "$ROOT/argv" && grep -qx -- '--disable-slash-commands' "$ROOT/argv" && grep -qx -- '--new-project' "$ROOT/argv" &&
        grep -qx -- '--add-dir' "$ROOT/argv" &&
        grep -qx -- '--output-format' "$ROOT/argv" &&
        { grep -qx -- 'stream-json' "$ROOT/argv" || grep -qx -- 'json' "$ROOT/argv"; }
}
t_media() {
    export FAKE_AGY_OUTPUT=ok
    png="$ROOT/first image.png"; wav="$ROOT/second-audio.wav"
    printf '\211PNG\r\n\032\n\000\000\000\rIHDR' >"$png"
    printf 'RIFF\044\000\000\000WAVEfmt ' >"$wav"
    PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt inspect --workdir "$ROOT/work" \
        --attachment "$png" --attachment "$wav" >/dev/null 2>/dev/null &&
        grep -Fq 'original=first image.png, mime=image/png' "$ROOT/stdin" &&
        grep -Eq '2\..*original=second-audio\.wav.*mime=audio/(x-)?wav.*support=probe-verified' "$ROOT/stdin" &&
        [[ "$(grep -c -x -- '--add-dir' "$ROOT/argv")" -eq 2 ]]
}
t_exit() {
    export FAKE_AGY_OUTPUT=partial FAKE_AGY_EXIT=42
    set +e; out="$(PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi 2>/dev/null)"; code=$?; set -e
    unset FAKE_AGY_EXIT
    [[ $code -eq 42 && "$out" == *'[ANTIGRAVITY_WRAPPER_ERROR]'* ]]
}
t_empty() {
    unset FAKE_AGY_OUTPUT
    set +e; out="$(PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi 2>/dev/null)"; code=$?; set -e
    [[ $code -eq 1 && "$out" == *'[ANTIGRAVITY_WRAPPER_ERROR]'* ]]
}
# --- opt-in command execution (issue #34). The key env var is only ever set inline for one call. ---
# wopt ENVVALUE ARGS...: ENVVALUE "-" means the variable is unset; stdout+stderr go to $ROOT/wopt_out/err.
wopt() {
    local envval="$1"; shift
    rm -f "$ROOT/argv"
    set +e
    if [[ "$envval" == - ]]; then
        env -u ANTIGRAVITY_ALLOW_DANGEROUS PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi --workdir "$ROOT/work" "$@" >"$ROOT/wopt_out" 2>"$ROOT/wopt_err"
    else
        env ANTIGRAVITY_ALLOW_DANGEROUS="$envval" PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi --workdir "$ROOT/work" "$@" >"$ROOT/wopt_out" 2>"$ROOT/wopt_err"
    fi
    WOPT_CODE=$?
    set -e
}
t_danger_rejected() {
    export FAKE_AGY_OUTPUT=ok
    local envval opt
    for envval in - 0 true 11 ''; do
        printf 'x\n' >"$ROOT/allow.txt"
        for opt in "--dangerously-skip-permissions" "--allow-command|echo hi" "--allow-command-file|$ROOT/allow.txt"; do
            if [[ "$opt" == *'|'* ]]; then wopt "$envval" "${opt%%|*}" "${opt#*|}"; else wopt "$envval" "$opt"; fi
            [[ $WOPT_CODE -eq 1 && ! -e "$ROOT/argv" ]] || return 1
            grep -qF '[ANTIGRAVITY_WRAPPER_ERROR]' "$ROOT/wopt_out" || return 1
            grep -qF 'ANTIGRAVITY_ALLOW_DANGEROUS=1' "$ROOT/wopt_out" || return 1
        done
    done
}
t_danger_env_not_needed_by_default() {
    # Without any opt-in the variable is not looked at, whatever its value.
    export FAKE_AGY_OUTPUT=ok
    local envval
    for envval in - 0 junk; do
        wopt "$envval"
        [[ $WOPT_CODE -eq 0 ]] || return 1
        ! grep -qx -- '--dangerously-skip-permissions' "$ROOT/argv" || return 1
    done
}
t_dangerous_flag_passed() {
    export FAKE_AGY_OUTPUT=ok FAKE_AGY_SETTINGS_COPY="$ROOT/settings_copy_dng"
    rm -f "$ROOT/settings_copy_dng"
    wopt 1 --dangerously-skip-permissions
    unset FAKE_AGY_SETTINGS_COPY
    [[ $WOPT_CODE -eq 0 ]] || return 1
    grep -qx -- '--dangerously-skip-permissions' "$ROOT/argv" || return 1
    [[ "$(cat "$ROOT/settings_copy_dng")" == '{"agentMode":"","permissions":{"allow":[]}}' ]] || return 1
    grep -qF 'allow_commands=0 dangerous=1' "$ROOT/wopt_err" || return 1
    wopt 1 --allow-command 'echo hi'
    ! grep -qx -- '--dangerously-skip-permissions' "$ROOT/argv" || return 1
    grep -qF 'allow_commands=1 dangerous=0' "$ROOT/wopt_err" || return 1
    wopt -
    grep -qF 'allow_commands=0 dangerous=0' "$ROOT/wopt_err"
}
t_allow_command_validation() {
    export FAKE_AGY_OUTPUT=ok
    local bad c i
    local long1001; long1001="$(printf 'a%.0s' $(seq 1 1001))"
    for bad in $'a\nb' $'a\tb' $'a\rb' $'a\x01b' $'a\x7fb' 'a*b' 'regex:^ls$' 'REGEX:x' '' ' ls' 'ls ' "$long1001"; do
        wopt 1 --allow-command "$bad"
        [[ $WOPT_CODE -eq 1 && ! -e "$ROOT/argv" ]] || { printf 'not rejected: %q\n' "$bad" >&2; return 1; }
        grep -qF '[ANTIGRAVITY_WRAPPER_ERROR]' "$ROOT/wopt_out" || return 1
    done
    # Boundaries that are accepted: 1000 bytes, parentheses and quotes.
    local long1000; long1000="$(printf 'a%.0s' $(seq 1 1000))"
    for c in "$long1000" 'python -c "print(6+7)"' "echo 'a (b)'"; do
        wopt 1 --allow-command "$c"
        [[ $WOPT_CODE -eq 0 ]] || { printf 'rejected: %q\n' "$c" >&2; return 1; }
    done
    # Files: bad line, too many, missing file, more than once.
    printf 'ok one\na*b\n' >"$ROOT/allow_bad.txt"
    wopt 1 --allow-command-file "$ROOT/allow_bad.txt"
    [[ $WOPT_CODE -eq 1 && ! -e "$ROOT/argv" ]] || return 1
    for i in $(seq 1 11); do printf 'cmd %s\n' "$i"; done >"$ROOT/allow_11.txt"
    wopt 1 --allow-command-file "$ROOT/allow_11.txt"
    [[ $WOPT_CODE -eq 1 && ! -e "$ROOT/argv" ]] || return 1
    head -n 10 "$ROOT/allow_11.txt" >"$ROOT/allow_10.txt"
    wopt 1 --allow-command-file "$ROOT/allow_10.txt"
    [[ $WOPT_CODE -eq 0 ]] || return 1
    # 10 in the file plus 1 more makes 11 in total
    wopt 1 --allow-command-file "$ROOT/allow_10.txt" --allow-command 'one more'
    [[ $WOPT_CODE -eq 1 && ! -e "$ROOT/argv" ]] || return 1
    wopt 1 --allow-command-file "$ROOT/no_such_allow_file.txt"
    [[ $WOPT_CODE -eq 1 && ! -e "$ROOT/argv" ]] || return 1
    wopt 1 --allow-command a --allow-command b
    [[ $WOPT_CODE -eq 1 && ! -e "$ROOT/argv" ]] || return 1
    wopt 1 --allow-command-file "$ROOT/allow_10.txt" --allow-command-file "$ROOT/allow_10.txt"
    [[ $WOPT_CODE -eq 1 && ! -e "$ROOT/argv" ]]
}
t_allow_command_no_leftovers() {
    # A rejected command leaves no temporary file behind and starts no agy.
    rm -rf "$ROOT/atmp"; mkdir -p "$ROOT/atmp"
    export FAKE_AGY_OUTPUT=ok
    rm -f "$ROOT/argv"
    set +e
    TMPDIR="$ROOT/atmp" ANTIGRAVITY_ALLOW_DANGEROUS=1 PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi --allow-command 'a*b' >/dev/null 2>&1
    local c1=$?
    TMPDIR="$ROOT/atmp" PATH="$ROOT/bin:$PATH" env -u ANTIGRAVITY_ALLOW_DANGEROUS bash "$WRAPPER" --prompt hi --allow-command 'ok' >/dev/null 2>&1
    local c2=$?
    set -e
    [[ $c1 -eq 1 && $c2 -eq 1 && ! -e "$ROOT/argv" ]] &&
        [[ -z "$(find "$ROOT/atmp" -mindepth 1 -print -quit)" ]]
}
t_allow_command_settings() {
    export FAKE_AGY_OUTPUT=ok FAKE_AGY_SETTINGS_COPY="$ROOT/settings_copy_allow"
    local want got
    # Default mode: quotes, backslashes and parentheses are escaped as JSON.
    rm -f "$ROOT/settings_copy_allow"
    wopt 1 --allow-command 'python -c "print(6*7)"' 2>/dev/null
    # (the command above contains '*', so it must have been rejected)
    [[ $WOPT_CODE -eq 1 && ! -e "$ROOT/settings_copy_allow" ]] || { unset FAKE_AGY_SETTINGS_COPY; return 1; }
    wopt 1 --allow-command 'python -c "print(6+7)" C:\tmp\x (a)'
    [[ $WOPT_CODE -eq 0 ]] || { unset FAKE_AGY_SETTINGS_COPY; return 1; }
    want='{"agentMode":"","permissions":{"allow":["command(python -c \"print(6+7)\" C:\\tmp\\x (a))"]}}'
    got="$(cat "$ROOT/settings_copy_allow")"
    [[ "$got" == "$want" ]] || { printf 'got: %s\nwant: %s\n' "$got" "$want" >&2; unset FAKE_AGY_SETTINGS_COPY; return 1; }
    # accept-edits keeps its own structure; the file (BOM, CRLF, blank lines) and the option are summed up.
    printf '\xef\xbb\xbfls -la\r\n\r\n  \r\necho "q"\r\nlast no newline' >"$ROOT/allow_mixed.txt"
    rm -f "$ROOT/settings_copy_allow"
    wopt 1 --agent-mode accept-edits --allow-command-file "$ROOT/allow_mixed.txt" --allow-command 'git status'
    unset FAKE_AGY_SETTINGS_COPY
    [[ $WOPT_CODE -eq 0 ]] || return 1
    want='{"permissions":{"allow":["command(git status)","command(ls -la)","command(echo \"q\")","command(last no newline)"]}}'
    got="$(cat "$ROOT/settings_copy_allow")"
    [[ "$got" == "$want" ]] || { printf 'got: %s\nwant: %s\n' "$got" "$want" >&2; return 1; }
    grep -qF 'allow_commands=4 dangerous=0' "$ROOT/wopt_err"
}
# Whitespace at the ends, invisible/format characters and C1 controls are matched on UTF-8 bytes, whatever the locale.
t_allow_command_unicode_chars() {
    export FAKE_AGY_OUTPUT=ok
    local loc hex seq
    local edge=(c2a0 e19a80 e28080 e28081 e28082 e28083 e28084 e28085 e28086 e28087 e28088 e28089 e2808a e280a8 e280a9 e280af e2819f e38080)
    local invisible=(e2808b e2808c e2808d e2808e e2808f e280aa e280ab e280ac e280ad e280ae e281a0 e281a1 e281a2 e281a3 e281a4 e281a6 e281a7 e281a8 e281a9 efbbbf)
    local fine=(e28090 e281a5 c3a9 c2a1 e38182 f09f9880)
    local c1=(c280 c285 c29f)
    hexseq() { printf "$(printf '%s' "$1" | sed 's/../\\x&/g')"; }
    for loc in C C.UTF-8 ja_JP.UTF-8; do
        for hex in "${edge[@]}"; do
            seq="$(hexseq "$hex")"
            LC_ALL="$loc" wopt 1 --allow-command "a${seq}"; [[ $WOPT_CODE -eq 1 && ! -e "$ROOT/argv" ]] || { echo "trailing $hex ($loc)" >&2; return 1; }
            LC_ALL="$loc" wopt 1 --allow-command "${seq}a"; [[ $WOPT_CODE -eq 1 && ! -e "$ROOT/argv" ]] || { echo "leading $hex ($loc)" >&2; return 1; }
            LC_ALL="$loc" wopt 1 --allow-command "a${seq}b"; [[ $WOPT_CODE -eq 0 ]] || { echo "inner $hex ($loc)" >&2; return 1; }
        done
        for hex in "${invisible[@]}" "${c1[@]}"; do
            seq="$(hexseq "$hex")"
            LC_ALL="$loc" wopt 1 --allow-command "a${seq}b"; [[ $WOPT_CODE -eq 1 && ! -e "$ROOT/argv" ]] || { echo "invisible $hex ($loc)" >&2; return 1; }
        done
        for hex in "${fine[@]}"; do
            seq="$(hexseq "$hex")"
            LC_ALL="$loc" wopt 1 --allow-command "a${seq}b"; [[ $WOPT_CODE -eq 0 ]] || { echo "fine $hex ($loc)" >&2; return 1; }
            LC_ALL="$loc" wopt 1 --allow-command "${seq}"; [[ $WOPT_CODE -eq 0 ]] || { echo "fine alone $hex ($loc)" >&2; return 1; }
        done
    done
    # File: a BOM on the first line is dropped before the check, a BOM anywhere else is rejected; a line of only NBSP is not blank.
    { printf '\xef\xbb\xbf'; printf 'ls\n'; } >"$ROOT/allow_bom1.txt"
    wopt 1 --allow-command-file "$ROOT/allow_bom1.txt"; [[ $WOPT_CODE -eq 0 ]] || return 1
    { printf 'ls\n'; printf '\xef\xbb\xbfls\n'; } >"$ROOT/allow_bom2.txt"
    wopt 1 --allow-command-file "$ROOT/allow_bom2.txt"; [[ $WOPT_CODE -eq 1 && ! -e "$ROOT/argv" ]] || return 1
    { printf 'ls\n'; printf '\xc2\xa0\n'; } >"$ROOT/allow_nbsp.txt"
    wopt 1 --allow-command-file "$ROOT/allow_nbsp.txt"; [[ $WOPT_CODE -eq 1 && ! -e "$ROOT/argv" ]]
}
t_allow_command_byte_length() {
    export FAKE_AGY_OUTPUT=ok
    local loc rep a_1000 a_1001 ja333 emoji250
    rep() { local i out=''; for ((i = 0; i < $2; i++)); do out+="$1"; done; printf '%s' "$out"; }
    a_1000="$(rep a 1000)"; a_1001="$(rep a 1001)"
    ja333="$(rep "$(printf '\xe3\x81\x82')" 333)"; emoji250="$(rep "$(printf '\xf0\x9f\x98\x80')" 250)"
    for loc in C C.UTF-8 ja_JP.UTF-8; do
        LC_ALL="$loc" wopt 1 --allow-command "$a_1000"; [[ $WOPT_CODE -eq 0 ]] || { echo "ascii 1000 ($loc)" >&2; return 1; }
        LC_ALL="$loc" wopt 1 --allow-command "$a_1001"; [[ $WOPT_CODE -eq 1 && ! -e "$ROOT/argv" ]] || { echo "ascii 1001 ($loc)" >&2; return 1; }
        LC_ALL="$loc" wopt 1 --allow-command "$ja333"; [[ $WOPT_CODE -eq 0 ]] || { echo "ja 999 ($loc)" >&2; return 1; }
        LC_ALL="$loc" wopt 1 --allow-command "${ja333}a"; [[ $WOPT_CODE -eq 0 ]] || { echo "ja 1000 ($loc)" >&2; return 1; }
        LC_ALL="$loc" wopt 1 --allow-command "${ja333}aa"; [[ $WOPT_CODE -eq 1 && ! -e "$ROOT/argv" ]] || { echo "ja 1001 ($loc)" >&2; return 1; }
        LC_ALL="$loc" wopt 1 --allow-command "${ja333}$(printf '\xe3\x81\x82')"; [[ $WOPT_CODE -eq 1 && ! -e "$ROOT/argv" ]] || { echo "ja 1002 ($loc)" >&2; return 1; }
        LC_ALL="$loc" wopt 1 --allow-command "$emoji250"; [[ $WOPT_CODE -eq 0 ]] || { echo "emoji 1000 ($loc)" >&2; return 1; }
        LC_ALL="$loc" wopt 1 --allow-command "${emoji250}$(printf '\xf0\x9f\x98\x80')"; [[ $WOPT_CODE -eq 1 && ! -e "$ROOT/argv" ]] || { echo "emoji 1004 ($loc)" >&2; return 1; }
    done
    printf '%s\n' "$a_1001" >"$ROOT/allow_long.txt"
    wopt 1 --allow-command-file "$ROOT/allow_long.txt"; [[ $WOPT_CODE -eq 1 && ! -e "$ROOT/argv" ]]
}
t_exec_opt_in_before_early_exits() {
    export FAKE_AGY_OUTPUT=ok
    local opt m
    rm -f "$ANTIGRAVITY_WRAPPER_CONFIG"
    for m in --show-model "--set-model|some/model"; do
        for opt in "--allow-command|ok" "--dangerously-skip-permissions" "--allow-command|a*b"; do
            for envval in - 1; do
                local margs=("${m%%|*}"); [[ "$m" != *'|'* ]] || margs+=("${m#*|}")
                local oargs=("${opt%%|*}"); [[ "$opt" != *'|'* ]] || oargs+=("${opt#*|}")
                wopt "$envval" "${margs[@]}" "${oargs[@]}"
                [[ $WOPT_CODE -eq 1 && ! -e "$ROOT/argv" && ! -e "$ANTIGRAVITY_WRAPPER_CONFIG" ]] || { echo "early exit not blocked: $m $opt env=$envval" >&2; return 1; }
                grep -qF '[ANTIGRAVITY_WRAPPER_ERROR]' "$ROOT/wopt_out" || return 1
            done
        done
    done
    # without the key the message is about the key; with a valid opt-in the combination itself is refused
    wopt - --show-model --allow-command ok; grep -qF 'ANTIGRAVITY_ALLOW_DANGEROUS=1' "$ROOT/wopt_out" || return 1
    wopt 1 --show-model --allow-command ok; grep -qF 'cannot be combined' "$ROOT/wopt_out" || return 1
    wopt 1 --show-model --allow-command 'a*b'; grep -qF 'wildcards' "$ROOT/wopt_out" || return 1
    # plain --show-model is untouched
    wopt - --show-model; [[ $WOPT_CODE -eq 0 ]]
}
t_validate_exec_opt_in_only() {
    export FAKE_AGY_OUTPUT=ok
    rm -rf "$ROOT/vtmp"; mkdir -p "$ROOT/vtmp"
    rm -f "$ROOT/argv"
    local code
    set +e
    TMPDIR="$ROOT/vtmp" ANTIGRAVITY_ALLOW_DANGEROUS=1 PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --validate-exec-opt-in-only --allow-command 'ok' --dangerously-skip-permissions >"$ROOT/v_out" 2>&1; code=$?
    [[ $code -eq 0 && ! -s "$ROOT/v_out" ]] || { set -e; return 1; }
    TMPDIR="$ROOT/vtmp" ANTIGRAVITY_ALLOW_DANGEROUS=1 PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --validate-exec-opt-in-only --allow-command 'a*b' >"$ROOT/v_out" 2>&1; code=$?
    [[ $code -eq 1 ]] || { set -e; return 1; }
    TMPDIR="$ROOT/vtmp" PATH="$ROOT/bin:$PATH" env -u ANTIGRAVITY_ALLOW_DANGEROUS bash "$WRAPPER" --validate-exec-opt-in-only --allow-command 'ok' >"$ROOT/v_out" 2>&1; code=$?
    set -e
    [[ $code -eq 1 ]] && grep -qF 'ANTIGRAVITY_ALLOW_DANGEROUS=1' "$ROOT/v_out" &&
        [[ -z "$(find "$ROOT/vtmp" -mindepth 1 -print -quit)" && ! -e "$ROOT/argv" ]]
}
t_dangerous_twice_rejected() {
    export FAKE_AGY_OUTPUT=ok
    wopt 1 --dangerously-skip-permissions --dangerously-skip-permissions
    [[ $WOPT_CODE -eq 1 && ! -e "$ROOT/argv" ]] && grep -qF 'only once' "$ROOT/wopt_out"
}
t_allow_and_dangerous_together() {
    export FAKE_AGY_OUTPUT=ok FAKE_AGY_SETTINGS_COPY="$ROOT/settings_copy_both"
    rm -f "$ROOT/settings_copy_both"
    wopt 1 --allow-command 'echo hi' --dangerously-skip-permissions
    unset FAKE_AGY_SETTINGS_COPY
    [[ $WOPT_CODE -eq 0 ]] || return 1
    grep -qx -- '--dangerously-skip-permissions' "$ROOT/argv" || return 1
    [[ "$(cat "$ROOT/settings_copy_both")" == '{"agentMode":"","permissions":{"allow":["command(echo hi)"]}}' ]] || return 1
    grep -qF 'allow_commands=1 dangerous=1' "$ROOT/wopt_err"
}
t_allow_command_utf8_strict() {
    export FAKE_AGY_OUTPUT=ok
    local bad p i=0 loc
    for bad in '\xc3' '\x80' '\xc0\x80' '\xc1\xbf' '\xe0\x80\x80' '\xed\xa0\x80' '\xf4\x90\x80\x80' '\xf5\x80\x80\x80' '\xff' '\xe3\x81' 'a\xe3\x81\x82\x82' '\xf0\x80\x80\x80'; do
        i=$((i + 1)); p="$ROOT/allow_badutf8_$i.txt"
        for loc in C C.UTF-8; do
            { printf 'ls\n'; printf "$bad"; printf '\n'; } >"$p"
            LC_ALL="$loc" wopt 1 --allow-command-file "$p"
            [[ $WOPT_CODE -eq 1 && ! -e "$ROOT/argv" ]] && grep -qF 'not valid UTF-8' "$ROOT/wopt_out" || { echo "invalid UTF-8 #$i accepted ($loc)" >&2; return 1; }
        done
        { printf 'ls\n '; printf "$bad"; printf '\n'; } >"$p"      # also on an otherwise blank-looking line
        wopt 1 --allow-command-file "$p"
        [[ $WOPT_CODE -eq 1 && ! -e "$ROOT/argv" ]] || { echo "invalid UTF-8 #$i (blank-ish) accepted" >&2; return 1; }
        wopt 1 --allow-command "$(printf "a$bad")"
        [[ $WOPT_CODE -eq 1 && ! -e "$ROOT/argv" ]] || { echo "invalid UTF-8 arg #$i accepted" >&2; return 1; }
    done
    { printf 'ls\n'; printf '\xe3\x81\x82\xf0\x9f\x98\x80\xc3\xa9\n'; } >"$ROOT/allow_utf8_ok.txt"
    wopt 1 --allow-command-file "$ROOT/allow_utf8_ok.txt"; [[ $WOPT_CODE -eq 0 ]] || return 1
    printf 'a\rb\n' >"$ROOT/allow_cr.txt"
    wopt 1 --allow-command-file "$ROOT/allow_cr.txt"; [[ $WOPT_CODE -eq 1 && ! -e "$ROOT/argv" ]] || return 1
    printf 'a\000b\n' >"$ROOT/allow_nul.txt"
    wopt 1 --allow-command-file "$ROOT/allow_nul.txt"; [[ $WOPT_CODE -eq 1 && ! -e "$ROOT/argv" ]] && grep -qF 'NUL' "$ROOT/wopt_out"
}
t_validate_only_needs_opt_in_alone() {
    local code o
    set +e
    ANTIGRAVITY_ALLOW_DANGEROUS=1 bash "$WRAPPER" --validate-exec-opt-in-only >"$ROOT/v_out" 2>&1; code=$?
    set -e
    [[ $code -eq 1 ]] && grep -qF 'requires' "$ROOT/v_out" || return 1
    printf 'hi' >"$ROOT/vo_file.txt"
    for o in "--prompt|x" "--prompt-file|$ROOT/vo_file.txt" "--context-file|$ROOT/vo_file.txt" "--attachment|$ROOT/vo_file.txt" "--model|m" "--workdir|$ROOT/work" "--cd|$ROOT/work" "--timeout|5" "--print-timeout|5" "--agent-mode|accept-edits" "--set-model|some/model" "--show-model" "--sandbox"; do
        set +e
        if [[ "$o" == *'|'* ]]; then
            ANTIGRAVITY_ALLOW_DANGEROUS=1 bash "$WRAPPER" --validate-exec-opt-in-only --allow-command ok "${o%%|*}" "${o#*|}" >"$ROOT/v_out" 2>&1; code=$?
        else
            ANTIGRAVITY_ALLOW_DANGEROUS=1 bash "$WRAPPER" --validate-exec-opt-in-only --allow-command ok "$o" >"$ROOT/v_out" 2>&1; code=$?
        fi
        set -e
        [[ $code -eq 1 ]] && grep -qF 'cannot be combined with other options' "$ROOT/v_out" || { echo "not refused: $o" >&2; return 1; }
    done
    ANTIGRAVITY_ALLOW_DANGEROUS=1 bash "$WRAPPER" --validate-exec-opt-in-only --dangerously-skip-permissions >/dev/null 2>&1
}
t_key_not_passed_to_agy() {
    export FAKE_AGY_OUTPUT=ok FAKE_AGY_ENV_FILE="$ROOT/env_seen"
    local opt
    for opt in "--allow-command|echo hi" "--dangerously-skip-permissions"; do
        rm -f "$ROOT/env_seen"
        if [[ "$opt" == *'|'* ]]; then wopt 1 "${opt%%|*}" "${opt#*|}"; else wopt 1 "$opt"; fi
        [[ $WOPT_CODE -eq 0 && -f "$ROOT/env_seen" && "$(cat "$ROOT/env_seen")" == '<unset>' ]] || { unset FAKE_AGY_ENV_FILE; return 1; }
    done
    unset FAKE_AGY_ENV_FILE
}
t_invalid_media_cleanup() {
    mkdir -p "$ROOT/media-tmp"
    printf 'not media' >"$ROOT/not-media.bin"
    set +e
    out="$(TMPDIR="$ROOT/media-tmp" PATH="$ROOT/bin:$PATH" bash "$WRAPPER" \
        --prompt hi --attachment "$ROOT/not-media.bin" 2>/dev/null)"
    code=$?
    set -e
    [[ $code -eq 1 && "$out" == *'Unsupported or unrecognized media format'* ]] &&
        [[ -z "$(find "$ROOT/media-tmp" -mindepth 1 -print -quit)" ]]
}
t_model() {
    PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --set-model config/model >/dev/null &&
    out="$(PATH="$ROOT/bin:$PATH" ANTIGRAVITY_WRAPPER_MODEL=env/model bash "$WRAPPER" --show-model)" &&
    [[ "$out" == *'env/model (source: env)'* ]] &&
    out="$(PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --show-model)" &&
    [[ "$out" == *'config/model (source: config)'* ]]
}
t_timeout() {
    command -v timeout >/dev/null 2>&1 || return 0
    export FAKE_AGY_OUTPUT=late FAKE_AGY_SLEEP=3
    # Parent kill deadline = print-timeout + grace; shorten the grace so the kill path is quick to test.
    set +e; out="$(ANTIGRAVITY_WRAPPER_KILL_GRACE=1 PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi --timeout 1 2>/dev/null)"; code=$?; set -e
    unset FAKE_AGY_SLEEP
    [[ $code -eq 2 && "$out" == *'timed out'* ]]
}
t_denied_empty_response() {
    export FAKE_AGY_OUTPUT='' FAKE_AGY_DENIED='escalate_admin:Bash'
    set +e; out="$(PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi 2>/dev/null)"; code=$?; set -e
    unset FAKE_AGY_DENIED
    [[ $code -eq 1 && "$out" == *'permissions were denied'* && "$out" == *'[ANTIGRAVITY_DENIED_ACTIONS] escalate_admin (Bash)'* ]]
}
t_denied_with_response() {
    export FAKE_AGY_OUTPUT='fake response' FAKE_AGY_DENIED='command:Bash'
    set +e; out="$(PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi 2>/dev/null)"; code=$?; set -e
    unset FAKE_AGY_DENIED
    [[ $code -eq 0 ]] || return 1
    response_pos="${out%%fake response*}"; [[ "$response_pos" != "$out" ]] || return 1
    denied_pos="${out%%\[ANTIGRAVITY_DENIED_ACTIONS\] command \(Bash\)*}"; [[ "$denied_pos" != "$out" ]] || return 1
    [[ "${#response_pos}" -lt "${#denied_pos}" ]]
}
t_non_success_status() {
    export FAKE_AGY_OUTPUT='fake response' FAKE_AGY_STATUS='ERROR'
    set +e; out="$(PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi 2>/dev/null)"; code=$?; set -e
    unset FAKE_AGY_STATUS
    [[ $code -eq 1 && "$out" == *'status ERROR'* ]]
}
t_unparseable_output() {
    export FAKE_AGY_RAW='not json at all'
    set +e; out="$(PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi 2>/dev/null)"; code=$?; set -e
    unset FAKE_AGY_RAW
    [[ $code -eq 1 && "$out" == *'unparseable'* && "$out" == *'not json at all'* ]]
}
t_raw_empty() {
    export FAKE_AGY_RAW_EMPTY=1
    set +e; out="$(PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi 2>/dev/null)"; code=$?; set -e
    unset FAKE_AGY_RAW_EMPTY
    [[ $code -eq 1 && "$out" == *'empty output'* ]]
}
t_no_parser_fallback() {
    export FAKE_AGY_OUTPUT=ok ANTIGRAVITY_WRAPPER_JSON_TOOL=none FAKE_AGY_DENIED=escalate_admin:Bash
    set +e
    out="$(PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi 2>"$ROOT/no_parser_err")"
    code=$?
    set -e
    unset ANTIGRAVITY_WRAPPER_JSON_TOOL FAKE_AGY_DENIED
    [[ $code -eq 0 && "$out" == *'ok'* ]] || return 1
    ! grep -qx -- '--output-format' "$ROOT/argv" || return 1
    grep -qF 'denied-action detection disabled' "$ROOT/no_parser_err" || return 1
    [[ "$out" != *'[ANTIGRAVITY_DENIED_ACTIONS]'* ]]
}
t_denied_single_object() {
    export FAKE_AGY_OUTPUT='' FAKE_AGY_DENIED='escalate_admin:Bash' FAKE_AGY_DENIED_SHAPE=object
    set +e; out="$(PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi 2>/dev/null)"; code=$?; set -e
    unset FAKE_AGY_DENIED FAKE_AGY_DENIED_SHAPE
    [[ $code -eq 1 && "$out" == *'[ANTIGRAVITY_DENIED_ACTIONS] escalate_admin (Bash)'* ]]
}
t_denied_bad_type() {
    export FAKE_AGY_OUTPUT='fake response' FAKE_AGY_DENIED='escalate_admin:Bash' FAKE_AGY_DENIED_SHAPE=number
    set +e; out="$(PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi 2>/dev/null)"; code=$?; set -e
    unset FAKE_AGY_DENIED FAKE_AGY_DENIED_SHAPE
    [[ $code -eq 1 && "$out" == *'unexpected denied_actions type'* ]]
}
t_denied_dedupe() {
    export FAKE_AGY_OUTPUT='fake response' FAKE_AGY_DENIED='command:Bash,command:Bash,escalate_admin:Bash'
    set +e; out="$(PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi 2>/dev/null)"; code=$?; set -e
    unset FAKE_AGY_DENIED
    [[ $code -eq 0 && "$out" == *'[ANTIGRAVITY_DENIED_ACTIONS] command (Bash), escalate_admin (Bash)'* ]]
}
t_conversation_id_on_stderr() {
    export FAKE_AGY_OUTPUT='fake response'
    set +e; out="$(PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi 2>"$ROOT/convid_err")"; code=$?; set -e
    [[ $code -eq 0 ]] || return 1
    grep -qF 'ANTIGRAVITY: conversation_id=fake' "$ROOT/convid_err" || return 1
    [[ "$out" != *'conversation_id'* ]]
}
t_status_timeout() {
    export FAKE_AGY_OUTPUT='fake response' FAKE_AGY_STATUS=TIMEOUT
    set +e; out="$(PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi 2>/dev/null)"; code=$?; set -e
    unset FAKE_AGY_STATUS
    [[ $code -eq 2 && "$out" == *'status TIMEOUT'* ]]
}
t_stderr_tail_on_empty() {
    export FAKE_AGY_RAW_EMPTY=1 FAKE_AGY_STDERR='hint line'
    set +e; out="$(PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi 2>/dev/null)"; code=$?; set -e
    unset FAKE_AGY_RAW_EMPTY FAKE_AGY_STDERR
    [[ $code -eq 1 && "$out" == *'agy stderr (tail):'* && "$out" == *'hint line'* ]]
}
t_large_response() {
    large_file="$ROOT/large_response.txt"
    { printf '%s' "$(head -c 3000000 </dev/zero | tr '\0' 'x')"; printf '\n日本語の行\n'; } >"$large_file"
    export FAKE_AGY_RESPONSE_FILE="$large_file"
    set +e; out="$(PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi 2>/dev/null)"; code=$?; set -e
    unset FAKE_AGY_RESPONSE_FILE
    [[ $code -eq 0 ]] || return 1
    [[ "${#out}" -ge 3000000 ]] || return 1
    [[ "$out" == *'日本語の行'* ]]
}
t_crlf_and_trailing_newlines() {
    crlf_file="$ROOT/crlf_response.txt"
    printf 'line1\r\nline2\n\n\n' >"$crlf_file"
    export FAKE_AGY_RESPONSE_FILE="$crlf_file"
    set +e
    PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi >"$ROOT/crlf_out" 2>/dev/null
    code=$?
    set -e
    unset FAKE_AGY_RESPONSE_FILE
    [[ $code -eq 0 ]] || return 1
    cmp -s "$crlf_file" "$ROOT/crlf_out"
}
tool_is_usable() {
    # Some Windows setups have a PATH entry for python3/python that is a broken App
    # Execution Alias stub; command -v alone is not enough to know it actually runs.
    case "$1" in
        jq) command -v jq >/dev/null 2>&1 ;;
        python3|python) command -v "$1" >/dev/null 2>&1 && "$1" -c 'import json' >/dev/null 2>&1 ;;
        node) command -v node >/dev/null 2>&1 && node -e '1' >/dev/null 2>&1 ;;
        *) return 1 ;;
    esac
}
t_bom_input() {
    export FAKE_AGY_OUTPUT='bom response' FAKE_AGY_BOM=1
    local any_tested=0
    for tool in jq python3 python node; do
        tool_is_usable "$tool" || continue
        any_tested=1
        set +e
        out="$(PATH="$ROOT/bin:$PATH" ANTIGRAVITY_WRAPPER_JSON_TOOL="$tool" bash "$WRAPPER" --prompt hi 2>/dev/null)"
        code=$?
        set -e
        if [[ $code -ne 0 || "$out" != *'bom response'* ]]; then
            unset FAKE_AGY_OUTPUT FAKE_AGY_BOM
            return 1
        fi
    done
    unset FAKE_AGY_OUTPUT FAKE_AGY_BOM
    [[ "$any_tested" -eq 1 ]]
}
pick_stream_tool() {
    for t in python3 python node; do
        tool_is_usable "$t" && { printf '%s' "$t"; return 0; }
    done
    return 1
}

t_liveness_stream_delay() {
    local stream_tool; stream_tool="$(pick_stream_tool)" || return 0
    # ASCII-only response so the first-chunk byte comparison against the fake's first-half split
    # is unambiguous (no multi-byte UTF-8 sequence can straddle the split point).
    local response='fake response ascii only 0123456789'
    export FAKE_AGY_OUTPUT="$response" FAKE_AGY_STREAM_DELAY=3
    local expected_first="${response:0:$(( (${#response} + 1) / 2 ))}"
    local live_out="$ROOT/live_out"
    : >"$live_out"
    local start_seconds=$SECONDS
    PATH="$ROOT/bin:$PATH" ANTIGRAVITY_WRAPPER_JSON_TOOL="$stream_tool" bash "$WRAPPER" --prompt hi >"$live_out" 2>/dev/null &
    local pid=$!
    local first_nonempty_seconds=""
    local first_chunk=""
    while kill -0 "$pid" 2>/dev/null; do
        if [[ -z "$first_nonempty_seconds" && -s "$live_out" ]]; then
            first_nonempty_seconds=$SECONDS
            first_chunk="$(cat "$live_out")"
        fi
        sleep 0.2
    done
    wait "$pid"
    local exit_seconds=$SECONDS
    unset FAKE_AGY_STREAM_DELAY FAKE_AGY_OUTPUT
    [[ -n "$first_nonempty_seconds" ]] || return 1
    [[ "$first_chunk" == "$expected_first" ]] || return 1
    local gap=$((exit_seconds - first_nonempty_seconds))
    [[ "$gap" -ge 2 ]]
}
t_tool_progress_on_stderr() {
    local stream_tool; stream_tool="$(pick_stream_tool)" || return 0
    export FAKE_AGY_OUTPUT='fake response' FAKE_AGY_TOOL_EVENT=1
    set +e; out="$(PATH="$ROOT/bin:$PATH" ANTIGRAVITY_WRAPPER_JSON_TOOL="$stream_tool" bash "$WRAPPER" --prompt hi 2>"$ROOT/tool_err")"; code=$?; set -e
    unset FAKE_AGY_TOOL_EVENT FAKE_AGY_OUTPUT
    [[ $code -eq 0 ]] || return 1
    grep -qF 'ANTIGRAVITY: tool=run_command state=ACTIVE' "$ROOT/tool_err" || return 1
    grep -qF 'ANTIGRAVITY: tool=run_command state=DONE error=TOOL_ERROR: context canceled' "$ROOT/tool_err" || return 1
    [[ "$out" != *'tool='* ]]
}
t_no_result_event() {
    local stream_tool; stream_tool="$(pick_stream_tool)" || return 0
    export FAKE_AGY_OUTPUT='fake response' FAKE_AGY_NO_RESULT=1
    set +e; out="$(PATH="$ROOT/bin:$PATH" ANTIGRAVITY_WRAPPER_JSON_TOOL="$stream_tool" bash "$WRAPPER" --prompt hi 2>/dev/null)"; code=$?; set -e
    unset FAKE_AGY_NO_RESULT FAKE_AGY_OUTPUT
    [[ $code -eq 1 && "$out" == *'stream ended without a result event'* ]]
}
t_denied_with_response_after_stream() {
    local stream_tool; stream_tool="$(pick_stream_tool)" || return 0
    local no_newline_file="$ROOT/no_newline_response.txt"
    printf 'no trailing newline here' >"$no_newline_file"
    export FAKE_AGY_RESPONSE_FILE="$no_newline_file" FAKE_AGY_DENIED='command:Bash'
    set +e; out="$(PATH="$ROOT/bin:$PATH" ANTIGRAVITY_WRAPPER_JSON_TOOL="$stream_tool" bash "$WRAPPER" --prompt hi 2>/dev/null)"; code=$?; set -e
    unset FAKE_AGY_RESPONSE_FILE FAKE_AGY_DENIED
    [[ $code -eq 0 ]] || return 1
    [[ "$out" == $'no trailing newline here\n[ANTIGRAVITY_DENIED_ACTIONS] command (Bash)' ]]
}
t_utf8_delta_bytes() {
    local stream_tool; stream_tool="$(pick_stream_tool)" || return 0
    local utf8_file="$ROOT/utf8_response.txt"
    printf '日本語のテキストです。絵文字も入ります: \xF0\x9F\x98\x80 end' >"$utf8_file"
    export FAKE_AGY_RESPONSE_FILE="$utf8_file"
    set +e
    PATH="$ROOT/bin:$PATH" ANTIGRAVITY_WRAPPER_JSON_TOOL="$stream_tool" bash "$WRAPPER" --prompt hi >"$ROOT/utf8_out" 2>/dev/null
    code=$?
    set -e
    unset FAKE_AGY_RESPONSE_FILE
    [[ $code -eq 0 ]] || return 1
    cmp -s "$utf8_file" "$ROOT/utf8_out"
}
t_malformed_mid_stream_warning() {
    local stream_tool; stream_tool="$(pick_stream_tool)" || return 0
    export FAKE_AGY_OUTPUT='fake response' FAKE_AGY_GARBAGE_LINE=1
    set +e; out="$(PATH="$ROOT/bin:$PATH" ANTIGRAVITY_WRAPPER_JSON_TOOL="$stream_tool" bash "$WRAPPER" --prompt hi 2>"$ROOT/malformed_err")"; code=$?; set -e
    unset FAKE_AGY_OUTPUT FAKE_AGY_GARBAGE_LINE
    [[ $code -eq 0 && "$out" == *'fake response'* ]] || return 1
    grep -qF 'non-JSON line(s) ignored' "$ROOT/malformed_err"
}
t_fatal_error_event() {
    local stream_tool; stream_tool="$(pick_stream_tool)" || return 0
    export FAKE_AGY_ERROR_EVENT=1
    set +e; out="$(PATH="$ROOT/bin:$PATH" ANTIGRAVITY_WRAPPER_JSON_TOOL="$stream_tool" bash "$WRAPPER" --prompt hi 2>/dev/null)"; code=$?; set -e
    unset FAKE_AGY_ERROR_EVENT
    [[ $code -eq 1 && "$out" == *'fatal error'* && "$out" == *'fake fatal error'* ]]
}
t_unknown_step_progress() {
    local stream_tool; stream_tool="$(pick_stream_tool)" || return 0
    export FAKE_AGY_OUTPUT='fake response' FAKE_AGY_THOUGHT_STEP=1
    set +e; out="$(PATH="$ROOT/bin:$PATH" ANTIGRAVITY_WRAPPER_JSON_TOOL="$stream_tool" bash "$WRAPPER" --prompt hi 2>"$ROOT/thought_err")"; code=$?; set -e
    unset FAKE_AGY_OUTPUT FAKE_AGY_THOUGHT_STEP
    [[ $code -eq 0 && "$out" == *'fake response'* ]] || return 1
    grep -qF 'ANTIGRAVITY: step=thought state=ACTIVE' "$ROOT/thought_err" || return 1
    [[ "$out" != *'step=thought'* ]]
}
lock_dir_no_write() {
    # Blocks new writes into a directory. Plain chmod does not stop the owner from writing on this
    # Windows/NTFS setup (verified: chmod 500 alone is a no-op for owner writes here), so on
    # Windows we instead strip the inherited ACEs that carry the owner's write grant via icacls.
    local dir="$1"
    if command -v icacls >/dev/null 2>&1 && command -v cygpath >/dev/null 2>&1; then
        icacls "$(cygpath -w "$dir")" /inheritance:r >/dev/null 2>&1
    else
        chmod 500 "$dir" 2>/dev/null
    fi
}
unlock_dir() {
    local dir="$1"
    if command -v icacls >/dev/null 2>&1 && command -v cygpath >/dev/null 2>&1; then
        icacls "$(cygpath -w "$dir")" /inheritance:e >/dev/null 2>&1
    else
        chmod 700 "$dir" 2>/dev/null
    fi
    true
}
t_parser_failure_propagated() {
    local stream_tool; stream_tool="$(pick_stream_tool)" || return 0
    if [[ "$(id -u)" == "0" ]]; then return 0; fi
    # RESULT_FILE is created (then immediately deleted) by the wrapper before agy even starts. A
    # generous FAKE_AGY_STREAM_DELAY between the two response halves gives us a wide window to
    # lock the directory well before the parser's open(result_file, "w") for the `result` event,
    # so that write genuinely fails (verified: a lock applied shortly after wrapper start reliably
    # produces a PermissionError in the parser, vs. one applied near/after the write which can
    # race and miss it).
    export FAKE_AGY_OUTPUT='fake response' FAKE_AGY_STREAM_DELAY=8
    local result_dir="$ROOT/parser_fail_result_dir"
    mkdir -p "$result_dir"
    local live_out="$ROOT/parser_fail_out"
    local live_err="$ROOT/parser_fail_err"
    : >"$live_out"; : >"$live_err"
    PATH="$ROOT/bin:$PATH" ANTIGRAVITY_WRAPPER_JSON_TOOL="$stream_tool" ANTIGRAVITY_WRAPPER_RESULT_DIR="$result_dir" \
        bash "$WRAPPER" --prompt hi >"$live_out" 2>"$live_err" &
    local pid=$!
    # The wrapper's own mktemp (+ immediate rm -f) of RESULT_FILE happens before agy even starts;
    # locking the directory before that completes would make mktemp itself fail instead (a
    # different, uninteresting failure mode: "Unable to create temporary result file"). Wait for
    # the conversation_id line on stderr (printed right after agy's init event, well after that
    # mktemp) as a synchronization point, then lock -- agy's 8s delay before the second half of the
    # response leaves ample margin before the parser's later open(result_file, "w") for `result`.
    local synced=0
    local attempt=0
    while [[ "$attempt" -lt 100 ]]; do
        grep -qF 'ANTIGRAVITY: conversation_id=' "$live_err" 2>/dev/null && { synced=1; break; }
        sleep 0.05
        attempt=$((attempt + 1))
    done
    local locked=0
    if [[ "$synced" -eq 1 ]]; then
        lock_dir_no_write "$result_dir" && locked=1
    fi
    wait "$pid"
    local code=$?
    unlock_dir "$result_dir"
    unset FAKE_AGY_OUTPUT FAKE_AGY_STREAM_DELAY
    [[ "$locked" -eq 1 ]] || return 0
    local out; out="$(cat "$live_out")"
    [[ $code -eq 1 && "$out" == *'stream parser failed'* ]]
}
t_error_sentinel_on_new_line() {
    local stream_tool; stream_tool="$(pick_stream_tool)" || return 0
    local no_newline_file="$ROOT/no_newline_error_response.txt"
    printf 'no trailing newline before error' >"$no_newline_file"
    export FAKE_AGY_RESPONSE_FILE="$no_newline_file" FAKE_AGY_NO_RESULT=1
    set +e; out="$(PATH="$ROOT/bin:$PATH" ANTIGRAVITY_WRAPPER_JSON_TOOL="$stream_tool" bash "$WRAPPER" --prompt hi 2>/dev/null)"; code=$?; set -e
    unset FAKE_AGY_RESPONSE_FILE FAKE_AGY_NO_RESULT
    [[ $code -eq 1 ]] || return 1
    [[ "$out" == $'no trailing newline before error\n'* ]] || return 1
    [[ "$out" == *$'\n[ANTIGRAVITY_WRAPPER_ERROR]'* ]]
}
t_jq_fallback_buffered() {
    tool_is_usable jq || return 0
    export FAKE_AGY_OUTPUT=ok
    set +e
    out="$(PATH="$ROOT/bin:$PATH" ANTIGRAVITY_WRAPPER_JSON_TOOL=jq bash "$WRAPPER" --prompt hi 2>"$ROOT/jq_err")"
    code=$?
    set -e
    unset FAKE_AGY_OUTPUT
    [[ $code -eq 0 && "$out" == *'ok'* ]] || return 1
    grep -qx -- '--output-format' "$ROOT/argv" || return 1
    grep -qx -- 'json' "$ROOT/argv" || return 1
    ! grep -qx -- 'stream-json' "$ROOT/argv" || return 1
    grep -qF 'falling back to buffered output' "$ROOT/jq_err"
}
t_response_file_cleanup() {
    before="$(ls "${TMPDIR:-/tmp}" 2>/dev/null | grep -c '^antigravity_response\.' || true)"
    export FAKE_AGY_OUTPUT='ok'
    PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi >/dev/null 2>/dev/null
    unset FAKE_AGY_OUTPUT
    after="$(ls "${TMPDIR:-/tmp}" 2>/dev/null | grep -c '^antigravity_response\.' || true)"
    [[ "$before" -eq "$after" ]]
}
t_agent_mode_default() {
    # Default path: no --agent-mode given.
    export FAKE_AGY_OUTPUT=ok FAKE_AGY_SETTINGS_COPY="$ROOT/settings_copy_default"
    rm -f "$ROOT/settings_copy_default"
    local code
    set +e; PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi --workdir "$ROOT/work" >/dev/null 2>"$ROOT/am_err"; code=$?; set -e
    unset FAKE_AGY_SETTINGS_COPY
    [[ $code -eq 0 ]] || return 1
    grep -qx -- '--settings' "$ROOT/argv" || return 1
    ! grep -qx -- '--mode' "$ROOT/argv" || return 1
    [[ "$(cat "$ROOT/settings_copy_default")" == '{"agentMode":"","permissions":{"allow":[]}}' ]] || return 1
    local sp; sp="$(grep -x -A1 -- '--settings' "$ROOT/argv" | tail -n 1)"
    [[ "$sp" != "$ROOT/work"* ]] || return 1
    grep -qE 'ANTIGRAVITY: workdir=.* agent_mode=default' "$ROOT/am_err"
}
t_agent_mode_accept_edits() {
    export FAKE_AGY_OUTPUT=ok FAKE_AGY_SETTINGS_COPY="$ROOT/settings_copy_accept"
    rm -f "$ROOT/settings_copy_accept"
    local code
    set +e; PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi --workdir "$ROOT/work" --agent-mode accept-edits >/dev/null 2>"$ROOT/am_err"; code=$?; set -e
    unset FAKE_AGY_SETTINGS_COPY
    [[ $code -eq 0 ]] || return 1
    [[ "$(grep -x -A1 -- '--mode' "$ROOT/argv" | tail -n 1)" == accept-edits ]] || return 1
    grep -qx -- '--settings' "$ROOT/argv" || return 1
    [[ "$(cat "$ROOT/settings_copy_accept")" == '{"permissions":{"allow":[]}}' ]] || return 1
    local sp; sp="$(grep -x -A1 -- '--settings' "$ROOT/argv" | tail -n 1)"
    [[ "$sp" != "$ROOT/work"* ]] || return 1
    grep -qF 'agent_mode=accept-edits' "$ROOT/am_err"
}
t_agent_mode_invalid() {
    export FAKE_AGY_OUTPUT=ok
    local m out code
    for m in auto plan Default ACCEPT-EDITS ''; do
        set +e; out="$(PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi --workdir "$ROOT/work" --agent-mode "$m" 2>/dev/null)"; code=$?; set -e
        [[ $code -eq 1 && "$out" == *'[ANTIGRAVITY_WRAPPER_ERROR]'*'--agent-mode'* ]] || return 1
    done
}
t_agent_mode_cleanup() {
    rm -rf "$ROOT/stmp"; mkdir -p "$ROOT/stmp"
    local code
    export FAKE_AGY_OUTPUT=ok
    set +e; TMPDIR="$ROOT/stmp" PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi --workdir "$ROOT/work" >/dev/null 2>&1; code=$?; set -e
    [[ $code -eq 0 ]] || return 1
    [[ -z "$(find "$ROOT/stmp" -name 'antigravity_settings.*' -print -quit)" ]] || return 1
    export FAKE_AGY_OUTPUT=partial FAKE_AGY_EXIT=42
    set +e; TMPDIR="$ROOT/stmp" PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi --workdir "$ROOT/work" >/dev/null 2>&1; code=$?; set -e
    unset FAKE_AGY_EXIT
    [[ $code -eq 42 ]] || return 1
    [[ -z "$(find "$ROOT/stmp" -name 'antigravity_settings.*' -print -quit)" ]] || return 1
    if command -v timeout >/dev/null 2>&1; then
        export FAKE_AGY_OUTPUT=late FAKE_AGY_SLEEP=3
        set +e; ANTIGRAVITY_WRAPPER_KILL_GRACE=1 TMPDIR="$ROOT/stmp" PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi --workdir "$ROOT/work" --timeout 1 >/dev/null 2>&1; code=$?; set -e
        unset FAKE_AGY_SLEEP
        [[ $code -eq 2 ]] || return 1
        [[ -z "$(find "$ROOT/stmp" -name 'antigravity_settings.*' -print -quit)" ]] || return 1
    fi
    # accept-edits: each run must first prove agy saw a settings file (copied by fake-agy), then that it is gone.
    export FAKE_AGY_OUTPUT=ok FAKE_AGY_SETTINGS_COPY="$ROOT/stmp_copy"
    rm -f "$ROOT/stmp_copy"
    set +e; TMPDIR="$ROOT/stmp" PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi --workdir "$ROOT/work" --agent-mode accept-edits >/dev/null 2>&1; code=$?; set -e
    [[ $code -eq 0 && -s "$ROOT/stmp_copy" ]] || return 1
    [[ -z "$(find "$ROOT/stmp" -name 'antigravity_settings.*' -print -quit)" ]] || return 1
    export FAKE_AGY_OUTPUT=partial FAKE_AGY_EXIT=42
    rm -f "$ROOT/stmp_copy"
    set +e; TMPDIR="$ROOT/stmp" PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi --workdir "$ROOT/work" --agent-mode accept-edits >/dev/null 2>&1; code=$?; set -e
    unset FAKE_AGY_EXIT
    [[ $code -eq 42 && -s "$ROOT/stmp_copy" ]] || return 1
    [[ -z "$(find "$ROOT/stmp" -name 'antigravity_settings.*' -print -quit)" ]] || return 1
    if command -v timeout >/dev/null 2>&1; then
        export FAKE_AGY_OUTPUT=late FAKE_AGY_SLEEP=3
        rm -f "$ROOT/stmp_copy"
        set +e; ANTIGRAVITY_WRAPPER_KILL_GRACE=1 TMPDIR="$ROOT/stmp" PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi --workdir "$ROOT/work" --agent-mode accept-edits --timeout 1 >/dev/null 2>&1; code=$?; set -e
        unset FAKE_AGY_SLEEP
        [[ $code -eq 2 && -s "$ROOT/stmp_copy" ]] || return 1
        [[ -z "$(find "$ROOT/stmp" -name 'antigravity_settings.*' -print -quit)" ]] || return 1
    fi
    unset FAKE_AGY_SETTINGS_COPY
}
t_agent_mode_early_failure_cleanup() {
    # Failure after the settings file is created but before agy starts: the result-file mktemp in the
    # streaming path (forced via ANTIGRAVITY_WRAPPER_RESULT_DIR). A mktemp shim records that the settings
    # file really was created first. Needs a stream-capable parser (python3/python/node).
    local tool=''
    for t in python3 python node; do
        local flag='-c'; [[ "$t" == node ]] && flag='-e'
        if command -v "$t" >/dev/null 2>&1 && "$t" "$flag" '1' >/dev/null 2>&1; then tool="$t"; break; fi
    done
    [[ -n "$tool" ]] || return 0
    local mode real
    real="$(command -v mktemp)"
    rm -rf "$ROOT/stmp3" "$ROOT/shim"; mkdir -p "$ROOT/stmp3" "$ROOT/shim"
    {
        echo '#!/usr/bin/env bash'
        echo "echo \"\$*\" >>'$ROOT/mktemp_log'"
        echo "exec '$real' \"\$@\""
    } >"$ROOT/shim/mktemp"
    chmod +x "$ROOT/shim/mktemp"
    export FAKE_AGY_OUTPUT=ok
    for mode in default accept-edits; do
        rm -f "$ROOT/mktemp_log" "$ROOT/argv"
        set +e; out="$(ANTIGRAVITY_WRAPPER_RESULT_DIR="$ROOT/does-not-exist" TMPDIR="$ROOT/stmp3" PATH="$ROOT/shim:$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi --workdir "$ROOT/work" --agent-mode "$mode" 2>/dev/null)"; code=$?; set -e
        [[ $code -eq 1 && "$out" == *'[ANTIGRAVITY_WRAPPER_ERROR]'*'result file'* ]] || return 1
        grep -q 'antigravity_settings' "$ROOT/mktemp_log" || return 1
        [[ ! -e "$ROOT/argv" ]] || return 1
        [[ -z "$(find "$ROOT/stmp3" -name 'antigravity_settings.*' -print -quit)" ]] || return 1
    done
}
t_agent_mode_no_file_without_agy() {
    rm -rf "$ROOT/stmp2"; mkdir -p "$ROOT/stmp2"
    TMPDIR="$ROOT/stmp2" PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --show-model >/dev/null 2>&1 || return 1
    TMPDIR="$ROOT/stmp2" PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --set-model some/model >/dev/null 2>&1 || return 1
    [[ -z "$(find "$ROOT/stmp2" -mindepth 1 -print -quit)" ]]
}

t_kill_deadline_default() {
    export FAKE_AGY_OUTPUT=ok
    err="$(PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi --timeout 7 2>&1 >/dev/null)" || return 1
    [[ "$err" == *'timeout=7s'*'kill_deadline=42s'* ]] && grep -qx -- '7s' "$ROOT/argv" &&
        err="$(PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi --timeout 7 --print-timeout 10 2>&1 >/dev/null)" &&
        [[ "$err" == *'kill_deadline=45s'* ]] && grep -qx -- '10s' "$ROOT/argv"
}
t_kill_grace_env() {
    export FAKE_AGY_OUTPUT=ok
    err="$(ANTIGRAVITY_WRAPPER_KILL_GRACE=3 PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi --timeout 7 2>&1 >/dev/null)" || return 1
    [[ "$err" == *'kill_deadline=10s'* ]] || return 1
    set +e; out="$(ANTIGRAVITY_WRAPPER_KILL_GRACE=abc PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi 2>/dev/null)"; code=$?; set -e
    [[ $code -eq 1 && "$out" == *KILL_GRACE* ]]
}
t_print_timeout_no_partial() {
    export FAKE_AGY_MODE=print_timeout
    set +e; out="$(PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi --timeout 8 2>/dev/null)"; code=$?; set -e
    unset FAKE_AGY_MODE
    [[ $code -eq 2 && "$out" == *'[ANTIGRAVITY_WRAPPER_ERROR] agy CLI timed out after 8s'* && "$out" != *'non-zero status'* ]]
}
t_print_timeout_partial() {
    export FAKE_AGY_MODE=print_timeout FAKE_AGY_PARTIAL=1
    set +e; out="$(PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi --timeout 8 2>/dev/null)"; code=$?; set -e
    unset FAKE_AGY_MODE FAKE_AGY_PARTIAL
    local expected=$'partial answer\n[ANTIGRAVITY_WRAPPER_ERROR] agy CLI timed out after 8s'
    [[ $code -eq 2 && "$out" == "$expected"* ]] && [[ "$(printf '%s' "$out" | grep -c 'partial answer')" -eq 1 ]]
}
t_print_timeout_separate_option() {
    export FAKE_AGY_MODE=print_timeout
    set +e; out="$(PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi --timeout 100 --print-timeout 8 2>/dev/null)"; code=$?; set -e
    unset FAKE_AGY_MODE
    [[ $code -eq 2 && "$out" == *'timed out after 8s'* ]]
}
t_exit3_api_error() {
    export FAKE_AGY_MODE=api_error
    set +e; out="$(PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi 2>/dev/null)"; code=$?; set -e
    unset FAKE_AGY_MODE
    [[ $code -eq 3 && "$out" == *'status: 3'* && "$out" == *'quota exceeded for the requested model'* &&
        "$out" == *'finished_reason=error'* && "$out" != *'timed out'* ]]
}
t_slow_exit_after_result() {
    # --timeout 2s, agy lingers 4s after the result: past the timeout but within the default +35s grace.
    export FAKE_AGY_OUTPUT=ok FAKE_AGY_EXIT_DELAY=4
    set +e; out="$(PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi --timeout 2 2>/dev/null)"; code=$?; set -e
    unset FAKE_AGY_EXIT_DELAY
    [[ $code -eq 0 && "$out" == *ok* ]]
}
t_exit3_status_retryable() {
    export FAKE_AGY_MODE=api_error
    set +e; out="$(PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi 2>/dev/null)"; code=$?; set -e
    unset FAKE_AGY_MODE
    [[ $code -eq 3 && "$out" == *'AGY_ERROR: quota exceeded for the requested model (status=RESOURCE_EXHAUSTED, retryable=true)'* ]]
}
# Escaped quote and backslash inside short_error / result.error, for each usable JSON tool.
t_exit3_escaped_values() {
    local tool out code
    printf '%s' 'quota \"x\" hit \\ end' >"$ROOT/short_error.json"
    export FAKE_AGY_MODE=api_error FAKE_AGY_SHORT_ERROR_FILE="$ROOT/short_error.json"
    for tool in python3 python node jq; do
        tool_is_usable "$tool" || continue
        set +e; out="$(ANTIGRAVITY_WRAPPER_JSON_TOOL=$tool PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi 2>/dev/null)"; code=$?; set -e
        if [[ $code -ne 3 || "$out" != *'AGY_ERROR: quota "x" hit \ end (status='* ]]; then
            unset FAKE_AGY_MODE FAKE_AGY_SHORT_ERROR_FILE; printf '  [%s] %s\n' "$tool" "$out"; return 1
        fi
        # python3/python/node report the result's `error` too (stream path); jq reads the buffered result.
        [[ "$out" == *'finished_reason=error: quota "x" hit \ end'* ]] || { unset FAKE_AGY_MODE FAKE_AGY_SHORT_ERROR_FILE; printf '  [%s] %s\n' "$tool" "$out"; return 1; }
    done
    # No JSON tool: sed fallback; the value is left JSON-escaped but must not come back empty.
    set +e; out="$(ANTIGRAVITY_WRAPPER_JSON_TOOL=none PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi 2>/dev/null)"; code=$?; set -e
    unset FAKE_AGY_MODE FAKE_AGY_SHORT_ERROR_FILE
    [[ $code -eq 3 && "$out" == *'AGY_ERROR: quota \"x\" hit \\ end (status=RESOURCE_EXHAUSTED, retryable=true)'* ]]
}
t_jq_buffered_exit3() {
    tool_is_usable jq || return 0
    local out code
    export FAKE_AGY_MODE=print_timeout FAKE_AGY_PARTIAL=1
    set +e; out="$(ANTIGRAVITY_WRAPPER_JSON_TOOL=jq PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi --timeout 8 2>/dev/null)"; code=$?; set -e
    unset FAKE_AGY_PARTIAL
    local expected=$'partial answer\n[ANTIGRAVITY_WRAPPER_ERROR] agy CLI timed out after 8s'
    [[ $code -eq 2 && "$out" == "$expected"* && "$out" != *conversation_id* ]] || { unset FAKE_AGY_MODE; printf '  %s\n' "$out"; return 1; }
    export FAKE_AGY_MODE=print_timeout
    set +e; out="$(ANTIGRAVITY_WRAPPER_JSON_TOOL=jq PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi --timeout 8 2>/dev/null)"; code=$?; set -e
    [[ $code -eq 2 && "$out" == '[ANTIGRAVITY_WRAPPER_ERROR] agy CLI timed out after 8s'* ]] || { unset FAKE_AGY_MODE; printf '  %s\n' "$out"; return 1; }
    export FAKE_AGY_MODE=api_error
    set +e; out="$(ANTIGRAVITY_WRAPPER_JSON_TOOL=jq PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi 2>/dev/null)"; code=$?; set -e
    unset FAKE_AGY_MODE
    [[ $code -eq 3 && "$out" == '[ANTIGRAVITY_WRAPPER_ERROR]'*'(status=RESOURCE_EXHAUSTED, retryable=true)'* && "$out" != *conversation_id* ]]
}
t_kill_grace_range() {
    export FAKE_AGY_OUTPUT=ok
    local g out code
    for g in 3601 99999 -1 99999999999999; do
        set +e; out="$(ANTIGRAVITY_WRAPPER_KILL_GRACE=$g PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi 2>/dev/null)"; code=$?; set -e
        [[ $code -eq 1 && "$out" == *'0 to 3600'* ]] || return 1
    done
    err="$(ANTIGRAVITY_WRAPPER_KILL_GRACE=3600 PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi --timeout 7 2>&1 >/dev/null)" &&
        [[ "$err" == *'kill_deadline=3607s'* ]]
}
t_print_timeout_partial_result_only() {
    # No text_delta streamed; the partial response exists only in result.response (stream path).
    local out code expected=$'partial answer\n[ANTIGRAVITY_WRAPPER_ERROR] agy CLI timed out after 8s'
    export FAKE_AGY_MODE=print_timeout FAKE_AGY_PARTIAL=result
    set +e; out="$(PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi --timeout 8 2>/dev/null)"; code=$?; set -e
    unset FAKE_AGY_MODE FAKE_AGY_PARTIAL
    [[ $code -eq 2 && "$out" == "$expected"* && "$(printf '%s' "$out" | grep -c 'partial answer')" -eq 1 ]]
}
t_exit0_print_timeout_body_before_sentinel() {
    local out code expected=$'partial answer\n[ANTIGRAVITY_WRAPPER_ERROR] agy CLI timed out after 8s'
    export FAKE_AGY_MODE=print_timeout FAKE_AGY_PARTIAL=result FAKE_AGY_EXIT_CODE=0
    set +e; out="$(PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi --timeout 8 2>/dev/null)"; code=$?; set -e
    unset FAKE_AGY_MODE FAKE_AGY_PARTIAL FAKE_AGY_EXIT_CODE
    [[ $code -eq 2 && "$out" == "$expected"* ]]
}
t_status_timeout_body_before_sentinel() {
    tool_is_usable jq || return 0
    local out code expected=$'partial text\n[ANTIGRAVITY_WRAPPER_ERROR] agy reported status TIMEOUT.'
    export FAKE_AGY_OUTPUT='partial text' FAKE_AGY_STATUS=TIMEOUT
    set +e; out="$(ANTIGRAVITY_WRAPPER_JSON_TOOL=jq PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi 2>/dev/null)"; code=$?; set -e
    unset FAKE_AGY_STATUS
    [[ $code -eq 2 && "$out" == "$expected"* ]]
}
t_bom_json_response() {
    tool_is_usable jq || return 0
    local out code expected=$'partial answer\n[ANTIGRAVITY_WRAPPER_ERROR] agy CLI timed out after 8s'
    export FAKE_AGY_BOM=1 FAKE_AGY_MODE=print_timeout FAKE_AGY_PARTIAL=1
    set +e; out="$(ANTIGRAVITY_WRAPPER_JSON_TOOL=jq PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi --timeout 8 2>/dev/null)"; code=$?; set -e
    [[ $code -eq 2 && "$out" == "$expected"* ]] || { unset FAKE_AGY_BOM FAKE_AGY_MODE FAKE_AGY_PARTIAL; printf '  %s\n' "$out"; return 1; }
    export FAKE_AGY_MODE=api_error
    set +e; out="$(ANTIGRAVITY_WRAPPER_JSON_TOOL=jq PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi 2>/dev/null)"; code=$?; set -e
    unset FAKE_AGY_BOM FAKE_AGY_MODE FAKE_AGY_PARTIAL
    [[ $code -eq 3 && "$out" == *'(status=RESOURCE_EXHAUSTED, retryable=true) (finished_reason=error'* ]]
}
t_text_mode_not_misclassified() {
    local out code
    export FAKE_AGY_OUTPUT='model said "finished_reason": "print_timeout" here' FAKE_AGY_EXIT=5
    set +e; out="$(ANTIGRAVITY_WRAPPER_JSON_TOOL=none PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi 2>/dev/null)"; code=$?; set -e
    unset FAKE_AGY_EXIT
    [[ $code -eq 5 && "$out" != *'timed out'* && "$out" != *'finished_reason=print_timeout'*'non-zero'* ]]
}
t_kill_grace_leading_zero() {
    export FAKE_AGY_OUTPUT=ok
    local g out code
    for g in 08 010 00 0035; do
        set +e; out="$(ANTIGRAVITY_WRAPPER_KILL_GRACE=$g PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi 2>/dev/null)"; code=$?; set -e
        [[ $code -eq 1 && "$out" == *'0 to 3600'* ]] || return 1
    done
    ANTIGRAVITY_WRAPPER_KILL_GRACE=0 PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi >/dev/null 2>&1
}
# --- issue #31: a descendant of agy keeps stdout open -------------------------------------------
CHILD_PIDFILE="$ROOT/child.pid"
kill_leftover_child() {
    local p
    p="$(cat "$CHILD_PIDFILE" 2>/dev/null || true)"
    [[ -z "$p" ]] || kill "$p" >/dev/null 2>&1 || true
    rm -f "$CHILD_PIDFILE"
    unset FAKE_AGY_LEAVE_CHILD FAKE_AGY_CHILD_WRITE FAKE_AGY_EXIT_DELAY FAKE_AGY_PARTIAL FAKE_AGY_LINGER FAKE_AGY_LATE_WRITE FAKE_AGY_NO_RESULT FAKE_AGY_CHILD_PIDFILE FAKE_AGY_OUTPUT
}
trap 'kill_leftover_child; rm -rf "$ROOT"' EXIT
# Distinct usable stream parsers (python3 or python, plus node).
stream_tools() {
    local t
    for t in python3 python; do tool_is_usable "$t" && { printf '%s\n' "$t"; break; }; done
    tool_is_usable node && printf 'node\n'
    return 0
}
# run_guarded TOOL [wrapper args...]: sets out/code/err_text/elapsed; the wrapper is killed after 25s so a
# regression (infinite wait) fails the test instead of hanging the suite.
run_guarded() {
    local tool="$1"; shift
    local guard=()
    command -v timeout >/dev/null 2>&1 && guard=(timeout -k 2 25)
    local t0=$SECONDS
    set +e
    out="$(ANTIGRAVITY_WRAPPER_KILL_GRACE=1 ANTIGRAVITY_WRAPPER_JSON_TOOL="$tool" PATH="$ROOT/bin:$PATH" "${guard[@]}" bash "$WRAPPER" --prompt hi "$@" 2>"$ROOT/drain_err")"
    code=$?
    set -e
    elapsed=$((SECONDS - t0))
    err_text="$(cat "$ROOT/drain_err")"
}
# (a) result + normal exit, a descendant keeps stdout open: ends within the drain grace, body complete.
t_drain_child_after_result() {
    command -v timeout >/dev/null 2>&1 || return 0
    local tool rc=0 body='drain body ascii 0123456789'
    for tool in $(stream_tools); do
        export FAKE_AGY_OUTPUT="$body" FAKE_AGY_LEAVE_CHILD=1 FAKE_AGY_CHILD_PIDFILE="$CHILD_PIDFILE"
        run_guarded "$tool" --timeout 1
        kill_leftover_child
        if [[ $code -ne 0 || "$out" != "$body" || $elapsed -gt 10 || "$err_text" != *'stream drain cut after result (agy exit 0)'* ]]; then
            printf '  [%s] code=%s elapsed=%ss out=%s err=%s\n' "$tool" "$code" "$elapsed" "$out" "$err_text"; rc=1
        fi
    done
    return $rc
}
# (b) no result event, a descendant keeps stdout open: ends at PARENT_TIMEOUT+5s with exit 2 (timeout).
t_drain_child_no_result() {
    command -v timeout >/dev/null 2>&1 || return 0
    local tool rc=0
    for tool in $(stream_tools); do
        export FAKE_AGY_OUTPUT='partial body' FAKE_AGY_NO_RESULT=1 FAKE_AGY_LEAVE_CHILD=1 FAKE_AGY_CHILD_PIDFILE="$CHILD_PIDFILE"
        run_guarded "$tool" --timeout 1
        kill_leftover_child
        # PARENT_TIMEOUT = 1 + 1 = 2s, parser gives up at 2 + 5 = 7s.
        if [[ $code -ne 2 || "$out" != *'[ANTIGRAVITY_WRAPPER_ERROR] agy CLI timed out'* || $elapsed -lt 6 || $elapsed -gt 14 \
              || "$err_text" != *'stream drain timed out without a result event'* ]]; then
            printf '  [%s] code=%s elapsed=%ss out=%s err=%s\n' "$tool" "$code" "$elapsed" "$out" "$err_text"; rc=1
        fi
    done
    return $rc
}
# (c) result, then agy itself keeps running past the grace: the parser leaves at result+grace, the parent
# timeout stops agy (124), and the SUCCESS result decides: exit 0 plus the diagnostic line.
t_drain_agy_lingers_after_result() {
    command -v timeout >/dev/null 2>&1 || return 0
    local tool rc=0 body='linger body ascii'
    for tool in $(stream_tools); do
        export FAKE_AGY_OUTPUT="$body" FAKE_AGY_LINGER=30
        run_guarded "$tool" --timeout 1
        kill_leftover_child
        if [[ $code -ne 0 || "$out" != "$body" || $elapsed -gt 12 || "$err_text" != *'stream drain cut after result (agy exit '* ]]; then
            printf '  [%s] code=%s elapsed=%ss out=%s err=%s\n' "$tool" "$code" "$elapsed" "$out" "$err_text"; rc=1
        fi
    done
    return $rc
}
# (d) agy writes after the parser has stopped reading and exits non-zero: the result still decides (exit 0).
t_drain_late_write_nonzero() {
    command -v timeout >/dev/null 2>&1 || return 0
    local tool rc=0 body='late body ascii'
    for tool in $(stream_tools); do
        export FAKE_AGY_OUTPUT="$body" FAKE_AGY_LATE_WRITE=3 FAKE_AGY_LATE_EXIT=1
        run_guarded "$tool" --timeout 4
        kill_leftover_child
        if [[ $code -ne 0 || "$out" != "$body" || "$err_text" != *'stream drain cut after result (agy exit '* ]]; then
            printf '  [%s] code=%s elapsed=%ss out=%s err=%s\n' "$tool" "$code" "$elapsed" "$out" "$err_text"; rc=1
        fi
    done
    return $rc
}
# (e) a print_timeout result is still exit 2 when the stream was cut after it.
t_drain_cut_print_timeout_result() {
    command -v timeout >/dev/null 2>&1 || return 0
    local tool rc=0
    for tool in $(stream_tools); do
        export FAKE_AGY_MODE=print_timeout FAKE_AGY_EXIT_DELAY=30
        run_guarded "$tool" --timeout 1
        unset FAKE_AGY_MODE FAKE_AGY_EXIT_DELAY
        kill_leftover_child
        if [[ $code -ne 2 || "$out" != *'timed out after 1s'* ]]; then
            printf '  [%s] code=%s elapsed=%ss out=%s err=%s\n' "$tool" "$code" "$elapsed" "$out" "$err_text"; rc=1
        fi
    done
    return $rc
}
# (f) agy reports a real failure (AGY_ERROR line, exit 3) and a descendant holds the pipe: the drain cut must
# not turn it into success/exit 1; api_error stays exit 3 with its details, print_timeout stays exit 2.
t_drain_cut_agy_error_keeps_exit() {
    command -v timeout >/dev/null 2>&1 || return 0
    local tool rc=0
    for tool in $(stream_tools); do
        export FAKE_AGY_MODE=api_error FAKE_AGY_LEAVE_CHILD=1 FAKE_AGY_CHILD_PIDFILE="$CHILD_PIDFILE"
        run_guarded "$tool" --timeout 1
        kill_leftover_child
        if [[ $code -ne 3 || "$out" != *'quota exceeded for the requested model'* || "$out" == *'timed out'* || "$err_text" != *'stream drain cut after result (agy exit 3)'* ]]; then
            printf '  [%s api_error] code=%s elapsed=%ss out=%s err=%s\n' "$tool" "$code" "$elapsed" "$out" "$err_text"; rc=1
        fi
        export FAKE_AGY_MODE=print_timeout FAKE_AGY_LEAVE_CHILD=1 FAKE_AGY_CHILD_PIDFILE="$CHILD_PIDFILE"
        run_guarded "$tool" --timeout 1
        unset FAKE_AGY_MODE
        kill_leftover_child
        if [[ $code -ne 2 || "$out" != *'timed out after 1s'* ]]; then
            printf '  [%s print_timeout] code=%s elapsed=%ss out=%s err=%s\n' "$tool" "$code" "$elapsed" "$out" "$err_text"; rc=1
        fi
    done
    unset FAKE_AGY_MODE
    return $rc
}
# (f2) same, but agy itself exits 0 after printing AGY_ERROR while a descendant holds the pipe.
t_drain_cut_agy_error_exit0() {
    command -v timeout >/dev/null 2>&1 || return 0
    local tool rc=0
    for tool in $(stream_tools); do
        export FAKE_AGY_MODE=api_error FAKE_AGY_EXIT_CODE=0 FAKE_AGY_LEAVE_CHILD=1 FAKE_AGY_CHILD_PIDFILE="$CHILD_PIDFILE"
        run_guarded "$tool" --timeout 1
        kill_leftover_child
        if [[ $code -ne 3 || "$out" != *'quota exceeded for the requested model'* ]]; then
            printf '  [%s api_error] code=%s elapsed=%ss out=%s err=%s\n' "$tool" "$code" "$elapsed" "$out" "$err_text"; rc=1
        fi
        export FAKE_AGY_MODE=print_timeout FAKE_AGY_EXIT_CODE=0 FAKE_AGY_LEAVE_CHILD=1 FAKE_AGY_CHILD_PIDFILE="$CHILD_PIDFILE"
        run_guarded "$tool" --timeout 1
        kill_leftover_child
        if [[ $code -ne 2 || "$out" != *'timed out after 1s'* ]]; then
            printf '  [%s print_timeout] code=%s elapsed=%ss out=%s err=%s\n' "$tool" "$code" "$elapsed" "$out" "$err_text"; rc=1
        fi
    done
    unset FAKE_AGY_MODE FAKE_AGY_EXIT_CODE
    return $rc
}
# (g) a descendant that keeps writing to stdout cannot extend the wait beyond the grace.
t_drain_child_keeps_writing() {
    command -v timeout >/dev/null 2>&1 || return 0
    local tool rc=0 body='writer body ascii'
    for tool in $(stream_tools); do
        export FAKE_AGY_OUTPUT="$body" FAKE_AGY_LEAVE_CHILD=1 FAKE_AGY_CHILD_WRITE=1 FAKE_AGY_CHILD_PIDFILE="$CHILD_PIDFILE"
        run_guarded "$tool" --timeout 1
        kill_leftover_child
        if [[ $code -ne 0 || "$out" != "$body" || $elapsed -gt 10 || "$err_text" != *'stream drain cut after result'* ]]; then
            printf '  [%s] code=%s elapsed=%ss out=%s err=%s\n' "$tool" "$code" "$elapsed" "$out" "$err_text"; rc=1
        fi
    done
    return $rc
}
# (h) drained + AGY_ERROR while the parent timeout stops agy (124/137): classified by the AGY_ERROR reason.
t_drain_agy_error_killed_by_timeout() {
    command -v timeout >/dev/null 2>&1 || return 0
    local tool rc=0
    for tool in $(stream_tools); do
        export FAKE_AGY_MODE=api_error FAKE_AGY_EXIT_DELAY=30
        run_guarded "$tool" --timeout 1
        kill_leftover_child
        if [[ $code -ne 3 || "$out" != *'quota exceeded for the requested model'* || "$out" == *'timed out'* ]]; then
            printf '  [%s api_error] code=%s elapsed=%ss out=%s err=%s\n' "$tool" "$code" "$elapsed" "$out" "$err_text"; rc=1
        fi
        export FAKE_AGY_MODE=print_timeout FAKE_AGY_PARTIAL=result FAKE_AGY_EXIT_DELAY=30
        run_guarded "$tool" --timeout 1
        unset FAKE_AGY_MODE
        kill_leftover_child
        if [[ $code -ne 2 || "$out" != $'partial answer\n[ANTIGRAVITY_WRAPPER_ERROR] agy CLI timed out after 1s'* ]]; then
            printf '  [%s print_timeout] code=%s elapsed=%ss out=%s err=%s\n' "$tool" "$code" "$elapsed" "$out" "$err_text"; rc=1
        fi
    done
    unset FAKE_AGY_MODE
    return $rc
}
# (i) a very large --timeout (> 2^31-1 ms of parser deadline) must not make the timers fire at once.
t_drain_huge_timeout() {
    command -v timeout >/dev/null 2>&1 || return 0
    local tool rc=0 body='huge timeout body'
    for tool in $(stream_tools); do
        export FAKE_AGY_OUTPUT="$body"
        run_guarded "$tool" --timeout 2147484
        kill_leftover_child
        if [[ $code -ne 0 || "$out" != "$body" || $elapsed -gt 10 ]]; then
            printf '  [%s] code=%s elapsed=%ss out=%s err=%s\n' "$tool" "$code" "$elapsed" "$out" "$err_text"; rc=1
        fi
    done
    return $rc
}
# The default drain grace (KILL_GRACE=35) is announced on the info line (no need to wait it out).
t_drain_grace_default_info() {
    export FAKE_AGY_OUTPUT=ok
    local e
    e="$(PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi --timeout 7 2>&1 >/dev/null)" || return 1
    [[ "$e" == *'kill_deadline=42s drain_grace=35s'* ]] || return 1
    e="$(ANTIGRAVITY_WRAPPER_KILL_GRACE=4 PATH="$ROOT/bin:$PATH" bash "$WRAPPER" --prompt hi --timeout 7 2>&1 >/dev/null)" || return 1
    [[ "$e" == *'kill_deadline=11s drain_grace=4s'* ]]
}
check stdin_is_not_argv t_stdin
check expected_cli_arguments t_args
check ordered_mixed_media_staging t_media
check exit_code_and_sentinel t_exit
check empty_output_sentinel t_empty
check dangerous_flag_rejected t_danger_rejected
check dangerous_env_not_needed_by_default t_danger_env_not_needed_by_default
check dangerous_flag_passed t_dangerous_flag_passed
check allow_command_validation t_allow_command_validation
check allow_command_no_leftovers t_allow_command_no_leftovers
check allow_command_settings t_allow_command_settings
check allow_command_unicode_chars t_allow_command_unicode_chars
check allow_command_byte_length t_allow_command_byte_length
check exec_opt_in_before_early_exits t_exec_opt_in_before_early_exits
check validate_exec_opt_in_only t_validate_exec_opt_in_only
check dangerous_twice_rejected t_dangerous_twice_rejected
check allow_and_dangerous_together t_allow_and_dangerous_together
check allow_command_utf8_strict t_allow_command_utf8_strict
check validate_only_needs_opt_in_alone t_validate_only_needs_opt_in_alone
check key_not_passed_to_agy t_key_not_passed_to_agy
check invalid_media_cleanup t_invalid_media_cleanup
check model_resolution t_model
check parent_timeout t_timeout
check denied_empty_response t_denied_empty_response
check denied_with_response t_denied_with_response
check non_success_status t_non_success_status
check unparseable_output t_unparseable_output
check raw_empty t_raw_empty
check no_parser_fallback t_no_parser_fallback
check denied_single_object t_denied_single_object
check denied_bad_type t_denied_bad_type
check denied_dedupe t_denied_dedupe
check conversation_id_on_stderr t_conversation_id_on_stderr
check status_timeout t_status_timeout
check stderr_tail_on_empty t_stderr_tail_on_empty
check large_response t_large_response
check crlf_and_trailing_newlines t_crlf_and_trailing_newlines
check bom_input t_bom_input
check liveness_stream_delay t_liveness_stream_delay
check tool_progress_on_stderr t_tool_progress_on_stderr
check no_result_event t_no_result_event
check denied_with_response_after_stream t_denied_with_response_after_stream
check utf8_delta_bytes t_utf8_delta_bytes
check malformed_mid_stream_warning t_malformed_mid_stream_warning
check fatal_error_event t_fatal_error_event
check unknown_step_progress t_unknown_step_progress
check parser_failure_propagated t_parser_failure_propagated
check error_sentinel_on_new_line t_error_sentinel_on_new_line
check jq_fallback_buffered t_jq_fallback_buffered
check response_file_cleanup t_response_file_cleanup
check agent_mode_default t_agent_mode_default
check agent_mode_accept_edits t_agent_mode_accept_edits
check agent_mode_invalid_rejected t_agent_mode_invalid
check agent_mode_settings_cleanup t_agent_mode_cleanup
check agent_mode_early_failure_cleanup t_agent_mode_early_failure_cleanup
check agent_mode_no_file_without_agy t_agent_mode_no_file_without_agy
check kill_deadline_default t_kill_deadline_default
check kill_grace_env t_kill_grace_env
check print_timeout_no_partial t_print_timeout_no_partial
check print_timeout_partial t_print_timeout_partial
check print_timeout_separate_option t_print_timeout_separate_option
check exit3_api_error t_exit3_api_error
check slow_exit_after_result t_slow_exit_after_result
check exit3_status_retryable t_exit3_status_retryable
check exit3_escaped_values t_exit3_escaped_values
check jq_buffered_exit3 t_jq_buffered_exit3
check kill_grace_range t_kill_grace_range
check print_timeout_partial_result_only t_print_timeout_partial_result_only
check exit0_print_timeout_body_before_sentinel t_exit0_print_timeout_body_before_sentinel
check status_timeout_body_before_sentinel t_status_timeout_body_before_sentinel
check bom_json_response t_bom_json_response
check text_mode_not_misclassified t_text_mode_not_misclassified
check kill_grace_leading_zero t_kill_grace_leading_zero
check drain_child_after_result t_drain_child_after_result
check drain_child_no_result t_drain_child_no_result
check drain_agy_lingers_after_result t_drain_agy_lingers_after_result
check drain_late_write_nonzero t_drain_late_write_nonzero
check drain_cut_print_timeout_result t_drain_cut_print_timeout_result
check drain_cut_agy_error_keeps_exit t_drain_cut_agy_error_keeps_exit
check drain_cut_agy_error_exit0 t_drain_cut_agy_error_exit0
check drain_child_keeps_writing t_drain_child_keeps_writing
check drain_agy_error_killed_by_timeout t_drain_agy_error_killed_by_timeout
check drain_huge_timeout t_drain_huge_timeout
check drain_grace_default_info t_drain_grace_default_info
printf 'Passed: %d / %d\n' "$passed" "$total"
[[ "$passed" -eq "$total" ]]
