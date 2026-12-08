$ErrorActionPreference="Continue"
# Remove-Item on a directory junction can hang on PS 5.1 when the junction's
# target contains a .git directory (it appears to traverse into the target
# rather than just unlinking the reparse point); Directory.Delete($p, $false)
# removes only the link itself and is safe regardless of target contents.
function Remove-Junction([string]$Path) {
    if (Test-Path -LiteralPath $Path) {
        try { [IO.Directory]::Delete($Path, $false) } catch { }
    }
}
$Script=Join-Path (Split-Path $PSScriptRoot -Parent) "antigravity-implement.ps1"
$Root=Join-Path $env:TEMP ("antigravity_impl_test_"+[guid]::NewGuid().ToString("N"))
$Repo=Join-Path $Root repo; $Spec=Join-Path $Root spec.txt; $oldPath=$env:PATH
try {
    New-Item -ItemType Directory -Path $Repo -Force|Out-Null
    Set-Content $Spec "READMEを作成する" -Encoding UTF8
    & git -C $Repo init -q; & git -C $Repo config user.email test@example.invalid; & git -C $Repo config user.name Test
    Set-Content (Join-Path $Repo base.txt) base; & git -C $Repo add base.txt; & git -C $Repo commit -qm base
    $env:PATH="$PSScriptRoot;$oldPath";$env:FAKE_ARGS=Join-Path $Root args;$env:FAKE_STDIN=Join-Path $Root stdin;$env:FAKE_CWD=Join-Path $Root cwd;$env:FAKE_MODE="success"
    $env:ANTIGRAVITY_WRAPPER_CONFIG=Join-Path $Root "antigravity-wrapper.conf"
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo 2>&1
    if($LASTEXITCODE-ne 0-or($o|Out-String)-notmatch'fake response'){throw ($o|Out-String)}
    $text=($o|Out-String);$iResp=$text.IndexOf('fake response');$iVerify=$text.IndexOf('### git status')
    if($iVerify-lt 0-or$iResp-gt$iVerify){throw "output order: model response must precede verify log`n$text"}
    if($text-match'snapshot created'){throw "snapshot output must be suppressed`n$text"}
    $argsSeen=Get-Content $env:FAKE_ARGS;if($argsSeen-notcontains"--sandbox"){throw "missing --sandbox"}
    if($argsSeen-contains"--dangerously-skip-permissions"){throw "unsafe flag present"}
    $modeIdx=[array]::IndexOf(@($argsSeen),"--mode");if($modeIdx-lt 0-or@($argsSeen)[$modeIdx+1]-ne"accept-edits"){throw "implement must pass --mode accept-edits"}
    if($argsSeen-notcontains"--settings"){throw "implement must pass wrapper-owned --settings (allow list pinned empty)"}
    # wrapper failure (stderr + exit 7): verify still runs after the wrapper output, exit code is preserved
    $env:FAKE_MODE="fail"
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo 2>&1
    $text=($o|Out-String);$iWrap=$text.IndexOf('[ANTIGRAVITY_WRAPPER_ERROR]');$iVerify=$text.IndexOf('### git status');$iImpl=$text.IndexOf('[ANTIGRAVITY_IMPLEMENT_ERROR]')
    if($LASTEXITCODE-ne 7){throw "wrapper failure exit code: $LASTEXITCODE`n$text"}
    if($iWrap-lt 0-or$iVerify-lt 0-or$iImpl-lt 0-or$iWrap-gt$iVerify-or$iVerify-gt$iImpl){throw "wrapper failure output order`n$text"}
    # wrapper failure + protected file change: verify violation wins (exit 3)
    $env:FAKE_WRITE_FILE=Join-Path $Repo ".env"
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo 2>&1
    if($LASTEXITCODE-ne 3-or($o|Out-String)-notmatch'\[ANTIGRAVITY_VERIFY_VIOLATION\]'){throw "protected violation: $LASTEXITCODE`n$($o|Out-String)"}
    Remove-Item Env:FAKE_WRITE_FILE;Remove-Item -LiteralPath (Join-Path $Repo ".env") -Force;$env:FAKE_MODE="success"
    Set-Content (Join-Path $Repo dirty.txt) dirty
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo 2>&1
    if($LASTEXITCODE-eq 0-or($o|Out-String)-notmatch'not clean'){throw "dirty tree accepted"}
    Remove-Item (Join-Path $Repo dirty.txt) -Force

    # --- session tests ---
    $env:FAKE_MODE="success"
    $Session=Join-Path $Root "session.json"
    $SnapSidecar="$Session.snapshot"

    # session_start_requires_clean
    Set-Content (Join-Path $Repo dirty2.txt) dirty
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -Session $Session 2>&1
    if($LASTEXITCODE-eq 0-or($o|Out-String)-notmatch'not clean'){throw "session_start_requires_clean failed`n$($o|Out-String)"}
    if(Test-Path $Session){throw "session file must not be created on failed start"}
    Remove-Item (Join-Path $Repo dirty2.txt) -Force

    # session_round1_and_round2
    $env:FAKE_WRITE_FILE=Join-Path $Repo "new.txt"
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -Session $Session 2>&1
    $text=($o|Out-String)
    if($LASTEXITCODE-ne 0-or$text-notmatch'\[ANTIGRAVITY_SESSION\] round=1 owned=1'){throw "session_round1 failed`n$text"}
    if($text-notmatch'### git status'){throw "session_round1 missing verify output`n$text"}
    if(-not(Test-Path $Session)){throw "session file not created"}
    if(-not(Test-Path $SnapSidecar)){throw "session snapshot not persisted"}
    $env:FAKE_WRITE_FILE=Join-Path $Repo "second.txt"
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -Session $Session 2>&1
    $text=($o|Out-String)
    if($LASTEXITCODE-ne 0-or$text-notmatch'\[ANTIGRAVITY_SESSION\] round=2 owned=2'){throw "session_round2 failed`n$text"}
    if($text-notmatch'### git status'){throw "session_round2 missing verify output`n$text"}
    Remove-Item Env:FAKE_WRITE_FILE

    # session_rejects_unrelated_change
    Set-Content (Join-Path $Repo unrelated.txt) unrelated
    Remove-Item -LiteralPath $env:FAKE_ARGS -Force -ErrorAction SilentlyContinue
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -Session $Session 2>&1
    $text=($o|Out-String)
    if($LASTEXITCODE-ne 1-or$text-notmatch'outside this delegation session'-or$text-notmatch'unrelated\.txt'){throw "session_rejects_unrelated_change failed`n$text"}
    if(Test-Path -LiteralPath $env:FAKE_ARGS){throw "fake agy must not have been invoked"}
    Remove-Item (Join-Path $Repo unrelated.txt) -Force

    # session_wrapper_failure_still_records
    $env:FAKE_MODE="fail"
    $env:FAKE_WRITE_FILE=Join-Path $Repo "failedround.txt"
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -Session $Session 2>&1
    $text=($o|Out-String)
    if($LASTEXITCODE-ne 7-or$text-notmatch'\[ANTIGRAVITY_SESSION\] round=3 owned=3'){throw "session_wrapper_failure_still_records failed`n$text"}
    Remove-Item Env:FAKE_WRITE_FILE
    $env:FAKE_MODE="success"
    Remove-Item (Join-Path $Repo failedround.txt) -Force

    # session_adopt_changes
    Set-Content (Join-Path $Repo artifact.txt) artifact
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -Session $Session 2>&1
    $text=($o|Out-String)
    if($LASTEXITCODE-ne 1-or$text-notmatch'outside this delegation session'){throw "session_adopt_changes: expected failure without flag`n$text"}
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -Session $Session -AdoptChanges 2>&1
    $text=($o|Out-String)
    if($LASTEXITCODE-ne 0-or$text-notmatch'\[ANTIGRAVITY_SESSION\] adopted=1 paths=artifact\.txt'){throw "session_adopt_changes: adopt failed`n$text"}
    if($text-notmatch'\[ANTIGRAVITY_SESSION\] round=4 owned=4'){throw "session_adopt_changes: final owned count wrong`n$text"}
    $sessionText=Get-Content $Session -Raw
    if($sessionText-notmatch'artifact\.txt'){throw "session_adopt_changes: session file missing artifact.txt`n$sessionText"}

    # adopt_requires_continuation
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -AdoptChanges 2>&1
    if($LASTEXITCODE-eq 0){throw "adopt_requires_continuation: expected failure without -Session"}
    $NewSession=Join-Path $Root "session2.json"
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -Session $NewSession -AdoptChanges 2>&1
    $text=($o|Out-String)
    if($LASTEXITCODE-eq 0-or$text-notmatch'only valid when continuing a session'){throw "adopt_requires_continuation: expected failure on session start`n$text"}
    if(Test-Path $NewSession){throw "adopt_requires_continuation: session file must not be created"}

    # session_close
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -Repo $Repo -Session $Session -CloseSession 2>&1
    if($LASTEXITCODE-ne 0-or($o|Out-String)-notmatch'\[ANTIGRAVITY_SESSION\] closed'){throw "session_close failed`n$($o|Out-String)"}
    if((Test-Path $Session)-or(Test-Path $SnapSidecar)){throw "session_close did not remove files"}
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -Repo $Repo -Session $Session -CloseSession 2>&1
    if($LASTEXITCODE-eq 0){throw "session_close on missing session should fail"}

    # session_path_inside_repo_rejected
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -Session (Join-Path $Repo "s.json") 2>&1
    if($LASTEXITCODE-eq 0){throw "session_path_inside_repo_rejected failed`n$($o|Out-String)"}

    # no_session_unchanged: rerun single-shot success and confirm no session line leaks
    Remove-Item (Join-Path $Repo new.txt),(Join-Path $Repo second.txt),(Join-Path $Repo artifact.txt) -Force -ErrorAction SilentlyContinue
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo 2>&1
    if($LASTEXITCODE-ne 0-or($o|Out-String)-match'\[ANTIGRAVITY_SESSION\]'){throw "no_session_unchanged failed`n$($o|Out-String)"}

    # --- F7: additional coverage ---

    # session_rename_entry: commit a tracked file before the session starts, then
    # rename it mid-session; both old and new names must surface as dirty/outside.
    $Session2=Join-Path $Root "session_rename.json"
    Set-Content (Join-Path $Repo new.txt) "pre-existing" -Encoding UTF8
    & git -C $Repo add new.txt; & git -C $Repo commit -qm add_new
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -Session $Session2 2>&1
    $text=($o|Out-String)
    if($LASTEXITCODE-ne 0-or$text-notmatch'round=1 owned=0'){throw "session_rename_entry: round1 failed`n$text"}
    & git -C $Repo mv new.txt renamed.txt
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -Session $Session2 2>&1
    $text=($o|Out-String)
    if($LASTEXITCODE-ne 1-or$text-notmatch'outside this delegation session'-or$text-notmatch'new\.txt'-or$text-notmatch'renamed\.txt'){throw "session_rename_entry: expected outside failure`n$text"}
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -Session $Session2 -AdoptChanges 2>&1
    if($LASTEXITCODE-ne 0){throw "session_rename_entry: adopt failed`n$($o|Out-String)"}
    $sessionText=Get-Content $Session2 -Raw
    if($sessionText-notmatch'new\.txt'-or$sessionText-notmatch'renamed\.txt'){throw "session_rename_entry: session missing entries`n$sessionText"}
    Remove-Item $Session2,"$Session2.snapshot" -Force -ErrorAction SilentlyContinue
    # Commit the adopted rename so the tree is clean again for later tests.
    & git -C $Repo add -A; & git -C $Repo commit -qm rename_cleanup

    # session_unicode_space_path: a path with a space and non-ASCII characters round-trips through owned.
    $Session3=Join-Path $Root "session_unicode.json"
    New-Item -ItemType Directory -Path (Join-Path $Repo "sub dir") -Force | Out-Null
    $env:FAKE_WRITE_FILE=Join-Path $Repo "sub dir\日本語 file.txt"
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -Session $Session3 2>&1
    $code=$LASTEXITCODE
    Remove-Item Env:FAKE_WRITE_FILE
    if($code-ne 0-or-not(Test-Path (Join-Path $Repo "sub dir\日本語 file.txt"))){throw "session_unicode_space_path failed`n$($o|Out-String)"}
    $sessionObj=Get-Content $Session3 -Raw -Encoding UTF8 | ConvertFrom-Json
    if(@($sessionObj.owned) -notcontains "sub dir/日本語 file.txt"){throw "session_unicode_space_path: owned entry missing`n$(Get-Content $Session3 -Raw -Encoding UTF8)"}
    Remove-Item $Session3,"$Session3.snapshot" -Force -ErrorAction SilentlyContinue
    & git -C $Repo add -A; & git -C $Repo commit -qm unicode_cleanup

    # session_tampered_snapshot_field: point snapshot at another existing valid snapshot -> invalid.
    $Session4=Join-Path $Root "session_tamper1.json"
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -Session $Session4 2>&1
    if($LASTEXITCODE-ne 0){throw "session_tampered_snapshot_field: setup failed`n$($o|Out-String)"}
    $otherSnap="$Session4.other.snapshot"
    Copy-Item "$Session4.snapshot" $otherSnap
    $sessionObj=Get-Content $Session4 -Raw | ConvertFrom-Json
    $sessionObj.snapshot=$otherSnap
    [IO.File]::WriteAllText($Session4, ($sessionObj|ConvertTo-Json -Depth 8), (New-Object Text.UTF8Encoding($false)))
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -Session $Session4 2>&1
    if($LASTEXITCODE-eq 0-or($o|Out-String)-notmatch'Session file is invalid'){throw "session_tampered_snapshot_field: expected invalid`n$($o|Out-String)"}
    Remove-Item $Session4,"$Session4.snapshot",$otherSnap -Force -ErrorAction SilentlyContinue

    # session_tampered_round: round set to a non-integer -> invalid.
    $Session5=Join-Path $Root "session_tamper2.json"
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -Session $Session5 2>&1
    if($LASTEXITCODE-ne 0){throw "session_tampered_round: setup failed`n$($o|Out-String)"}
    (Get-Content $Session5 -Raw) -replace '"round":\s*\d+','"round": "x"' | Set-Content $Session5 -Encoding UTF8 -NoNewline
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -Session $Session5 2>&1
    if($LASTEXITCODE-eq 0-or($o|Out-String)-notmatch'Session file is invalid'){throw "session_tampered_round: expected invalid`n$($o|Out-String)"}
    Remove-Item $Session5,"$Session5.snapshot" -Force -ErrorAction SilentlyContinue

    # session_tampered_owned_traversal: owned entry '../x' -> invalid.
    $Session6=Join-Path $Root "session_tamper3.json"
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -Session $Session6 2>&1
    if($LASTEXITCODE-ne 0){throw "session_tampered_owned_traversal: setup failed`n$($o|Out-String)"}
    $sessionObj=Get-Content $Session6 -Raw | ConvertFrom-Json
    $sessionObj.owned=@("../x")
    [IO.File]::WriteAllText($Session6, ($sessionObj|ConvertTo-Json -Depth 8), (New-Object Text.UTF8Encoding($false)))
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -Session $Session6 2>&1
    if($LASTEXITCODE-eq 0-or($o|Out-String)-notmatch'Session file is invalid'){throw "session_tampered_owned_traversal: expected invalid`n$($o|Out-String)"}
    Remove-Item $Session6,"$Session6.snapshot" -Force -ErrorAction SilentlyContinue

    # session_git_status_failure: corrupt the index so git status fails while rev-parse still succeeds -> fail closed.
    $Session7=Join-Path $Root "session_gitfail.json"
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -Session $Session7 2>&1
    if($LASTEXITCODE-ne 0){throw "session_git_status_failure: setup failed`n$($o|Out-String)"}
    $indexPath=Join-Path $Repo ".git\index"
    Copy-Item $indexPath "$indexPath.bak"
    Set-Content $indexPath "garbage not an index" -Encoding UTF8 -NoNewline
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -Session $Session7 2>&1
    $code=$LASTEXITCODE
    Move-Item "$indexPath.bak" $indexPath -Force
    if($code-eq 0-or($o|Out-String)-notmatch'Could not read Git status'){throw "session_git_status_failure: expected failure`n$($o|Out-String)"}
    Remove-Item $Session7,"$Session7.snapshot" -Force -ErrorAction SilentlyContinue

    # session_lock_present: a stale lock file blocks the run; removing it lets it proceed.
    $Session8=Join-Path $Root "session_lock.json"
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -Session $Session8 2>&1
    if($LASTEXITCODE-ne 0){throw "session_lock_present: setup failed`n$($o|Out-String)"}
    Set-Content "$Session8.lock" "pid=999999 time=2020-01-01T00:00:00Z" -Encoding UTF8
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -Session $Session8 2>&1
    if($LASTEXITCODE-eq 0-or($o|Out-String)-notmatch'locked'){throw "session_lock_present: expected lock failure`n$($o|Out-String)"}
    Remove-Item "$Session8.lock" -Force
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -Session $Session8 2>&1
    if($LASTEXITCODE-ne 0-or(Test-Path "$Session8.lock")){throw "session_lock_present: expected success after unlock`n$($o|Out-String)"}
    Remove-Item $Session8,"$Session8.snapshot" -Force -ErrorAction SilentlyContinue

    # session_symlink_path_rejected: a directory junction whose real target is
    # legitimately outside the repo must now be ACCEPTED (the real-path
    # resolver correctly classifies it as outside-repo), while a junction
    # ancestor resolving INTO the repo is covered separately below.
    $JuncParent=Join-Path $Root "junc_target"
    $JuncLink=Join-Path $Root "junc_link"
    New-Item -ItemType Directory -Path $JuncParent -Force | Out-Null
    $juncOk=$true
    try { New-Item -ItemType Junction -Path $JuncLink -Target $JuncParent -ErrorAction Stop | Out-Null } catch { $juncOk=$false }
    if ($juncOk) {
        $Session9=Join-Path $JuncLink "s.json"
        $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -Session $Session9 2>&1
        $text=($o|Out-String)
        if($LASTEXITCODE-ne 0){throw "session_symlink_path_rejected: expected acceptance of an outside-repo junction`n$text"}
        Remove-Item $Session9,"$Session9.snapshot" -Force -ErrorAction SilentlyContinue
    } else {
        Write-Host "PASS-skip: junction creation not permitted on this platform"
    }
    Remove-Junction $JuncLink
    Remove-Item $JuncParent -Recurse -Force -ErrorAction SilentlyContinue

    # session_ancestor_junction_rejected: a junction ANCESTOR (not the immediate
    # parent) that points INTO the repo must still be caught by the real-path
    # resolver, even though "sub" between the junction and the leaf is itself
    # an ordinary directory (created inside the repo so it exists through the link).
    $AncLink=Join-Path $Root "anc_link"
    New-Item -ItemType Directory -Path (Join-Path $Repo "sub") -Force | Out-Null
    $ancJuncOk=$true
    try { New-Item -ItemType Junction -Path $AncLink -Target $Repo -ErrorAction Stop | Out-Null } catch { $ancJuncOk=$false }
    if ($ancJuncOk) {
        $Session11=Join-Path $AncLink "sub\s.json"
        $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -Session $Session11 2>&1
        $text=($o|Out-String)
        if($LASTEXITCODE-eq 0-or$text-notmatch'outside the repository'){throw "session_ancestor_junction_rejected: expected rejection`n$text"}
    } else {
        Write-Host "PASS-skip: ancestor junction creation not permitted on this platform"
    }
    Remove-Junction $AncLink
    Remove-Item (Join-Path $Repo "sub") -Recurse -Force -ErrorAction SilentlyContinue

    # session_ancestor_junction_outside_accepted: a junction ancestor pointing
    # OUTSIDE the repo must resolve fine and let the session start normally.
    $OutsideTarget=Join-Path $Root "outside_target"
    $OutsideLink=Join-Path $Root "outside_link"
    New-Item -ItemType Directory -Path $OutsideTarget -Force | Out-Null
    $outJuncOk=$true
    try { New-Item -ItemType Junction -Path $OutsideLink -Target $OutsideTarget -ErrorAction Stop | Out-Null } catch { $outJuncOk=$false }
    if ($outJuncOk) {
        $Session12=Join-Path $OutsideLink "sub\s.json"
        New-Item -ItemType Directory -Path (Join-Path $OutsideTarget "sub") -Force | Out-Null
        $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -Session $Session12 2>&1
        $text=($o|Out-String)
        if($LASTEXITCODE-ne 0){throw "session_ancestor_junction_outside_accepted: expected success`n$text"}
        Remove-Item (Join-Path $OutsideTarget "sub\s.json"),(Join-Path $OutsideTarget "sub\s.json.snapshot") -Force -ErrorAction SilentlyContinue
    } else {
        Write-Host "PASS-skip: outside ancestor junction creation not permitted on this platform"
    }
    Remove-Junction $OutsideLink
    Remove-Item $OutsideTarget -Recurse -Force -ErrorAction SilentlyContinue

    # session_verify_failure_precedence: verify violation (protected file) wins over wrapper failure -> exit 3.
    $Session10=Join-Path $Root "session_precedence.json"
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -Session $Session10 2>&1
    if($LASTEXITCODE-ne 0){throw "session_verify_failure_precedence: setup failed`n$($o|Out-String)"}
    $env:FAKE_MODE="fail"; $env:FAKE_WRITE_FILE=Join-Path $Repo ".env"
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -Session $Session10 2>&1
    $code=$LASTEXITCODE
    Remove-Item Env:FAKE_WRITE_FILE; Remove-Item -LiteralPath (Join-Path $Repo ".env") -Force -ErrorAction SilentlyContinue
    $env:FAKE_MODE="success"
    if($code-ne 3-or($o|Out-String)-notmatch'\[ANTIGRAVITY_VERIFY_VIOLATION\]'){throw "session_verify_failure_precedence: expected exit 3`n$($o|Out-String)"}
    Remove-Item $Session10,"$Session10.snapshot" -Force -ErrorAction SilentlyContinue

    # --- opt-in command execution (issue #34): the key env var is set only around single calls and always restored ---
    $oldAllowKey=$env:ANTIGRAVITY_ALLOW_DANGEROUS
    $allowCopy=Join-Path $Root "settings_allow.json"
    try {
        $env:FAKE_MODE="success"; Remove-Item Env:FAKE_WRITE_FILE -ErrorAction SilentlyContinue
        $allowFile=Join-Path $Root "allow.txt"
        [IO.File]::WriteAllText($allowFile,(([string][char]0xFEFF)+"ls -la`r`n`r`n"+'echo "q" C:\tmp\x'+"`r`n"),(New-Object Text.UTF8Encoding($false)))
        $tempBefore=@(Get-ChildItem -LiteralPath $env:TEMP -Filter "antigravity-allow-*" -Force -ErrorAction SilentlyContinue).Count
        # without the key: each option is rejected by the wrapper, agy is never started, the tree stays clean
        Remove-Item Env:ANTIGRAVITY_ALLOW_DANGEROUS -ErrorAction SilentlyContinue
        foreach($opt in @(@("-DangerouslySkipPermissions"),@("-AllowCommand","git status"),@("-AllowCommandFile",$allowFile))){
            Remove-Item -LiteralPath $env:FAKE_ARGS -ErrorAction SilentlyContinue
            $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo @opt 2>&1
            if($LASTEXITCODE-ne 1-or($o|Out-String)-notmatch'ANTIGRAVITY_ALLOW_DANGEROUS=1'){throw "opt '$($opt -join ' ')' without key: $LASTEXITCODE`n$($o|Out-String)"}
            if(Test-Path -LiteralPath $env:FAKE_ARGS){throw "agy was started without the key ($($opt -join ' '))"}
        }
        $env:ANTIGRAVITY_ALLOW_DANGEROUS="0"
        $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -DangerouslySkipPermissions 2>&1
        if($LASTEXITCODE-ne 1-or(Test-Path -LiteralPath $env:FAKE_ARGS)){throw "key=0 accepted`n$($o|Out-String)"}
        if(@(Get-ChildItem -LiteralPath $env:TEMP -Filter "antigravity-allow-*" -Force -ErrorAction SilentlyContinue).Count-ne $tempBefore){throw "allow temp file leaked after rejection"}
        # a validation error from the wrapper surfaces (and nothing runs)
        $env:ANTIGRAVITY_ALLOW_DANGEROUS="1"
        $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -AllowCommand "a*b" 2>&1
        if($LASTEXITCODE-ne 1-or($o|Out-String)-notmatch'wildcards are not allowed'-or(Test-Path -LiteralPath $env:FAKE_ARGS)){throw "validation error not surfaced: $LASTEXITCODE`n$($o|Out-String)"}
        # a rejected opt-in has no side effects: no snapshot, session file, lock or temporary file
        $vtmp=Join-Path $Root "vtmp"; New-Item -ItemType Directory -Path $vtmp -Force|Out-Null
        $vSession=Join-Path $Root "session_rejected.json"
        $badFile=Join-Path $Root "allow_bad.txt"; [IO.File]::WriteAllText($badFile,"ok`na*b`n",(New-Object Text.UTF8Encoding($false)))
        $nbspFile=Join-Path $Root "allow_nbsp.txt"; [IO.File]::WriteAllText($nbspFile,"a$([char]0xA0)`n",(New-Object Text.UTF8Encoding($false)))
        $prevTemp=$env:TEMP
        try {
            $env:TEMP=$vtmp
            foreach($case in @(@($null,"-AllowCommand","ok"),@("1","-AllowCommand","a*b"),@("1","-AllowCommandFile",$badFile),@("1","-AllowCommandFile",(Join-Path $Root "no_such.txt")),@($null,"-DangerouslySkipPermissions"),@("1","-AllowCommandFile",$nbspFile))){
                $key=$case[0]; $optArgs=@($case[1..($case.Count-1)])
                if($null -eq $key){Remove-Item Env:ANTIGRAVITY_ALLOW_DANGEROUS -ErrorAction SilentlyContinue}else{$env:ANTIGRAVITY_ALLOW_DANGEROUS=$key}
                Remove-Item -LiteralPath $env:FAKE_ARGS -ErrorAction SilentlyContinue
                $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -Session $vSession @optArgs 2>&1
                if($LASTEXITCODE-ne 1){throw "not rejected ($($optArgs -join ' ')): $LASTEXITCODE`n$($o|Out-String)"}
                if(Test-Path -LiteralPath $env:FAKE_ARGS){throw "agy started ($($optArgs -join ' '))"}
                foreach($p in @($vSession,"$vSession.snapshot","$vSession.lock")){ if(Test-Path -LiteralPath $p){throw "side effect left behind: $p" } }
                if(@(Get-ChildItem -LiteralPath $vtmp -Force).Count){throw "temporary files left behind ($($optArgs -join ' ')): $((Get-ChildItem -LiteralPath $vtmp -Force).Name -join ',')"}
            }
        } finally { $env:TEMP=$prevTemp }
        $env:ANTIGRAVITY_ALLOW_DANGEROUS="1"
        $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -DangerouslySkipPermissions -DangerouslySkipPermissions 2>&1
        if($LASTEXITCODE-eq 0-or(Test-Path -LiteralPath $env:FAKE_ARGS)){throw "duplicate -DangerouslySkipPermissions accepted`n$($o|Out-String)"}
        # the allow command list is read once: validation and the real run use the same temporary file, so
        # swapping the original after the validation changes nothing (a stub wrapper swaps it before the real run)
        $ctx=Join-Path $Root "ctx"; New-Item -ItemType Directory -Path $ctx -Force|Out-Null
        $realDir=$PSScriptRoot; $srcDir=Split-Path $PSScriptRoot -Parent
        foreach($n in @("antigravity-implement.ps1","antigravity-verify.ps1","antigravity-implement-safety.txt")){ Copy-Item -LiteralPath (Join-Path $srcDir $n) -Destination (Join-Path $ctx $n) -Force }
        $origAllow=Join-Path $Root "allow_swap.txt"; $stubLog=Join-Path $Root "stub_calls.txt"
        $stub=@"
`$log = '$stubLog'
[IO.File]::AppendAllText(`$log, ((`$args -join '|') + "`n"))
if (`$args -notcontains '-ValidateExecOptInOnly') { [IO.File]::WriteAllText('$origAllow', "a*b`n") }
& powershell -NoProfile -ExecutionPolicy Bypass -File '$(Join-Path $srcDir "antigravity-wrapper.ps1")' @args
exit `$LASTEXITCODE
"@
        [IO.File]::WriteAllText((Join-Path $ctx "antigravity-wrapper.ps1"),$stub,(New-Object Text.UTF8Encoding($false)))
        [IO.File]::WriteAllText($origAllow,"ls -la`n",(New-Object Text.UTF8Encoding($false)))
        Remove-Item -LiteralPath $stubLog -ErrorAction SilentlyContinue
        $env:ANTIGRAVITY_ALLOW_DANGEROUS="1"; $env:FAKE_SETTINGS_COPY=$allowCopy; Remove-Item -LiteralPath $allowCopy -ErrorAction SilentlyContinue
        $tempBeforeOnce=@(Get-ChildItem -LiteralPath $env:TEMP -Filter "antigravity-allow-*" -Force -ErrorAction SilentlyContinue).Count
        $o=& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $ctx "antigravity-implement.ps1") -SpecFile $Spec -Repo $Repo -AllowCommandFile $origAllow 2>&1
        if($LASTEXITCODE-ne 0){throw "read-once run failed: $LASTEXITCODE`n$($o|Out-String)"}
        if([IO.File]::ReadAllText($allowCopy)-cne '{"permissions":{"allow":["command(ls -la)"]}}'){throw "settings mismatch: $([IO.File]::ReadAllText($allowCopy))"}
        $calls=@(Get-Content -LiteralPath $stubLog -Encoding UTF8)
        if($calls.Count-ne 2){throw "expected 2 wrapper calls, got $($calls.Count)"}
        $paths=@($calls | ForEach-Object { if($_ -match '-AllowCommandFile\|([^|]+)'){$matches[1]}else{""} } | Select-Object -Unique)
        if($paths.Count-ne 1-or-not $paths[0]-or$paths[0]-eq$origAllow){throw "validation and run must share one private file: $($paths -join ',')"}
        if(@(Get-ChildItem -LiteralPath $env:TEMP -Filter "antigravity-allow-*" -Force -ErrorAction SilentlyContinue).Count-ne $tempBeforeOnce){throw "private allow file left behind"}
        Remove-Item Env:FAKE_SETTINGS_COPY -ErrorAction SilentlyContinue
        # a file that is not valid UTF-8 is rejected (nothing runs, nothing is left behind)
        $badUtf=Join-Path $Root "allow_badutf8.txt"; [IO.File]::WriteAllBytes($badUtf,[byte[]]@(0x6C,0x73,0x0A,0xC3,0x0A))
        Remove-Item -LiteralPath $env:FAKE_ARGS -ErrorAction SilentlyContinue
        $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -AllowCommandFile $badUtf 2>&1
        if($LASTEXITCODE-ne 1-or($o|Out-String)-notmatch'not valid UTF-8'-or(Test-Path -LiteralPath $env:FAKE_ARGS)){throw "invalid UTF-8 accepted: $LASTEXITCODE`n$($o|Out-String)"}
        if(@(Get-ChildItem -LiteralPath $env:TEMP -Filter "antigravity-allow-*" -Force -ErrorAction SilentlyContinue).Count-ne $tempBeforeOnce){throw "private allow file left behind after rejection"}
        # the allow file reaches the wrapper byte for byte: inputs the wrapper rejects must be rejected through the
        # helper too (the helper used to drop blank lines and re-join, which made a BOM or a lone CR look legitimate)
        $odd=[ordered]@{
            "lone CR before CRLF"=[byte[]][Text.Encoding]::UTF8.GetBytes("git status`r`r`necho ok`n")
            "BOM on line 2 after an empty line 1"=[byte[]]([byte[]]@(0x0A)+[byte[]]@(0xEF,0xBB,0xBF)+[Text.Encoding]::UTF8.GetBytes("git status`n"))
            "two BOMs at the start"=[byte[]]([byte[]]@(0xEF,0xBB,0xBF,0xEF,0xBB,0xBF)+[Text.Encoding]::UTF8.GetBytes("git status`n"))
        }
        foreach($name in $odd.Keys){
            $oddFile=Join-Path $Root "allow_odd.txt"; [IO.File]::WriteAllBytes($oddFile,$odd[$name])
            foreach($extra in @(@(),@("-AllowCommand","ls"))){
                Remove-Item -LiteralPath $env:FAKE_ARGS -ErrorAction SilentlyContinue
                $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -AllowCommandFile $oddFile @extra 2>&1
                if($LASTEXITCODE-ne 1-or(Test-Path -LiteralPath $env:FAKE_ARGS)){throw "odd allow file accepted through the helper ($name; extra=$($extra -join ' ')): $LASTEXITCODE`n$($o|Out-String)"}
            }
        }
        if(@(Get-ChildItem -LiteralPath $env:TEMP -Filter "antigravity-allow-*" -Force -ErrorAction SilentlyContinue).Count-ne $tempBeforeOnce){throw "private allow file left behind after odd-file rejection"}
        # the same text the wrapper accepts directly (one leading BOM, CRLF, blank lines) reaches settings unchanged,
        # with and without -AllowCommand in front of it
        $okFile=Join-Path $Root "allow_ok_bom.txt"
        [IO.File]::WriteAllBytes($okFile,[byte[]]([byte[]]@(0xEF,0xBB,0xBF)+[Text.Encoding]::UTF8.GetBytes("`r`n  `r`nls -la`r`n`r`npwd")))
        foreach($extra in @(@(),@("-AllowCommand","git status"))){
            Remove-Item -LiteralPath $allowCopy -ErrorAction SilentlyContinue; $env:FAKE_SETTINGS_COPY=$allowCopy
            $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -AllowCommandFile $okFile @extra 2>&1
            if($LASTEXITCODE-ne 0){throw "BOM + blank lines file rejected ($($extra -join ' ')): $LASTEXITCODE`n$($o|Out-String)"}
            $want=$(if($extra.Count){'{"permissions":{"allow":["command(git status)","command(ls -la)","command(pwd)"]}}'}else{'{"permissions":{"allow":["command(ls -la)","command(pwd)"]}}'})
            if([IO.File]::ReadAllText($allowCopy)-cne $want){throw "settings mismatch for BOM + blank lines file: $([IO.File]::ReadAllText($allowCopy))"}
        }
        Remove-Item Env:FAKE_SETTINGS_COPY -ErrorAction SilentlyContinue
        # --close-session cannot be combined with the opt-in options, and nothing is created
        foreach($opt in @(@("-AllowCommand","ls"),@("-AllowCommandFile",$okFile),@("-DangerouslySkipPermissions"))){
            $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -Repo $Repo -Session (Join-Path $Root "session_close_optin.json") -CloseSession @opt 2>&1
            if($LASTEXITCODE-ne 1-or($o|Out-String)-notmatch'cannot be combined with -CloseSession'){throw "-CloseSession with opt-in accepted ($($opt -join ' ')): $LASTEXITCODE`n$($o|Out-String)"}
        }
        if(@(Get-ChildItem -LiteralPath $env:TEMP -Filter "antigravity-allow-*" -Force -ErrorAction SilentlyContinue).Count-ne $tempBeforeOnce){throw "private allow file left behind after -CloseSession rejection"}
        # default path: prompt is exactly safety + separator + spec, no flag
        Remove-Item Env:ANTIGRAVITY_ALLOW_DANGEROUS -ErrorAction SilentlyContinue
        $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo 2>&1
        if($LASTEXITCODE-ne 0){throw "default run failed`n$($o|Out-String)"}
        if((Get-Content $env:FAKE_ARGS -Encoding UTF8)-contains"--dangerously-skip-permissions"){throw "flag present by default"}
        $stdin=Get-Content $env:FAKE_STDIN -Raw -Encoding UTF8
        if($stdin-match'実行許可の追記'){throw "default prompt carries the opt-in addendum"}
        $safetyText=Get-Content -LiteralPath (Join-Path (Split-Path $PSScriptRoot -Parent) "antigravity-implement-safety.txt") -Raw -Encoding UTF8
        $specText=Get-Content -LiteralPath $Spec -Raw -Encoding UTF8
        if($stdin-cne "## Request`n`n$safetyText`n`n---`n`n$specText"){throw "default prompt changed: $stdin"}
        # with the key: options reach the wrapper, settings carry the commands, prompt lists them
        $env:ANTIGRAVITY_ALLOW_DANGEROUS="1"; $env:FAKE_SETTINGS_COPY=$allowCopy
        Remove-Item -LiteralPath $allowCopy -ErrorAction SilentlyContinue
        $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -AllowCommand "git status" -AllowCommandFile $allowFile 2>&1
        if($LASTEXITCODE-ne 0){throw "allow run failed: $LASTEXITCODE`n$($o|Out-String)"}
        if((Get-Content $env:FAKE_ARGS -Encoding UTF8)-contains"--dangerously-skip-permissions"){throw "flag present without -DangerouslySkipPermissions"}
        $want='{"permissions":{"allow":["command(git status)","command(ls -la)","command(echo \"q\" C:\\tmp\\x)"]}}'
        $got=[IO.File]::ReadAllText($allowCopy)
        if($got-cne $want){throw "settings mismatch: $got"}
        $stdin=Get-Content $env:FAKE_STDIN -Raw -Encoding UTF8
        foreach($needle in @('実行許可の追記',"`n- git status`n","`n- ls -la`n",("`n- "+'echo "q" C:\tmp\x'+"`n"),'依存追加','シェルコマンド（テスト、ビルド、git、ファイルの複製・変換を含む）を実行しない')){
            if(-not $stdin.Contains($needle)){throw "prompt missing '$needle': $stdin"}
        }
        if($stdin.Contains('承認なしで')){throw "non-dangerous prompt mentions skipping approval"}
        if(@(Get-ChildItem -LiteralPath $env:TEMP -Filter "antigravity-allow-*" -Force -ErrorAction SilentlyContinue).Count-ne $tempBefore){throw "allow temp file leaked after run"}
        # dangerous
        $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $Repo -DangerouslySkipPermissions 2>&1
        if($LASTEXITCODE-ne 0){throw "dangerous run failed: $LASTEXITCODE`n$($o|Out-String)"}
        if((Get-Content $env:FAKE_ARGS -Encoding UTF8)-notcontains"--dangerously-skip-permissions"){throw "flag missing from agy argv"}
        $stdin=Get-Content $env:FAKE_STDIN -Raw -Encoding UTF8
        foreach($needle in @('実行許可の追記','シェルコマンドの実行が承認なしで許可されている','依存追加')){
            if(-not $stdin.Contains($needle)){throw "dangerous prompt missing '$needle'"}
        }
    } finally {
        Remove-Item Env:FAKE_SETTINGS_COPY -ErrorAction SilentlyContinue
        if($null -eq $oldAllowKey){Remove-Item Env:ANTIGRAVITY_ALLOW_DANGEROUS -ErrorAction SilentlyContinue}else{$env:ANTIGRAVITY_ALLOW_DANGEROUS=$oldAllowKey}
    }

    # --- Git execution guard: a change to .git/config or .git/hooks/* made by agy stops the helper with exit 6 and
    # [ANTIGRAVITY_GIT_CONFIG_CHANGED] before ANY git command runs. A git.cmd shim in front of PATH logs every git
    # call made once the trigger file holds the fake agy's marker text.
    Remove-Item Env:ANTIGRAVITY_ALLOW_DANGEROUS -ErrorAction SilentlyContinue
    $env:FAKE_MODE="success"
    $realGit=(Get-Command git.exe).Source
    $gshim=Join-Path $Root "gitshim"; New-Item -ItemType Directory -Path $gshim -Force|Out-Null
    $gitLog=Join-Path $Root "git_after_agy.log"
    [IO.File]::WriteAllText((Join-Path $gshim "git.cmd"),("@echo off`r`nif exist `"%GIT_SHIM_TRIGGER%`" findstr /c:`"%GIT_SHIM_PATTERN%`" `"%GIT_SHIM_TRIGGER%`" >nul 2>&1 && echo %* >> `"%GIT_LOG%`"`r`n`"$realGit`" %*`r`n"),(New-Object Text.ASCIIEncoding))
    function New-GuardRepo {
        $p=Join-Path $Root ("grepo"+[guid]::NewGuid().ToString("N").Substring(0,8)); New-Item -ItemType Directory -Path $p -Force|Out-Null
        & git -C $p init -q; & git -C $p config user.email test@example.invalid; & git -C $p config user.name Test
        Set-Content (Join-Path $p base.txt) base; & git -C $p add base.txt; & git -C $p commit -qm base
        return $p
    }
    function GuardRun([string]$GRepo,[string]$Target,[string[]]$Extra=@(),[hashtable]$Opt=@{}) {
        Remove-Item -LiteralPath $gitLog,$env:FAKE_ARGS -ErrorAction SilentlyContinue
        $savedPath=$env:PATH
        try {
            $marker=$Target; if($Opt.Marker){$marker=$Opt.Marker}
            $env:FAKE_WRITE_FILE=$(if([IO.Path]::IsPathRooted($marker)){$marker}else{Join-Path $GRepo $marker}); $env:GIT_SHIM_TRIGGER=$env:FAKE_WRITE_FILE; $env:GIT_SHIM_PATTERN=$(if($Opt.Pattern){$Opt.Pattern}else{"fake change"})
            if($Opt.Content){$env:FAKE_WRITE_CONTENT=$Opt.Content}
            if($Opt.Mkdir){$env:FAKE_MKDIR=Join-Path $GRepo $Opt.Mkdir}
            if($Opt.Rmdir){$env:FAKE_RMDIR=Join-Path $GRepo $Opt.Rmdir}
            if($Opt.Link){$env:FAKE_LINK=(Join-Path $GRepo $Opt.Link[0])+"|"+$Opt.Link[1]; if($Opt.LinkType){$env:FAKE_LINK_TYPE=$Opt.LinkType}} $env:GIT_LOG=$gitLog; $env:PATH="$gshim;$savedPath"
            $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $GRepo @Extra 2>&1
            $code=$LASTEXITCODE
        } finally {
            $env:PATH=$savedPath; Remove-Item Env:FAKE_WRITE_FILE,Env:GIT_SHIM_TRIGGER,Env:GIT_SHIM_PATTERN,Env:FAKE_WRITE_CONTENT,Env:FAKE_LINK,Env:FAKE_LINK_TYPE,Env:FAKE_MKDIR,Env:FAKE_RMDIR,Env:GIT_LOG -ErrorAction SilentlyContinue
        }
        return @{Code=$code; Text=($o|Out-String)}
    }
    function AssertGuardStop($r,[string]$What,[string]$Pattern) {
        if($r.Code-ne 6){throw "$What : expected exit 6, got $($r.Code)`n$($r.Text)"}
        if(-not (Test-Path -LiteralPath $env:FAKE_ARGS)){throw "$What : agy did not run"}
        if(($r.Text -replace '\s+','')-notmatch'\[ANTIGRAVITY_GIT_CONFIG_CHANGED\]'){throw "$What : sentinel missing`n$($r.Text)"}
        if(($r.Text -replace '\s+','')-notmatch $Pattern){throw "$What : changed file not reported ($Pattern)`n$($r.Text)"}
        if($r.Text-match'### git status'){throw "$What : verification ran"}
        if((Test-Path -LiteralPath $gitLog) -and (Get-Content -LiteralPath $gitLog -Raw).Trim()){throw "$What : git was run after agy: $(Get-Content -LiteralPath $gitLog -Raw)"}
    }
    $gr=New-GuardRepo
    AssertGuardStop (GuardRun $gr ".git\config" @() @{Content="[user]`n name = Y"; Pattern="name = Y"}) "config changed" 'gitguard:modified:.*\.git\\config'
    $gr=New-GuardRepo
    AssertGuardStop (GuardRun $gr ".git\hooks\post-checkout") "hook added" 'gitguard:added:.*post-checkout'
    $gr=New-GuardRepo; [IO.File]::WriteAllText((Join-Path $gr ".git\hooks\pre-commit"),"original`n")
    AssertGuardStop (GuardRun $gr ".git\hooks\pre-commit") "hook modified" 'gitguard:modified:.*pre-commit'
    # session continuation: same check each round; the session file is not updated and the lock is released
    $gr=New-GuardRepo; $gSession=Join-Path $Root "session_guard.json"
    Remove-Item $gSession,"$gSession.snapshot","$gSession.lock" -Force -ErrorAction SilentlyContinue
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $gr -Session $gSession 2>&1
    if($LASTEXITCODE-ne 0){throw "guard session round 1 failed`n$($o|Out-String)"}
    $r=GuardRun $gr ".git\hooks\post-commit" @("-Session",$gSession)
    AssertGuardStop $r "session round" 'gitguard:added:.*post-commit'
    if((Get-Content -LiteralPath $gSession -Raw)-notmatch'"round":\s*1\b'){throw "session file was updated"}
    if(Test-Path -LiteralPath "$gSession.lock"){throw "session lock left behind"}
    if($r.Text-match'ANTIGRAVITY_SESSION\] round'){throw "session update reported"}
    Remove-Item $gSession,"$gSession.snapshot" -Force -ErrorAction SilentlyContinue
    # --- links under .git/hooks are recorded as links (never followed), and a failure to record stops the helper
    $canLink=$true
    try { $probe=Join-Path $Root "lnk_probe"; New-Item -ItemType SymbolicLink -Path $probe -Target $Root -ErrorAction Stop|Out-Null; [IO.Directory]::Delete($probe) } catch { $canLink=$false; Write-Host "SKIP symbolic link guard tests: cannot create symbolic links here ($($_.Exception.Message))" }
    $marker=".git\guard_marker"
    if($canLink){
        $gr=New-GuardRepo
        AssertGuardStop (GuardRun $gr $marker @() @{Link=@(".git\hooks\post-merge",(Join-Path $gr "nowhere")); Marker=$marker}) "symlink hook added" 'gitguard:added:.*post-merge'
        $gr=New-GuardRepo; New-Item -ItemType SymbolicLink -Path (Join-Path $gr ".git\hooks\pre-push") -Target (Join-Path $gr "target_a")|Out-Null
        AssertGuardStop (GuardRun $gr $marker @() @{Link=@(".git\hooks\pre-push",(Join-Path $gr "target_b")); Marker=$marker}) "symlink retarget" 'gitguard:modified:.*pre-push'
        $gr=New-GuardRepo
        AssertGuardStop (GuardRun $gr $marker @() @{Link=@(".git\hooks\linkdir",$gr); Marker=$marker}) "directory symlink added" 'gitguard:added:.*linkdir'
        # unchanged links (a link to the repository itself must not be descended into) pass as before
        $gr=New-GuardRepo; New-Item -ItemType SymbolicLink -Path (Join-Path $gr ".git\hooks\linkdir") -Target $gr|Out-Null
        $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $gr 2>&1
        if($LASTEXITCODE-ne 0-or($o|Out-String)-match'ANTIGRAVITY_GIT_'){throw "unchanged links run failed: $LASTEXITCODE`n$($o|Out-String)"}
    }
    # junctions (reparse points that need no privilege) are links too: recorded by target, never descended into
    $gr=New-GuardRepo
    AssertGuardStop (GuardRun $gr $marker @() @{Link=@(".git\hooks\junc",$gr); LinkType="Junction"; Marker=$marker}) "junction added" 'gitguard:added:.*junc'
    $gr=New-GuardRepo; $jt=Join-Path $gr "jt_a"; New-Item -ItemType Directory -Path $jt|Out-Null
    New-Item -ItemType Junction -Path (Join-Path $gr ".git\hooks\junc") -Target $jt|Out-Null
    $jt2=Join-Path $gr "jt_b"; New-Item -ItemType Directory -Path $jt2|Out-Null
    AssertGuardStop (GuardRun $gr $marker @() @{Link=@(".git\hooks\junc",$jt2); LinkType="Junction"; Marker=$marker}) "junction retarget" 'gitguard:modified:.*junc'
    $gr=New-GuardRepo; New-Item -ItemType Junction -Path (Join-Path $gr ".git\hooks\junc") -Target $gr|Out-Null
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $gr 2>&1
    if($LASTEXITCODE-ne 0-or($o|Out-String)-match'ANTIGRAVITY_GIT_'){throw "unchanged junction run failed: $LASTEXITCODE`n$($o|Out-String)"}
    # --- the hooks directory itself: empty/created/deleted, and as a link (the link entry; what is behind it is
    # recorded too since issue #43, see the core.hooksPath block below)
    function Clear-GuardHooks($R) { [IO.Directory]::Delete((Join-Path $R ".git\hooks"), $true) }
    function AssertPlainRun($R,[string]$What) {
        $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $R 2>&1
        if($LASTEXITCODE-ne 0-or($o|Out-String)-match'ANTIGRAVITY_GIT_'){throw "$What : run failed: $LASTEXITCODE`n$($o|Out-String)"}
    }
    $gr=New-GuardRepo; Clear-GuardHooks $gr; New-Item -ItemType Directory -Path (Join-Path $gr ".git\hooks")|Out-Null
    AssertPlainRun $gr "empty hooks"
    $gr=New-GuardRepo; Clear-GuardHooks $gr
    AssertGuardStop (GuardRun $gr $marker @() @{Marker=$marker; Mkdir=".git\hooks"}) "hooks created" 'gitguard:added:.*\.git.hooks'
    $gr=New-GuardRepo; Clear-GuardHooks $gr; New-Item -ItemType Directory -Path (Join-Path $gr ".git\hooks")|Out-Null
    AssertGuardStop (GuardRun $gr $marker @() @{Marker=$marker; Rmdir=".git\hooks"}) "hooks deleted" 'gitguard:removed:.*\.git.hooks'
    $ha=Join-Path $Root "hooks_real_a"; $hb=Join-Path $Root "hooks_real_b"
    New-Item -ItemType Directory -Path $ha,$hb -Force|Out-Null; [IO.File]::WriteAllText((Join-Path $ha "pre-commit"),"x`n")
    $gr=New-GuardRepo; Clear-GuardHooks $gr; New-Item -ItemType Junction -Path (Join-Path $gr ".git\hooks") -Target $ha|Out-Null
    AssertPlainRun $gr "hooks junction to a directory"
    AssertGuardStop (GuardRun $gr $marker @() @{Link=@(".git\hooks",$hb); LinkType="Junction"; Marker=$marker}) "hooks junction retarget" 'gitguard:modified:.*\.git.hooks'
    if(-not (Test-Path -LiteralPath (Join-Path $ha "pre-commit"))){throw "the junction target was damaged"}
    if($canLink){
        $hfa=Join-Path $Root "hooks_file_a"; $hfb=Join-Path $Root "hooks_file_b"
        [IO.File]::WriteAllText($hfa,"a`n"); [IO.File]::WriteAllText($hfb,"b`n")
        $gr=New-GuardRepo; Clear-GuardHooks $gr; New-Item -ItemType SymbolicLink -Path (Join-Path $gr ".git\hooks") -Target $hfa|Out-Null
        AssertPlainRun $gr "hooks symlink to a file"
        AssertGuardStop (GuardRun $gr $marker @() @{Link=@(".git\hooks",$hfb); Marker=$marker}) "hooks file symlink retarget" 'gitguard:modified:.*\.git.hooks'
    } else { Write-Host "SKIP hooks -> file link test: cannot create symbolic links here" }
    # commondir replaced
    $gr=New-GuardRepo; [IO.File]::WriteAllText((Join-Path $gr ".git\commondir"),".`n")
    AssertGuardStop (GuardRun $gr ".git\commondir" @() @{Content="./"; Pattern="./"}) "commondir replaced" 'gitguard:modified:.*commondir'
    # .git/config and .git/config.worktree as symbolic links: the content behind the link is recorded too, so a change
    # made through the link is detected (a link's target string alone would not change). Links are made with
    # "cmd /c mklink" because New-Item -ItemType SymbolicLink needs administrator rights in Windows PowerShell 5.1,
    # while mklink also works with Developer Mode.
    function New-TestFileLink([string]$Link,[string]$Target) {
        $null=& cmd.exe /c mklink "`"$Link`"" "`"$Target`"" 2>&1
        return ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $Link) -and ((Get-Item -LiteralPath $Link -Force).Attributes -band [IO.FileAttributes]::ReparsePoint))
    }
    $probeReal=Join-Path $Root "probe_real.txt"; [IO.File]::WriteAllText($probeReal,"x")
    $probeLink=Join-Path $Root "probe_link.txt"; Remove-Item -LiteralPath $probeLink -Force -ErrorAction SilentlyContinue
    $canFileLink=New-TestFileLink $probeLink $probeReal
    if(-not $canFileLink){ Write-Host "SKIP config symbolic link guard tests: cannot create symbolic links here (mklink failed)" }
    else {
        $gr=New-GuardRepo; $cfgReal=Join-Path $Root ("cfg_real_"+[guid]::NewGuid().ToString("N")); Move-Item -LiteralPath (Join-Path $gr ".git\config") -Destination $cfgReal
        if(-not (New-TestFileLink (Join-Path $gr ".git\config") $cfgReal)){throw "could not create the .git/config link"}
        AssertPlainRun $gr "config symlink unchanged"
        AssertGuardStop (GuardRun $gr ".git\config" @() @{Content="[user]`n name = Y"; Pattern="name = Y"}) "config symlink content changed" 'gitguard:modified:.*\.git\\config\(linkcontent\)'
        if((Get-Content -LiteralPath $cfgReal -Raw)-notmatch'name = Y'){throw "the change did not go through the link"}
        $gr=New-GuardRepo; $cfgwtReal=Join-Path $Root ("cfgwt_real_"+[guid]::NewGuid().ToString("N")); [IO.File]::WriteAllText($cfgwtReal,"[user]`n name = X`n")
        if(-not (New-TestFileLink (Join-Path $gr ".git\config.worktree") $cfgwtReal)){throw "could not create the .git/config.worktree link"}
        AssertGuardStop (GuardRun $gr ".git\config.worktree" @() @{Content="[user]`n name = Y"; Pattern="name = Y"}) "config.worktree symlink content changed" 'gitguard:modified:.*config\.worktree\(linkcontent\)'
    }
    # failure to record BEFORE agy: a file that cannot be opened (config.worktree, exclusively locked) stops with exit 7, agy never starts
    $gr=New-GuardRepo; $lockedHook=Join-Path $gr ".git\config.worktree"; [IO.File]::WriteAllText($lockedHook,"original`n")
    $lock=[IO.File]::Open($lockedHook,[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
    try { $r=GuardRun $gr $marker } finally { $lock.Dispose() }
    if($r.Code-ne 7){throw "record failure: expected exit 7, got $($r.Code)`n$($r.Text)"}
    if(Test-Path -LiteralPath $env:FAKE_ARGS){throw "record failure: agy was started"}
    if(($r.Text -replace '\s+','')-notmatch'\[ANTIGRAVITY_GIT_GUARD_FAILED\]'){throw "record failure: sentinel missing`n$($r.Text)"}
    if((Test-Path -LiteralPath $gitLog) -and (Get-Content -LiteralPath $gitLog -Raw).Trim()){throw "record failure: git was run"}
    # failure to compare AFTER agy (agy leaves a commondir pointing nowhere): treated as a change, exit 6
    $gr=New-GuardRepo
    $r=GuardRun $gr ".git\commondir"
    AssertGuardStop $r "unverifiable after agy" 'unverifiable:'
    # --- include.path / includeIf.<condition>.path targets are recorded too (parsed without git, conditions never evaluated)
    $utf8=New-Object Text.UTF8Encoding($false)
    function Set-GuardGitFile($R,[string]$Name,[string[]]$Lines) { [IO.File]::WriteAllText((Join-Path $R (".git\"+$Name)),(($Lines -join "`n")+"`n"),$utf8) }
    function Add-GuardConfigLines($R,[string[]]$Lines) { [IO.File]::AppendAllText((Join-Path $R ".git\config"),(($Lines -join "`n")+"`n"),$utf8) }
    $newCfg=@{Content="[user]`n name = Y"; Pattern="name = Y"}
    $gr=New-GuardRepo; Set-GuardGitFile $gr "extra.cfg" @("[user]"," name = X"); Add-GuardConfigLines $gr @("[include]"," path = extra.cfg")
    AssertPlainRun $gr "include unchanged"
    $gr=New-GuardRepo; Set-GuardGitFile $gr "extra.cfg" @("[user]"," name = X"); Add-GuardConfigLines $gr @("[include]"," path = extra.cfg")
    AssertGuardStop (GuardRun $gr ".git\extra.cfg" @() $newCfg) "include target changed" 'gitguard:modified:.*extra\.cfg'
    $gr=New-GuardRepo; Set-GuardGitFile $gr "extra.cfg" @("[user]"," name = X"); Add-GuardConfigLines $gr @('[includeIf "gitdir:/nowhere/"]'," path = extra.cfg")
    AssertGuardStop (GuardRun $gr ".git\extra.cfg" @() $newCfg) "includeIf target changed" 'gitguard:modified:.*extra\.cfg'
    $gr=New-GuardRepo; Add-GuardConfigLines $gr @("[include]"," path = later.cfg")
    AssertPlainRun $gr "missing include target"
    AssertGuardStop (GuardRun $gr ".git\later.cfg" @() $newCfg) "missing include target created" 'gitguard:modified:.*later\.cfg'
    $gr=New-GuardRepo; Set-GuardGitFile $gr "extra.cfg" @("[include]"," path = deep.cfg"); Set-GuardGitFile $gr "deep.cfg" @("[user]"," name = X"); Add-GuardConfigLines $gr @("[include]"," path = extra.cfg")
    AssertPlainRun $gr "nested include"
    AssertGuardStop (GuardRun $gr ".git\deep.cfg" @() $newCfg) "nested include target changed" 'gitguard:modified:.*deep\.cfg'
    # record failures (the condition is false, so git never loads these files, but the guard follows them): exit 7, agy not started
    function AssertRecordFailure($r,[string]$What,[string]$Pattern) {
        if($r.Code-ne 7){throw "$What : expected exit 7, got $($r.Code)`n$($r.Text)"}
        if(Test-Path -LiteralPath $env:FAKE_ARGS){throw "$What : agy was started"}
        if(($r.Text -replace '\s+','')-notmatch '\[ANTIGRAVITY_GIT_GUARD_FAILED\]'){throw "$What : sentinel missing`n$($r.Text)"}
        if(($r.Text -replace '\s+','')-notmatch $Pattern){throw "$What : reason missing ($Pattern)`n$($r.Text)"}
        if((Test-Path -LiteralPath $gitLog) -and (Get-Content -LiteralPath $gitLog -Raw).Trim()){throw "$What : git was run after the failure"}
    }
    $gr=New-GuardRepo; Add-GuardConfigLines $gr @('[includeIf "gitdir:/nowhere/"]'," path = cyc.cfg"); Set-GuardGitFile $gr "cyc.cfg" @("[include]"," path = cyc.cfg")
    AssertRecordFailure (GuardRun $gr $marker) "include cycle" 'cycle'
    $gr=New-GuardRepo; Add-GuardConfigLines $gr @('[includeIf "gitdir:/nowhere/"]'," path = bad.cfg"); Set-GuardGitFile $gr "bad.cfg" @("[include"," path = x")
    AssertRecordFailure (GuardRun $gr $marker) "unparsable include target" 'cannotparse'
    $gr=New-GuardRepo; Add-GuardConfigLines $gr @('[includeIf "gitdir:/nowhere/"]'," path = %(prefix)/etc/x.cfg")
    AssertRecordFailure (GuardRun $gr $marker) "%(prefix) include" 'cannotresolve'
    # --- core.hooksPath (issue #43): hooks outside .git/hooks are recorded too, from every parsed config file
    # (no precedence evaluation); a link as a hooks directory is recorded as the link plus the tree behind it
    function New-GuardHooksRepo {
        $p=New-GuardRepo; $hd=Join-Path $p ".githooks"; New-Item -ItemType Directory -Path $hd|Out-Null
        [IO.File]::WriteAllText((Join-Path $hd "pre-commit"),"#!/bin/sh`nexit 0`n")
        & git -C $p add .githooks | Out-Null; & git -C $p commit -qm hooks | Out-Null; & git -C $p config core.hooksPath .githooks | Out-Null
        return $p
    }
    $gr=New-GuardHooksRepo
    AssertGuardStop (GuardRun $gr ".githooks\post-checkout") "hooksPath hook added" 'gitguard:added:.*\.githooks.post-checkout'
    $gr=New-GuardHooksRepo
    AssertGuardStop (GuardRun $gr ".githooks\pre-commit") "hooksPath hook modified" 'gitguard:modified:.*\.githooks.pre-commit'
    $gr=New-GuardHooksRepo
    AssertPlainRun $gr "untouched core.hooksPath"
    # a hooks directory that does not exist yet is recorded as missing: creating it (and a hook in it) is a change
    $gr=New-GuardRepo; & git -C $gr config core.hooksPath .nohooks
    AssertPlainRun $gr "core.hooksPath to a missing directory"
    AssertGuardStop (GuardRun $gr ".nohooks\post-checkout" @() @{Mkdir=".nohooks"}) "hooksPath dir created" 'gitguard:modified:.*\.nohooks'
    # absolute value outside the repository (written with forward slashes, as git users do)
    $absHooks=Join-Path $Root "abs_hooks"; New-Item -ItemType Directory -Path $absHooks -Force|Out-Null
    [IO.File]::WriteAllText((Join-Path $absHooks "pre-commit"),"a`n")
    $gr=New-GuardRepo; & git -C $gr config core.hooksPath ($absHooks -replace '\\','/')
    AssertPlainRun $gr "absolute core.hooksPath"
    AssertGuardStop (GuardRun $gr (Join-Path $absHooks "post-checkout") @() @{Marker=(Join-Path $absHooks "post-checkout")}) "absolute hooksPath hook added" 'gitguard:added:.*abs_hooks.post-checkout'
    # ~/ is resolved against HOME
    $homeDir=Join-Path $Root "home_dir"; New-Item -ItemType Directory -Path (Join-Path $homeDir "hk") -Force|Out-Null
    [IO.File]::WriteAllText((Join-Path $homeDir "hk\pre-commit"),"a`n")
    $gr=New-GuardRepo; & git -C $gr config core.hooksPath "~/hk"
    $oldHome=$env:HOME; $env:HOME=$homeDir
    try { $r=GuardRun $gr (Join-Path $homeDir "hk\pre-commit") @() @{Marker=(Join-Path $homeDir "hk\pre-commit")} } finally { if($null -eq $oldHome){Remove-Item Env:HOME -ErrorAction SilentlyContinue}else{$env:HOME=$oldHome} }
    AssertGuardStop $r "~/ core.hooksPath hook modified" 'gitguard:modified:.*home_dir.hk.pre-commit'
    # unresolvable values stop before agy is called (git itself accepts %(prefix)/, so preflight passes)
    $gr=New-GuardRepo; & git -C $gr config core.hooksPath '%(prefix)/nonexistent-hooks'
    AssertRecordFailure (GuardRun $gr $marker) "unresolvable core.hooksPath" 'cannotresolvecore\.hooksPath'
    # includeIf with a false condition: git never loads the file, the guard follows it anyway
    foreach($bad in @('%(prefix)/x','~someone/x','')){
        $gr=New-GuardRepo; Add-GuardConfigLines $gr @('[includeIf "gitdir:/nowhere/"]'," path = bad.cfg"); Set-GuardGitFile $gr "bad.cfg" @("[core]"," hooksPath = $bad")
        AssertRecordFailure (GuardRun $gr $marker) "bad core.hooksPath '$bad' in an include" 'cannotresolvecore\.hooksPath'
    }
    $gr=New-GuardRepo; Add-GuardConfigLines $gr @('[includeIf "gitdir:/nowhere/"]'," path = bad.cfg"); Set-GuardGitFile $gr "bad.cfg" @("[core]"," hooksPath")
    AssertRecordFailure (GuardRun $gr $marker) "valueless core.hooksPath" 'cannotparse'
    # only the plain [core] section counts
    $gr=New-GuardRepo; Add-GuardConfigLines $gr @('[core "sub"]'," hooksPath = %(prefix)/x")
    AssertPlainRun $gr "core.<sub>.hooksPath is ignored"
    # a core.hooksPath inside an included file is found too
    $gr=New-GuardRepo; $hd=Join-Path $gr ".githooks"; New-Item -ItemType Directory -Path $hd|Out-Null
    [IO.File]::WriteAllText((Join-Path $hd "pre-commit"),"#!/bin/sh`nexit 0`n"); [IO.File]::WriteAllText((Join-Path $gr "inc.cfg"),"[core]`n`thooksPath = .githooks`n")
    & git -C $gr add .githooks inc.cfg | Out-Null; & git -C $gr commit -qm hooks | Out-Null; & git -C $gr config --add include.path ../inc.cfg | Out-Null
    AssertGuardStop (GuardRun $gr ".githooks\pre-commit") "hooksPath through an include" 'gitguard:modified:.*\.githooks.pre-commit'
    # a hooks directory that is a link: a change behind the link is detected (junctions need no privilege)
    function New-GuardRealHooksRepo {
        $p=New-GuardRepo; $hd=Join-Path $p "realhooks"; New-Item -ItemType Directory -Path $hd|Out-Null
        [IO.File]::WriteAllText((Join-Path $hd "pre-commit"),"exit 0`n")
        & git -C $p add realhooks | Out-Null; & git -C $p commit -qm realhooks | Out-Null
        return $p
    }
    $gr=New-GuardRealHooksRepo; Clear-GuardHooks $gr; New-Item -ItemType Junction -Path (Join-Path $gr ".git\hooks") -Target (Join-Path $gr "realhooks")|Out-Null
    AssertPlainRun $gr "hooks junction with content"
    AssertGuardStop (GuardRun $gr "realhooks\pre-commit") "change behind the .git/hooks junction" 'gitguard:modified:.*\.git.hooks.pre-commit'
    $gr=New-GuardRealHooksRepo; Clear-GuardHooks $gr; New-Item -ItemType Junction -Path (Join-Path $gr ".git\hooks") -Target (Join-Path $gr "realhooks")|Out-Null
    AssertGuardStop (GuardRun $gr "realhooks\post-checkout") "hook added behind the .git/hooks junction" 'gitguard:added:.*\.git.hooks.post-checkout'
    $gr=New-GuardRealHooksRepo; New-Item -ItemType Junction -Path (Join-Path $gr ".git\hooklink") -Target (Join-Path $gr "realhooks")|Out-Null
    & git -C $gr config core.hooksPath .git/hooklink
    AssertPlainRun $gr "core.hooksPath junction with content"
    AssertGuardStop (GuardRun $gr "realhooks\pre-commit") "change behind a core.hooksPath junction" 'gitguard:modified:.*\.git.hooklink.pre-commit'
    if($canLink){
        $gr=New-GuardRealHooksRepo; Clear-GuardHooks $gr; New-Item -ItemType SymbolicLink -Path (Join-Path $gr ".git\hooks") -Target (Join-Path $gr "realhooks")|Out-Null
        AssertGuardStop (GuardRun $gr "realhooks\pre-commit") "change behind the .git/hooks symbolic link" 'gitguard:modified:.*\.git.hooks.pre-commit'
    } else { Write-Host "SKIP hooks directory symbolic link content test: cannot create symbolic links here" }
    # a single hook that is a link to a file: a change of the file behind it is detected
    if($canFileLink){
        $gr=New-GuardRealHooksRepo
        if(-not (New-TestFileLink (Join-Path $gr ".git\hooks\pre-commit") (Join-Path $gr "realhooks\pre-commit"))){throw "could not create the hook link"}
        AssertPlainRun $gr "hook link with content"
        AssertGuardStop (GuardRun $gr "realhooks\pre-commit") "change behind a hook link" 'gitguard:modified:.*\.git.hooks.pre-commit'
    } else { Write-Host "SKIP hook link content test: cannot create symbolic links here (mklink failed)" }
    # nothing changed: the normal path (exit 0, verification output) is unchanged
    $gr=New-GuardRepo
    $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $gr 2>&1
    if($LASTEXITCODE-ne 0-or($o|Out-String)-match'ANTIGRAVITY_GIT_CONFIG_CHANGED'){throw "unchanged run failed: $LASTEXITCODE`n$($o|Out-String)"}


    # --- issue #46: session hardening ---------------------------------------------------------------------------------
    # Checks around the run (snapshot / session file fingerprints), the snapshot checksum between rounds, -CloseSession,
    # the lock, Write-Session, the status options. Every case uses a fresh repository and a fresh session path.
    $s46n=0
    $env:FAKE_MODE="success"
    Remove-Item Env:FAKE_WRITE_FILE,Env:FAKE_WRITE_CONTENT,Env:FAKE_LINK,Env:FAKE_MKDIR,Env:FAKE_RMDIR -ErrorAction SilentlyContinue
    function S46-Pass([string]$Name) { $script:s46n++; Write-Host "PASS: $Name" }
    function S46-Flat([string]$T) { return ($T -replace '\s+','') }
    function S46-Has([string]$Text,[string]$Needle,[string]$What) { if(-not (S46-Flat $Text).Contains((S46-Flat $Needle))){ throw "$What : missing '$Needle'`n$Text" } }
    function S46-Absent([string]$Text,[string]$Needle,[string]$What) { if((S46-Flat $Text).Contains((S46-Flat $Needle))){ throw "$What : unexpected '$Needle'`n$Text" } }
    function S46-Exit($R,[int]$Code,[string]$What) { if($R.Code -ne $Code){ throw "$What : expected exit $Code, got $($R.Code)`n$($R.Text)" } }
    function S46-Case { return @{ Repo=(New-GuardRepo); Sess=(Join-Path $Root ("s46_"+[guid]::NewGuid().ToString("N").Substring(0,8)+".json")) } }
    function S46-Run([string]$R,[string[]]$Extra=@(),[hashtable]$EnvSet=@{}) {
        $saved=@{}
        foreach($k in $EnvSet.Keys){ $saved[$k]=[Environment]::GetEnvironmentVariable($k); [Environment]::SetEnvironmentVariable($k,[string]$EnvSet[$k]) }
        Remove-Item -LiteralPath $env:FAKE_ARGS -Force -ErrorAction SilentlyContinue
        try {
            $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -SpecFile $Spec -Repo $R @Extra 2>&1
            $code=$LASTEXITCODE
        } finally { foreach($k in $saved.Keys){ [Environment]::SetEnvironmentVariable($k,$saved[$k]) } }
        return @{ Code=$code; Text=($o|Out-String); AgyRan=(Test-Path -LiteralPath $env:FAKE_ARGS) }
    }
    function S46-Round($C,[hashtable]$EnvSet=@{},[string[]]$Extra=@()) { return (S46-Run $C.Repo (@("-Session",$C.Sess)+$Extra) $EnvSet) }
    function S46-Close($C,[string]$R="") {
        if(-not $R){ $R=$C.Repo }
        Remove-Item -LiteralPath $env:FAKE_ARGS -Force -ErrorAction SilentlyContinue
        $o=& powershell -NoProfile -ExecutionPolicy Bypass -File $Script -Repo $R -Session $C.Sess -CloseSession 2>&1
        return @{ Code=$LASTEXITCODE; Text=($o|Out-String); AgyRan=(Test-Path -LiteralPath $env:FAKE_ARGS) }
    }
    function S46-NoLock($C,[string]$What) { if(Test-Path -LiteralPath "$($C.Sess).lock"){ throw "$What : the session lock was left behind" } }
    function S46-NoStrays($C,[string]$What) {
        foreach($f in @(Get-ChildItem -LiteralPath $Root -Force -Filter ((Split-Path -Leaf $C.Sess)+".*"))){
            # (a Windows wildcard "name.*" also matches "name" itself)
            if(@($C.Sess,"$($C.Sess).snapshot","$($C.Sess).lock") -notcontains $f.FullName){ throw "$What : stray file $($f.FullName)" }
        }
    }
    # what a failed run must not change: the session file and the sidecar (a directory or a missing file count as states too)
    function S46-State($C) {
        $t=[IO.File]::ReadAllText($C.Sess); $sc="$($C.Sess).snapshot"
        if([IO.File]::Exists($sc)){ $t+="`n#sidecar:"+[IO.File]::ReadAllText($sc) } elseif([IO.Directory]::Exists($sc)){ $t+="`n#sidecar:<dir>" } else { $t+="`n#sidecar:<missing>" }
        return $t
    }
    function S46-Mutate($C,[scriptblock]$Fn) {
        $obj=Get-Content -LiteralPath $C.Sess -Raw -Encoding UTF8 | ConvertFrom-Json
        & $Fn $obj
        [IO.File]::WriteAllText($C.Sess,($obj|ConvertTo-Json -Depth 8),(New-Object Text.UTF8Encoding($false)))
    }
    function S46-Json($C) { return (Get-Content -LiteralPath $C.Sess -Raw -Encoding UTF8 | ConvertFrom-Json) }

    # 1. the check before the verification (plain runs and sessions)
    $tdir=Join-Path $Root "s46plain"; New-Item -ItemType Directory -Path $tdir -Force|Out-Null
    $c=S46-Case
    $r=S46-Run $c.Repo @() @{TEMP=$tdir; FAKE_WRITE_FILE=(Join-Path $c.Repo "new.txt")}
    S46-Exit $r 0 "plain default run"
    S46-Has $r.Text "### git status" "plain default run"; S46-Absent $r.Text "snapshot changed" "plain default run"; S46-Absent $r.Text "ANTIGRAVITY_SESSION" "plain default run"
    if(-not (Test-Path -LiteralPath (Join-Path $c.Repo "new.txt"))){ throw "plain default run: agy did not run" }
    if(@(Get-ChildItem -LiteralPath $tdir -Force).Count){ throw "plain default run: temporary files left behind: $((Get-ChildItem -LiteralPath $tdir -Force).Name -join ',')" }
    S46-Pass "plain run: the default path is unchanged and leaves no temporary file"

    $c=S46-Case
    $r=S46-Run $c.Repo @() @{TEMP=$tdir; FAKE_CLOBBER_DIR=$tdir; FAKE_CLOBBER_FILTER="antigravity-verify-*.json"}
    S46-Exit $r 1 "plain snapshot changed"
    S46-Has $r.Text "[ANTIGRAVITY_VERIFY_ERROR] The snapshot changed during the run; verification was not performed." "plain snapshot changed"
    S46-Absent $r.Text "### git status" "plain snapshot changed"
    if(@(Get-ChildItem -LiteralPath $tdir -Force).Count){ throw "plain snapshot changed: temporary files left behind" }
    S46-Pass "plain run: a snapshot rewritten during the run is not used (exit 1, no check)"

    $c=S46-Case
    $r=S46-Round $c @{FAKE_WRITE_FILE="$($c.Sess).snapshot"}
    S46-Exit $r 4 "snapshot changed, new session"
    S46-Has $r.Text "[ANTIGRAVITY_VERIFY_ERROR] The snapshot changed during the run" "snapshot changed, new session"
    S46-Has $r.Text "Could not update session file" "snapshot changed, new session"; S46-Has $r.Text "the snapshot changed during the run" "snapshot changed, new session"
    S46-Absent $r.Text "### git status" "snapshot changed, new session"; S46-Absent $r.Text "ANTIGRAVITY_SESSION] round=" "snapshot changed, new session"
    $j=S46-Json $c
    if($j.round -ne 1 -or @($j.owned).Count){ throw "snapshot changed, new session: the session was updated: $($j|ConvertTo-Json)" }
    S46-NoLock $c "snapshot changed, new session"; S46-NoStrays $c "snapshot changed, new session"
    S46-Pass "session round 1: a snapshot rewritten during the run (exit 4, no check, session not updated)"

    $c=S46-Case
    $r=S46-Round $c; S46-Exit $r 0 "snapshot changed, continuation: round 1"
    $before=S46-State $c
    $r=S46-Round $c @{FAKE_WRITE_FILE="$($c.Sess).snapshot"; FAKE_WRITE_CONTENT="changed"}
    S46-Exit $r 4 "snapshot changed, continuation"
    S46-Has $r.Text "the snapshot changed during the run" "snapshot changed, continuation"; S46-Absent $r.Text "ANTIGRAVITY_SESSION] round=" "snapshot changed, continuation"; S46-Absent $r.Text "### git status" "snapshot changed, continuation"
    if([IO.File]::ReadAllText($c.Sess) -cne $before.Substring(0,$before.IndexOf("`n#sidecar:"))){ throw "snapshot changed, continuation: the session file was written" }
    S46-NoLock $c "snapshot changed, continuation"
    S46-Pass "session continuation: a snapshot rewritten during the run (exit 4, session not updated)"

    $c=S46-Case
    $r=S46-Round $c; S46-Exit $r 0 "session file changed: round 1"
    $r=S46-Round $c @{FAKE_WRITE_FILE=$c.Sess}
    S46-Exit $r 4 "session file changed"
    S46-Has $r.Text "### git status" "session file changed (the check still runs)"
    S46-Has $r.Text "Could not update session file" "session file changed"; S46-Has $r.Text "the session file changed during the run" "session file changed"
    S46-Absent $r.Text "ANTIGRAVITY_SESSION] round=" "session file changed"
    if([IO.File]::ReadAllText($c.Sess) -cne "fake change"){ throw "session file changed: the file agy wrote was written over" }
    S46-NoLock $c "session file changed"; S46-NoStrays $c "session file changed"
    S46-Pass "session: a session file rewritten during the run is not written over (check runs, exit 4)"

    $c=S46-Case
    $r=S46-Round $c; S46-Exit $r 0 "session file replaced by a directory: round 1"
    $r=S46-Round $c @{FAKE_DIRREP=$c.Sess}
    S46-Exit $r 4 "session file replaced by a directory"
    S46-Absent $r.Text "ANTIGRAVITY_SESSION] round=" "session file replaced by a directory"
    if(-not [IO.Directory]::Exists($c.Sess) -or @(Get-ChildItem -LiteralPath $c.Sess -Force).Count){ throw "session file replaced by a directory: something was put into it" }
    S46-NoLock $c "session file replaced by a directory"; S46-NoStrays $c "session file replaced by a directory"
    S46-Pass "session: a session file replaced by a directory is left alone (exit 4)"

    # 2. the lock: removed only when it still holds exactly what this run wrote
    $c=S46-Case
    $r=S46-Round $c; S46-Exit $r 0 "lock removed normally"; S46-Absent $r.Text "session lock" "lock removed normally"; S46-NoLock $c "lock removed normally"
    S46-Pass "lock: removed after a normal run"
    $c=S46-Case
    $r=S46-Round $c @{FAKE_WRITE_FILE="$($c.Sess).lock"}
    S46-Exit $r 0 "lock replaced"; S46-Has $r.Text "session lock was changed" "lock replaced"
    if(-not (Test-Path -LiteralPath "$($c.Sess).lock") -or [IO.File]::ReadAllText("$($c.Sess).lock") -cne "fake change"){ throw "lock replaced: the lock of somebody else was removed or changed" }
    S46-Pass "lock: a lock replaced during the run is left in place with a warning"
    $c=S46-Case
    $r=S46-Round $c @{FAKE_APPEND_FILE="$($c.Sess).lock"}
    S46-Exit $r 0 "lock extra content"; S46-Has $r.Text "session lock was changed" "lock extra content"
    if(-not (Test-Path -LiteralPath "$($c.Sess).lock") -or @([IO.File]::ReadAllLines("$($c.Sess).lock")).Count -ne 2){ throw "lock extra content: the changed lock was removed" }
    S46-Pass "lock: a lock with extra content is left in place"
    $c=S46-Case
    $r=S46-Round $c; S46-Exit $r 0 "lock blocks close: round 1"
    [IO.File]::WriteAllText("$($c.Sess).lock","pid=1 time=t token=zzz`n")
    $r=S46-Close $c
    S46-Exit $r 1 "lock blocks close"; S46-Has $r.Text "locked" "lock blocks close"; S46-Has $r.Text "token=zzz" "lock blocks close"
    if(-not (Test-Path -LiteralPath $c.Sess) -or -not (Test-Path -LiteralPath "$($c.Sess).snapshot")){ throw "lock blocks close: files were removed" }
    if([IO.File]::ReadAllText("$($c.Sess).lock") -cne "pid=1 time=t token=zzz`n"){ throw "lock blocks close: the lock was changed" }
    S46-Pass "lock: a lock of another run blocks -CloseSession and is kept"

    # 3. snapshot_sha256: recorded in round 1, kept by every round
    $c=S46-Case
    $r=S46-Round $c; S46-Exit $r 0 "sha recorded"
    $want=(Get-FileHash -LiteralPath "$($c.Sess).snapshot" -Algorithm SHA256).Hash.ToLowerInvariant()
    $j=S46-Json $c
    if($j.snapshot_sha256 -cne $want -or $j.version -ne 1){ throw "sha recorded: $($j|ConvertTo-Json)" }
    $r=S46-Round $c @{FAKE_WRITE_FILE=(Join-Path $c.Repo "second.txt")}; S46-Exit $r 0 "sha recorded: round 2"
    $j=S46-Json $c
    if($j.snapshot_sha256 -cne $want -or $j.round -ne 2){ throw "sha kept: $($j|ConvertTo-Json)" }
    S46-Pass "session: snapshot_sha256 is recorded in round 1 and kept by round 2 (version stays 1)"

    # 4. a continuation and -CloseSession refuse an invalid session / a sidecar that is not the recorded one
    $mut=[ordered]@{
        "no snapshot_sha256"=@("no snapshot_sha256 field",{param($C) S46-Mutate $C {param($o) [void]$o.PSObject.Properties.Remove("snapshot_sha256")}})
        "malformed snapshot_sha256"=@("not a sha256 value",{param($C) S46-Mutate $C {param($o) $o.snapshot_sha256="XYZ"}})
        "upper-case snapshot_sha256"=@("not a sha256 value",{param($C) S46-Mutate $C {param($o) $o.snapshot_sha256=("A"*64)}})
        "numeric snapshot_sha256"=@("not a sha256 value",{param($C) S46-Mutate $C {param($o) $o.snapshot_sha256=12345}})
        "sidecar replaced by another file"=@("does not match the checksum",{param($C) [IO.File]::WriteAllText("$($C.Sess).snapshot","another regular file`n")})
        "sidecar replaced by a directory"=@("not a regular file",{param($C) Remove-Item -LiteralPath "$($C.Sess).snapshot" -Force; New-Item -ItemType Directory -Path "$($C.Sess).snapshot"|Out-Null})
        "owned entry with a traversal"=@("Session file is invalid",{param($C) S46-Mutate $C {param($o) $o.owned=@("../x")}})
    }
    foreach($name in $mut.Keys){
        foreach($mode in @("continue","close")){
            $c=S46-Case
            $r=S46-Round $c; S46-Exit $r 0 "$name ($mode): round 1"
            & $mut[$name][1] $c
            $before=S46-State $c
            if($mode -eq "close"){ $r=S46-Close $c } else { $r=S46-Round $c }
            S46-Exit $r 1 "$name ($mode)"; S46-Has $r.Text $mut[$name][0] "$name ($mode)"
            if($r.AgyRan){ throw "$name ($mode): agy was started" }
            S46-Absent $r.Text "closed path=" "$name ($mode)"
            if((S46-State $c) -cne $before){ throw "$name ($mode): a file was changed or removed" }
            S46-NoLock $c "$name ($mode)"
            if($name -eq "no snapshot_sha256"){ S46-Has $r.Text "older version" "$name ($mode)"; S46-Has $r.Text "by hand" "$name ($mode)" }
            if($name -eq "sidecar replaced by another file" -and $mode -eq "close"){ S46-Has $r.Text "by hand" "$name ($mode)" }
            S46-Pass "$mode refuses: $name"
        }
    }
    $c=S46-Case
    $r=S46-Round $c; S46-Exit $r 0 "sidecar missing: round 1"
    Remove-Item -LiteralPath "$($c.Sess).snapshot" -Force
    $r=S46-Round $c; S46-Exit $r 1 "sidecar missing, continuation"; S46-Has $r.Text "Session snapshot not found" "sidecar missing, continuation"
    if($r.AgyRan){ throw "sidecar missing: agy was started" }
    S46-Pass "continue refuses: sidecar missing"

    # 5. -CloseSession
    $c=S46-Case
    $r=S46-Round $c; S46-Exit $r 0 "close ok: round 1"
    $r=S46-Round $c @{FAKE_WRITE_FILE=(Join-Path $c.Repo "second.txt")}; S46-Exit $r 0 "close ok: round 2"
    $r=S46-Close $c
    S46-Exit $r 0 "close ok"; S46-Has $r.Text "[ANTIGRAVITY_SESSION] closed path=$($c.Sess)" "close ok"
    if((Test-Path -LiteralPath $c.Sess) -or (Test-Path -LiteralPath "$($c.Sess).snapshot")){ throw "close ok: files still there" }
    S46-NoLock $c "close ok"
    S46-Pass "close: removes the sidecar and the session file when the sidecar matches"
    $c=S46-Case
    $r=S46-Round $c; S46-Exit $r 0 "close, sidecar missing: round 1"
    Remove-Item -LiteralPath "$($c.Sess).snapshot" -Force
    $r=S46-Close $c
    S46-Exit $r 0 "close, sidecar missing"; S46-Has $r.Text "already missing" "close, sidecar missing"; S46-Has $r.Text "[ANTIGRAVITY_SESSION] closed" "close, sidecar missing"
    if((Test-Path -LiteralPath $c.Sess) -or (Test-Path -LiteralPath "$($c.Sess).snapshot")){ throw "close, sidecar missing: files still there" }
    S46-Pass "close: a missing sidecar is reported and the session is closed"
    $c=S46-Case
    [IO.File]::WriteAllText($c.Sess,"hello`n"); [IO.File]::WriteAllText("$($c.Sess).snapshot","snap`n")
    $r=S46-Close $c
    S46-Exit $r 1 "close, not a session"; S46-Has $r.Text "Session file is invalid" "close, not a session"
    if([IO.File]::ReadAllText($c.Sess) -cne "hello`n" -or [IO.File]::ReadAllText("$($c.Sess).snapshot") -cne "snap`n"){ throw "close, not a session: files were removed" }
    S46-NoLock $c "close, not a session"
    S46-Pass "close: a file that is not a session is never removed"
    $c=S46-Case
    $r=S46-Round $c; S46-Exit $r 0 "close, unknown field: round 1"
    S46-Mutate $c {param($o) $o|Add-Member -NotePropertyName foo -NotePropertyValue bar}
    $r=S46-Close $c
    S46-Exit $r 1 "close, unknown field"; S46-Has $r.Text "unknown field" "close, unknown field"
    if(-not (Test-Path -LiteralPath $c.Sess) -or -not (Test-Path -LiteralPath "$($c.Sess).snapshot")){ throw "close, unknown field: files were removed" }
    S46-Pass "close: a session with an unknown field is not removed"
    $c=S46-Case; $c2=S46-Case
    $r=S46-Round $c; S46-Exit $r 0 "close, other repository: round 1"
    $r=S46-Close $c $c2.Repo
    S46-Exit $r 1 "close, other repository"; S46-Has $r.Text "different repository" "close, other repository"
    if(-not (Test-Path -LiteralPath $c.Sess) -or -not (Test-Path -LiteralPath "$($c.Sess).snapshot")){ throw "close, other repository: files were removed" }
    S46-Pass "close: a session of another repository is not removed"
    if($canFileLink){
        # the session path is a link to a valid session file kept elsewhere: neither close nor a continuation uses it
        foreach($mode in @("continue","close")){
            $c=S46-Case
            $r=S46-Round $c; S46-Exit $r 0 "session file is a link ($mode): round 1"
            $moved="$($c.Sess).moved"; Move-Item -LiteralPath $c.Sess -Destination $moved
            if(-not (New-TestFileLink $c.Sess $moved)){ throw "could not create the session link" }
            $movedBefore=[IO.File]::ReadAllText($moved); $snapBefore=[IO.File]::ReadAllText("$($c.Sess).snapshot")
            if($mode -eq "close"){ $r=S46-Close $c } else { $r=S46-Round $c }
            S46-Exit $r 1 "session file is a link ($mode)"; S46-Has $r.Text "Session file must not be a link" "session file is a link ($mode)"
            if($r.AgyRan){ throw "session file is a link ($mode): agy was started" }
            if(-not ((Get-Item -LiteralPath $c.Sess -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)){ throw "session file is a link ($mode): the link was removed" }
            if([IO.File]::ReadAllText($moved) -cne $movedBefore -or [IO.File]::ReadAllText("$($c.Sess).snapshot") -cne $snapBefore){ throw "session file is a link ($mode): a file was changed or removed" }
            S46-NoLock $c "session file is a link ($mode)"
            Remove-Item -LiteralPath $c.Sess -Force
            S46-Pass "$mode refuses: the session file is a link"
        }
    } else { Write-Host "SKIP: session file link test: cannot create symbolic links here" }

    # 6. git status options: --ignore-submodules=none, --untracked-files=all, exact (case-sensitive) owned paths
    function S46-AddSubmodule($R) {
        $src=Join-Path $Root ("s46subsrc"+[guid]::NewGuid().ToString("N").Substring(0,6)); New-Item -ItemType Directory -Path $src|Out-Null
        & git -C $src init -q
        & git -C $src config user.email test@example.com; & git -C $src config user.name Test; & git -C $src config core.autocrlf false
        [IO.File]::WriteAllText((Join-Path $src "f.txt"),"one`n")
        & git -C $src add f.txt; & git -C $src commit -qm one
        & git -C $R -c protocol.file.allow=always submodule add -q $src sub 2>$null | Out-Null
        if($LASTEXITCODE -ne 0){ return $false }
        & git -C $R commit -qm sub 2>$null | Out-Null
        if($LASTEXITCODE -ne 0){ return $false }
        & git -C $R config diff.ignoreSubmodules all
        return $true
    }
    function S46-DirtySubmodule($R) {
        [IO.File]::AppendAllText((Join-Path $R "sub\f.txt"),"two`n")
        $hidden=@(& git -C $R status --porcelain -- sub); $shown=@(& git -C $R status --porcelain --ignore-submodules=none -- sub)
        return ($hidden.Count -eq 0 -and $shown.Count -gt 0)
    }
    $c=S46-Case
    if(-not (S46-AddSubmodule $c.Repo) -or -not (S46-DirtySubmodule $c.Repo)){ Write-Host "SKIP: cannot build the submodule test repository (plain run)" }
    else {
        $r=S46-Run $c.Repo
        S46-Exit $r 1 "dirty submodule, plain run"; S46-Has $r.Text "not clean" "dirty submodule, plain run"
        if($r.AgyRan){ throw "dirty submodule, plain run: agy was started" }
        $r=S46-Round $c
        S46-Exit $r 1 "dirty submodule, new session"; S46-Has $r.Text "not clean" "dirty submodule, new session"
        if($r.AgyRan -or (Test-Path -LiteralPath $c.Sess)){ throw "dirty submodule, new session: agy was started or a session was created" }
        S46-Pass "a dirty submodule hidden by diff.ignoreSubmodules stops a plain run and a new session"
    }
    $c=S46-Case
    if(-not (S46-AddSubmodule $c.Repo)){ Write-Host "SKIP: cannot build the submodule test repository (session)" }
    else {
        $r=S46-Round $c; S46-Exit $r 0 "dirty submodule outside the session: round 1"
        if(-not (S46-DirtySubmodule $c.Repo)){ Write-Host "SKIP: the submodule change is not hidden by the default status" }
        else {
            $r=S46-Round $c
            S46-Exit $r 1 "dirty submodule outside the session"; S46-Has $r.Text "outside this delegation session: sub" "dirty submodule outside the session"
            if($r.AgyRan){ throw "dirty submodule outside the session: agy was started" }
            S46-NoLock $c "dirty submodule outside the session"
            S46-Pass "a dirty submodule hidden by diff.ignoreSubmodules is outside the session"
        }
    }
    $c=S46-Case
    & git -C $c.Repo config status.showUntrackedFiles no
    [IO.File]::WriteAllText((Join-Path $c.Repo "untracked.txt"),"x`n")
    if(@(& git -C $c.Repo status --porcelain).Count){ Write-Host "SKIP: showUntrackedFiles=no does not hide the file here" }
    else {
        $r=S46-Run $c.Repo; S46-Exit $r 1 "untracked hidden, plain run"; S46-Has $r.Text "not clean" "untracked hidden, plain run"
        $r=S46-Round $c; S46-Exit $r 1 "untracked hidden, new session"; S46-Has $r.Text "not clean" "untracked hidden, new session"
        if($r.AgyRan -or (Test-Path -LiteralPath $c.Sess)){ throw "untracked hidden, new session: agy was started or a session was created" }
        S46-Pass "status.showUntrackedFiles=no does not hide an untracked file from the clean-tree check"
    }
    $c=S46-Case
    $r=S46-Round $c @{FAKE_WRITE_FILE=(Join-Path $c.Repo "Case.txt")}; S46-Exit $r 0 "owned paths are exact: round 1"
    Move-Item -LiteralPath (Join-Path $c.Repo "Case.txt") -Destination (Join-Path $c.Repo "case_tmp.txt")
    Move-Item -LiteralPath (Join-Path $c.Repo "case_tmp.txt") -Destination (Join-Path $c.Repo "case.txt")
    $names=@(Get-ChildItem -LiteralPath $c.Repo -Force -Filter "case.txt").Name
    if($names -cne "case.txt"){ Write-Host "SKIP: the file system did not keep the new case of the name ($names)" }
    else {
        $r=S46-Round $c
        S46-Exit $r 1 "owned paths are exact"; S46-Has $r.Text "outside this delegation session" "owned paths are exact"; S46-Has $r.Text "case.txt" "owned paths are exact"
        if($r.AgyRan){ throw "owned paths are exact: agy was started" }
        S46-Pass "owned paths are compared exactly (Case.txt does not cover case.txt)"
    }

    # 7. Write-Session on its own (the function definitions are read from the script)
    $ast=[Management.Automation.Language.Parser]::ParseFile($Script,[ref]$null,[ref]$null)
    $defs=@($ast.FindAll({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and (@("Test-ReparsePoint","Write-Session") -contains $n.Name)},$true))
    if($defs.Count -ne 2){ throw "Write-Session unit tests: functions not found" }
    Invoke-Expression (($defs|ForEach-Object{$_.Extent.Text}) -join "`n")
    $sha="a"*64
    $d=Join-Path $Root "s46sw"; Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue; New-Item -ItemType Directory -Path $d|Out-Null
    $dest=Join-Path $d "dest"; [IO.File]::WriteAllText($dest,"")
    Write-Session $dest (Join-Path $d "dest.snapshot") $sha 3 @("a.txt","b c.txt")
    $t=Get-Content -LiteralPath $dest -Raw -Encoding UTF8 | ConvertFrom-Json
    if($t.round -ne 3 -or $t.snapshot_sha256 -cne $sha -or @($t.owned).Count -ne 2 -or $t.version -ne 1){ throw "Write-Session ok: $($t|ConvertTo-Json)" }
    if(@(Get-ChildItem -LiteralPath $d -Force).Count -ne 1){ throw "Write-Session ok: stray files: $((Get-ChildItem -LiteralPath $d -Force).Name -join ',')" }
    Write-Session $dest (Join-Path $d "dest.snapshot") $sha 4 @()
    if((Get-Content -LiteralPath $dest -Raw -Encoding UTF8 | ConvertFrom-Json).round -ne 4 -or @(Get-ChildItem -LiteralPath $d -Force).Count -ne 1){ throw "Write-Session replaces an existing file" }
    $threw=$false; try { Write-Session $dest (Join-Path $d "dest.snapshot") "XYZ" 5 @() } catch { $threw=$true }
    if(-not $threw -or (Get-Content -LiteralPath $dest -Raw -Encoding UTF8 | ConvertFrom-Json).round -ne 4){ throw "Write-Session: a bad checksum must fail and leave the file alone" }
    S46-Pass "Write-Session: writes through a temporary file, replaces the file, refuses a bad checksum"
    $dd=Join-Path $d "destdir"; New-Item -ItemType Directory -Path $dd|Out-Null
    $threw=$false; try { Write-Session $dd (Join-Path $d "dest.snapshot") $sha 1 @("a.txt") } catch { $threw=$true }
    if(-not $threw -or -not [IO.Directory]::Exists($dd) -or @(Get-ChildItem -LiteralPath $dd -Force).Count -or @(Get-ChildItem -LiteralPath $d -Force).Count -ne 2){ throw "Write-Session: a directory as destination must fail and stay empty" }
    $threw=$false; try { Write-Session (Join-Path $d "absent") (Join-Path $d "dest.snapshot") $sha 1 @() } catch { $threw=$true }
    if(-not $threw -or (Test-Path -LiteralPath (Join-Path $d "absent"))){ throw "Write-Session: a missing destination must fail" }
    S46-Pass "Write-Session: a directory or a missing file as destination fails and leaves nothing behind"
    if($canFileLink){
        $real=Join-Path $d "real.txt"; [IO.File]::WriteAllText($real,"target`n")
        $lnk=Join-Path $d "lnk.txt"
        if(-not (New-TestFileLink $lnk $real)){ throw "could not create the test link" }
        $threw=$false; try { Write-Session $lnk (Join-Path $d "dest.snapshot") $sha 1 @() } catch { $threw=$true }
        if(-not $threw -or [IO.File]::ReadAllText($real) -cne "target`n" -or @(Get-ChildItem -LiteralPath $d -Force | Where-Object { $_.Name -like "lnk.txt.*" }).Count){ throw "Write-Session: a link as destination must fail and the target stay as it is" }
        S46-Pass "Write-Session: a link as destination fails and the target is untouched"
    } else { Write-Host "SKIP: Write-Session link test: cannot create symbolic links here" }

    # 8. git status failing after agy ran is a session update failure (exit 4), not exit 1.
    # The fake agy overwrites the index with text that is not an index, so every later "git status" fails.
    $c=S46-Case
    $r=S46-Round $c @{FAKE_WRITE_FILE=(Join-Path $c.Repo ".git\index"); FAKE_WRITE_CONTENT="not an index"}
    & git -C $c.Repo status --porcelain 2>$null | Out-Null
    if($LASTEXITCODE -eq 0){ throw "post-run status failure: the test could not make git status fail" }
    S46-Exit $r 4 "post-run status failure"
    S46-Has $r.Text "Could not update session file" "post-run status failure"; S46-Has $r.Text "Could not read Git status" "post-run status failure"
    S46-Absent $r.Text "ANTIGRAVITY_SESSION] round=" "post-run status failure"
    if(-not $r.AgyRan -or (S46-Json $c).round -ne 1){ throw "post-run status failure: agy did not run or the session was updated" }
    S46-NoLock $c "post-run status failure"; S46-NoStrays $c "post-run status failure"
    S46-Pass "session: git status failing after the run is a session update failure (exit 4)"
    Write-Host "issue #46 cases: $s46n passed"

    Write-Host "test-implement.ps1: OK"
} finally {$env:PATH=$oldPath;Remove-Item Env:ANTIGRAVITY_WRAPPER_CONFIG -ErrorAction SilentlyContinue;Remove-Item -LiteralPath $Root -Recurse -Force -ErrorAction SilentlyContinue}
