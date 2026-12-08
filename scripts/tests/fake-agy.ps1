param([Parameter(ValueFromRemainingArguments=$true)][string[]]$Arguments)
[Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)
$OutputEncoding = [Console]::OutputEncoding
[IO.File]::WriteAllLines($env:FAKE_ARGS, $Arguments, (New-Object Text.UTF8Encoding($false)))
$reader = New-Object IO.StreamReader([Console]::OpenStandardInput(), (New-Object Text.UTF8Encoding($false)))
$inputText = $reader.ReadToEnd()
[IO.File]::WriteAllText($env:FAKE_STDIN, $inputText, (New-Object Text.UTF8Encoding($false)))
[IO.File]::WriteAllText($env:FAKE_CWD, (Get-Location).Path, (New-Object Text.UTF8Encoding($false)))
if ($env:FAKE_ENV_FILE) { [IO.File]::WriteAllText($env:FAKE_ENV_FILE, $(if ($null -eq [Environment]::GetEnvironmentVariable("ANTIGRAVITY_ALLOW_DANGEROUS")) { "<unset>" } else { [Environment]::GetEnvironmentVariable("ANTIGRAVITY_ALLOW_DANGEROUS") }), (New-Object Text.UTF8Encoding($false))) }
if ($env:FAKE_SETTINGS_COPY) {
    for ($i = 0; $i -lt $Arguments.Count - 1; $i++) {
        if ($Arguments[$i] -eq "--settings" -and (Test-Path -LiteralPath $Arguments[$i + 1])) { Copy-Item -LiteralPath $Arguments[$i + 1] -Destination $env:FAKE_SETTINGS_COPY -Force }
    }
}
if ($env:FAKE_MKDIR) { New-Item -ItemType Directory -Path $env:FAKE_MKDIR -Force | Out-Null }   # before the write, so a file can be created inside it
if ($env:FAKE_WRITE_FILE) { $wc = $env:FAKE_WRITE_CONTENT; if (-not $wc) { $wc = "fake change" }; [IO.File]::WriteAllText($env:FAKE_WRITE_FILE, $wc, (New-Object Text.UTF8Encoding($false))) }
if ($env:FAKE_APPEND_FILE) { $at = $env:FAKE_APPEND_TEXT; if (-not $at) { $at = "extra" }; [IO.File]::AppendAllText($env:FAKE_APPEND_FILE, ($at + "`n"), (New-Object Text.UTF8Encoding($false))) }   # appends one line (the file must exist)
if ($env:FAKE_CLOBBER_DIR) {
    # FAKE_CLOBBER_DIR + FAKE_CLOBBER_FILTER: every file of the directory matching the filter is overwritten (used for a temporary file whose name is random)
    foreach ($cf in @(Get-ChildItem -LiteralPath $env:FAKE_CLOBBER_DIR -Filter $env:FAKE_CLOBBER_FILTER -File -Force -ErrorAction SilentlyContinue)) { [IO.File]::WriteAllText($cf.FullName, "x`n", (New-Object Text.UTF8Encoding($false))) }
}
if ($env:FAKE_DIRREP) { Remove-Item -LiteralPath $env:FAKE_DIRREP -Recurse -Force -ErrorAction SilentlyContinue; New-Item -ItemType Directory -Path $env:FAKE_DIRREP -Force | Out-Null }   # replaces a file (or anything) by an empty directory
if ($env:FAKE_LINK) {
    # FAKE_LINK="<link path>|<target>", FAKE_LINK_TYPE=SymbolicLink|Junction: (re)creates a link (never descends into it)
    $linkParts = $env:FAKE_LINK.Split([char]'|', 2)
    $existing = Get-Item -LiteralPath $linkParts[0] -Force -ErrorAction SilentlyContinue
    if ($existing) { if ($existing.PSIsContainer) { [IO.Directory]::Delete($linkParts[0]) } else { [IO.File]::Delete($linkParts[0]) } }
    $linkType = $env:FAKE_LINK_TYPE; if (-not $linkType) { $linkType = "SymbolicLink" }
    New-Item -ItemType $linkType -Path $linkParts[0] -Target $linkParts[1] | Out-Null
}
if ($env:FAKE_RMDIR) { [IO.Directory]::Delete($env:FAKE_RMDIR, $true) }
if ($env:FAKE_STDERR) { [Console]::Error.WriteLine($env:FAKE_STDERR) }

$useJson = $false
$useStream = $false
for ($i = 0; $i -lt $Arguments.Count - 1; $i++) {
    if ($Arguments[$i] -eq "--output-format" -and $Arguments[$i + 1] -eq "json") { $useJson = $true; break }
    if ($Arguments[$i] -eq "--output-format" -and $Arguments[$i + 1] -eq "stream-json") { $useStream = $true; break }
}

function Get-DeniedActions {
    if (-not $env:FAKE_DENIED) { return $null }
    $pairs = @($env:FAKE_DENIED -split ',' | ForEach-Object {
        $parts = $_ -split ':', 2
        [ordered]@{ action = $parts[0]; display_name = $parts[1] }
    })
    switch ($env:FAKE_DENIED_SHAPE) {
        "object" { return $pairs[0] }
        "number" { return 42 }
        default { return $pairs }
    }
}

function Write-JsonEnvelope([string]$Response) {
    $status = if ($env:FAKE_STATUS) { $env:FAKE_STATUS } else { "SUCCESS" }
    if ($env:FAKE_RESPONSE_FILE) { $Response = [IO.File]::ReadAllText($env:FAKE_RESPONSE_FILE, [Text.Encoding]::UTF8) }
    $data = [ordered]@{
        conversation_id = "fake"
        status = $status
        response = $Response
        num_turns = 1
    }
    $denied = Get-DeniedActions
    if ($null -ne $denied) { $data.denied_actions = $denied }
    $json = $data | ConvertTo-Json -Compress -Depth 5
    [Console]::Out.Write($json)
    [Console]::Out.Write("`n")
}

function Write-Line([hashtable]$Obj) {
    $json = $Obj | ConvertTo-Json -Compress -Depth 8
    [Console]::Out.Write($json)
    [Console]::Out.Write("`n")
    [Console]::Out.Flush()
}

function Write-StreamEnvelope([string]$Response) {
    $status = if ($env:FAKE_STATUS) { $env:FAKE_STATUS } else { "SUCCESS" }
    if ($env:FAKE_RESPONSE_FILE) { $Response = [IO.File]::ReadAllText($env:FAKE_RESPONSE_FILE, [Text.Encoding]::UTF8) }

    Write-Line @{ event = "init"; conversation_id = "fake"; init = @{} }
    Write-Line @{ event = "step_update"; step_update = @{ conversation_id = "fake"; step_index = 0; state = "DONE"; step_type = "user_input" } }

    $garbage = ($env:FAKE_GARBAGE_LINE -eq "1") -or ($env:FAKE_AGY_GARBAGE_LINE -eq "1")
    if ($garbage) { [Console]::Out.Write("not json and no event field`n"); [Console]::Out.Flush() }

    $thoughtStep = ($env:FAKE_THOUGHT_STEP -eq "1") -or ($env:FAKE_AGY_THOUGHT_STEP -eq "1")
    if ($thoughtStep) {
        Write-Line @{ event = "step_update"; step_update = @{ conversation_id = "fake"; step_index = 1; state = "ACTIVE"; step_type = "thought" } }
    }

    if ($Response.Length -gt 0) {
        $half = [Math]::Ceiling($Response.Length / 2.0)
        $first = $Response.Substring(0, $half)
        $rest = $Response.Substring($half)
        Write-Line @{ event = "step_update"; step_update = @{ conversation_id = "fake"; step_index = 1; state = "ACTIVE"; step_type = "agent_response"; text_delta = $first } }
        $delay = $env:FAKE_STREAM_DELAY
        if (-not $delay) { $delay = $env:FAKE_AGY_STREAM_DELAY }
        if ($delay) { Start-Sleep -Seconds ([double]$delay) }
        Write-Line @{ event = "step_update"; step_update = @{ conversation_id = "fake"; step_index = 1; state = "DONE"; step_type = "agent_response"; text_delta = $rest } }
    }

    $toolEvent = ($env:FAKE_TOOL_EVENT -eq "1") -or ($env:FAKE_AGY_TOOL_EVENT -eq "1")
    if ($toolEvent) {
        Write-Line @{ event = "step_update"; step_update = @{ conversation_id = "fake"; step_index = 2; state = "ACTIVE"; step_type = "tool"; tool_name = "run_command"; tool_info = @{ parameters = @{ command = "echo hi" } } } }
        Write-Line @{ event = "step_update"; step_update = @{ conversation_id = "fake"; step_index = 2; state = "DONE"; step_type = "tool"; tool_name = "run_command"; tool_info = @{ parameters = @{ command = "echo hi" }; error = @{ type = "TOOL_ERROR"; message = "context canceled" } } } }
    }

    $errorEvent = ($env:FAKE_ERROR_EVENT -eq "1") -or ($env:FAKE_AGY_ERROR_EVENT -eq "1")
    if ($errorEvent) {
        Write-Line @{ event = "error"; error = @{ type = "FATAL"; message = "fake fatal error" } }
        return
    }

    $noResult = ($env:FAKE_NO_RESULT -eq "1") -or ($env:FAKE_AGY_NO_RESULT -eq "1")
    if ($noResult) { return }

    $result = [ordered]@{
        conversation_id = "fake"
        status = $status
        response = $Response
        duration_seconds = 0
        num_turns = 1
        usage = @{}
    }
    $denied = Get-DeniedActions
    if ($null -ne $denied) { $result.denied_actions = $denied }
    Write-Line @{ event = "result"; result = $result }
}

# Mimics agy 1.5.x exit-3 behavior. print_timeout: stderr is 3 lines (notice, error, AGY_ERROR) and the
# result event carries finished_reason=print_timeout; FAKE_PARTIAL=1 emits a text_delta first.
# api_error: AGY_ERROR with a reason other than print_timeout.
# FAKE_PARTIAL=1 streams a text_delta; FAKE_PARTIAL=result puts the partial text only in result.response.
function Write-ExitThree([string]$Reason, [string]$ShortError, [string]$FinishedReason, [string]$ErrStatus, [bool]$Retryable) {
    Write-Line @{ event = "init"; conversation_id = "fake"; init = @{} }
    $partial = ""
    if ($env:FAKE_PARTIAL -eq "result") { $partial = "partial answer" }
    if ($env:FAKE_PARTIAL -eq "1") {
        $partial = "partial answer"
        Write-Line @{ event = "step_update"; step_update = @{ conversation_id = "fake"; step_index = 1; state = "ACTIVE"; step_type = "agent_response"; text_delta = $partial } }
    }
    $short = if ($env:FAKE_SHORT_ERROR) { $env:FAKE_SHORT_ERROR } else { $ShortError }
    if ($Reason -eq "print_timeout") { [Console]::Error.WriteLine("[agy] print timeout after 8s with turn in progress; returning partial output") }
    [Console]::Error.WriteLine("error: $short")
    $errJson = ([ordered]@{ short_error = $short; status = $ErrStatus; retryable = $Retryable; reason = $Reason } | ConvertTo-Json -Compress)
    [Console]::Error.WriteLine("AGY_ERROR: $errJson")
    $result = [ordered]@{
        conversation_id = "fake"; status = "ERROR"; response = $partial; error = $short
        duration_seconds = 0; num_turns = 1; usage = @{}; finished_reason = $FinishedReason
    }
    Write-Line @{ event = "result"; result = $result }
    Start-LeftoverChild
    if ($env:FAKE_LINGER) { Start-Sleep -Seconds ([double]$env:FAKE_LINGER) }
    # FAKE_EXIT_CODE overrides the exit status (e.g. 0: agy printed AGY_ERROR but exited 0).
    $exitCode = 3
    if ($env:FAKE_EXIT_CODE) { $exitCode = [int]$env:FAKE_EXIT_CODE }
    exit $exitCode
}

# FAKE_LEAVE_CHILD=stdout|stderr|both (issue #31): after the normal output, leave a grandchild that outlives
# agy and keeps those pipes open. Process.Start with UseShellExecute=$false hands the parent's own std
# handles to the child for every stream that is NOT redirected (as soon as one stream is redirected).
# But CreateProcess(bInheritHandles=TRUE) hands over EVERY inheritable handle, so a stream that must not
# be held is (1) redirected to a fresh pipe for the child and (2) made non-inheritable in this process
# (SetHandleInformation) before the child starts. stdin is always redirected.
# The child's PID goes to FAKE_CHILD_PIDFILE (the test stops it).
function Start-LeftoverChild {
    $mode = $env:FAKE_LEAVE_CHILD
    if (-not $mode) { return }
    Add-Type -Namespace FakeAgy -Name Native -MemberDefinition '[System.Runtime.InteropServices.DllImport("kernel32.dll")] public static extern System.IntPtr GetStdHandle(int n); [System.Runtime.InteropServices.DllImport("kernel32.dll")] public static extern bool SetHandleInformation(System.IntPtr h, uint mask, uint flags);'
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = "powershell.exe"
    # FAKE_CHILD_WRITE=1: the child keeps writing a line to every stream it holds (every 50ms, 30s).
    $psi.Arguments = "-NoProfile -Command Start-Sleep -Seconds 30"
    # FAKE_CHILD_FLOOD=1: the child writes 64KB blocks without any newline to stderr as fast as it can (30s).
    if ($env:FAKE_CHILD_FLOOD -eq "1") {
        $psi.Arguments = '-NoProfile -Command "$b=''x''*65536; $s=[Console]::OpenStandardError(); $by=[Text.Encoding]::ASCII.GetBytes($b); $e=(Get-Date).AddSeconds(30); while($true){ try { for($i=0;$i -lt 50;$i++){ $s.Write($by,0,$by.Length) } } catch { break }; if((Get-Date) -gt $e){ break } }"'
    }
    if ($env:FAKE_CHILD_WRITE -eq "1") {
        $psi.Arguments = '-NoProfile -Command "1..600 | ForEach-Object { try { [Console]::Out.WriteLine(''late''); [Console]::Out.Flush() } catch {}; try { [Console]::Error.WriteLine(''late''); [Console]::Error.Flush() } catch {}; Start-Sleep -Milliseconds 50 }"'
    }
    $psi.WorkingDirectory = $env:TEMP
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardInput = $true
    if ($mode -eq "stdout") { $psi.RedirectStandardError = $true }
    if ($mode -eq "stderr") { $psi.RedirectStandardOutput = $true }
    # Other inheritable handles in this process can refer to the same pipes (extra duplicates made by
    # the hosts above us), so every handle that is not meant to be held is made non-inheritable.
    $keep = @()
    if ($mode -eq "stdout" -or $mode -eq "both") { $keep += [FakeAgy.Native]::GetStdHandle(-11).ToInt64() }
    if ($mode -eq "stderr" -or $mode -eq "both") { $keep += [FakeAgy.Native]::GetStdHandle(-12).ToInt64() }
    for ($h = 4L; $h -le 16384L; $h += 4L) {
        if ($keep -notcontains $h) { [void][FakeAgy.Native]::SetHandleInformation([IntPtr]$h, 1, 0) }
    }
    $child = [Diagnostics.Process]::Start($psi)
    if ($env:FAKE_CHILD_PIDFILE) { [IO.File]::WriteAllText($env:FAKE_CHILD_PIDFILE, [string]$child.Id, (New-Object Text.UTF8Encoding($false))) }
}

if ($env:FAKE_RAW) { Write-Output $env:FAKE_RAW; exit 0 }

switch ($env:FAKE_MODE) {
    "fail" { [Console]::Error.Write("fake failure"); exit 7 }
    "empty" {
        if ($env:FAKE_RAW_EMPTY -eq "1") { exit 0 }
        if ($useJson) { Write-JsonEnvelope ""; exit 0 }
        if ($useStream) { Write-StreamEnvelope ""; exit 0 }
        exit 0
    }
    "sleep" { Start-Sleep -Seconds 10; Write-Output "late" }
    "print_timeout" { Write-ExitThree "print_timeout" "print timeout after 8s with the turn still in progress; the response is partial" "print_timeout" "DEADLINE_EXCEEDED" $false }
    "api_error" { Write-ExitThree "api_error" "quota exceeded for the requested model" "error" "RESOURCE_EXHAUSTED" $true }
    "late_exit" {
        # Emits a complete result, then lingers FAKE_EXIT_DELAY seconds before exiting (agy's shutdown grace).
        Write-StreamEnvelope "fake response"
        Start-Sleep -Seconds ([double]$env:FAKE_EXIT_DELAY)
        exit 0
    }
    default {
        if ($useJson) { Write-JsonEnvelope "fake response" }
        elseif ($useStream) { Write-StreamEnvelope "fake response" }
        else { Write-Output "fake response" }
        Start-LeftoverChild
        # FAKE_LINGER=N: agy itself keeps running N seconds after its output (no exit).
        if ($env:FAKE_LINGER) { Start-Sleep -Seconds ([double]$env:FAKE_LINGER) }
    }
}
