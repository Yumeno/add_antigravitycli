param(
    [string]$SpecFile = "",
    [Parameter(Mandatory=$true)][string]$Repo,
    [string]$Attachment = "",
    [string]$AttachmentList = "",
    [string]$Model = "",
    [int]$Timeout = 600,
    [string]$Session = "",
    [switch]$CloseSession,
    [switch]$AdoptChanges,
    [string]$AllowCommand = "",
    [string]$AllowCommandFile = "",
    [switch]$DangerouslySkipPermissions
)
[Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)
$OutputEncoding = [Console]::OutputEncoding
# Sessions (continued delegation): -Session <path> keeps the snapshot of round 1 next to the session file
# (<path>.snapshot) and lets a later round start on a dirty tree as long as every dirty path was touched by an
# earlier round of the same session (-AdoptChanges adds the paths outside the session; -CloseSession removes the
# session). Session file (JSON, version stays 1): version, repo, snapshot, snapshot_sha256 (64 lower-case hex of the
# sidecar, written in round 1 and kept by every later round), round, owned.
# Checks added for sessions and for plain runs:
#   - before agy starts, the snapshot used for the check (and in a session the session file) is fingerprinted in
#     memory; after the git guard passes and before "antigravity-verify check" it is fingerprinted again. A changed
#     snapshot: no check ([ANTIGRAVITY_VERIFY_ERROR]), exit 1, or exit 4 in a session (the session is not
#     updated). A changed session file: the check runs, the file is not written over, exit 4.
#   - a continuation refuses to run (exit 1, agy is not started) when the sidecar is not a regular file or its
#     sha256 differs from snapshot_sha256; -CloseSession validates the session like a continuation and deletes the
#     sidecar and the session file only when the sidecar matches (a missing sidecar is reported on stderr).
#   - owned paths are compared exactly (case-sensitive); git status is read with --ignore-submodules=none.
#   - the session file is replaced through a temporary file next to it and read back; the lock file is removed
#     only when it still holds exactly what this run wrote.
# Exit codes are unchanged: 1 preflight/error, 3 antigravity-verify violation, 4 session update failure,
# 6 git control files changed during the run, 7 git guard could not record before the run.
function Remove-AllowTemp {
    if ($script:allowTemp) { Remove-Item -LiteralPath $script:allowTemp -Force -ErrorAction SilentlyContinue; $script:allowTemp = "" }
}
# Git execution guard: a file change under .git (config, config.worktree, commondir, hooks/*) can make the
# next git command run arbitrary code (core.fsmonitor, core.pager, diff.external, hooks ...). So the state of
# these files is recorded before agy starts, and after agy exits it is compared by reading the files directly,
# before any git command runs. This code never calls git.
# Record format (one entry per path; antigravity-implement.sh uses the same format except that its "file" entries
# carry an extra executable-bit field: Windows has no exec bit and Git for Windows does not gate hooks on it,
# so this script records the content hash only; snapshots are never exchanged between the two scripts):
#   file <sha256 of the content>      a regular file (read through the entry itself)
#   dir / missing                     a directory marker / a path that does not exist (so a later creation is a change)
#   symlink <link target string>      a symbolic link or any other reparse point (junction ...): never followed,
#                                     a link to a directory is one entry and is not descended into
#   other                             a device or anything else that is not a regular file: only the kind, never opened
# Directories are descended into (except links). A link found in a hooks directory also gets a
# "<path> (link content)" entry for what is behind it (file entry, dir or missing; never descended into).
# A hooks directory that is itself a link is recorded as the
# link entry plus, under "<path> (link content)", the tree behind it (its files are keyed below the link path).
# Hooks are recorded for <common>/hooks and for EVERY core.hooksPath value found in any parsed config file
# (precedence is not evaluated; relative values are relative to the working tree root).
# Any failure to list, open, hash or resolve something throws; the callers stop without running git.
function Get-GuardEntry([string]$Path) {
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        $t = $item.Target
        if ($null -eq $t) { return "symlink (reparse point, target unavailable: $($item.LinkType))" }
        return "symlink " + (@($t) -join ";")
    }
    if ($item.PSIsContainer) { throw "unexpected directory: $Path" }
    if ($item.Attributes -band [IO.FileAttributes]::Device) { return "other" }   # only the kind, never opened
    $fs = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try {
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $h = ([BitConverter]::ToString($sha.ComputeHash($fs))).Replace("-", "").ToLowerInvariant() } finally { $sha.Dispose() }
    } finally { $fs.Dispose() }
    if ($h.Length -ne 64) { throw "hash failed: $Path" }
    return "file $h"
}
function Test-GuardExists([string]$Path) {
    try { $null = Get-Item -LiteralPath $Path -Force -ErrorAction Stop; return $true }
    catch [Management.Automation.ItemNotFoundException] { return $false }
}
function Resolve-GuardDir([string]$Base, [string]$P) {
    if (-not [IO.Path]::IsPathRooted($P)) { $P = Join-Path $Base $P }
    return [IO.Path]::GetFullPath($P)
}
function Add-GuardTree([hashtable]$State, [string]$Dir) {
    foreach ($item in @(Get-ChildItem -LiteralPath $Dir -Force -ErrorAction Stop)) {
        if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or -not $item.PSIsContainer) {
            $State[$item.FullName] = Get-GuardEntry $item.FullName
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                # a hook that is a link: git runs what is behind it, so that content is recorded too (a directory
                # behind the link is not descended into: git cannot run it as a hook)
                $through = $null
                try { $through = Get-Item -LiteralPath $item.FullName -ErrorAction Stop } catch { }
                if ($null -eq $through -or -not (Test-Path -LiteralPath $item.FullName)) { $State["$($item.FullName) (link content)"] = "missing" }
                elseif ($through.PSIsContainer) { $State["$($item.FullName) (link content)"] = "dir" }
                else { $State["$($item.FullName) (link content)"] = Get-GuardContentEntry $item.FullName }
            }
        } else { Add-GuardTree $State $item.FullName }
    }
}
# --- config include following (git's include.path / includeIf.<condition>.path), parsed without git ---
# The parser mirrors git's config.c (and the one in antigravity-implement.sh): case-insensitive section and
# variable names, "..." subsections, quoted values with \n \t \b \\ \" escapes, ; and # comments,
# backslash-newline continuation, CRLF, leading BOM. Anything it cannot parse, and anything it cannot resolve
# (~user/, %(prefix)/, empty paths, a directory as the target, nesting deeper than 10, a cycle), is a failure:
# the guard stops instead of guessing. Conditions of includeIf are never evaluated: every target is followed.
function Test-GuardSpace([char]$C) { return ($C -eq ' ' -or $C -eq "`t" -or $C -eq "`n" -or $C -eq "`r") }
function Get-GuardConfigIncludes([string]$T) {
    # returns @{ Inc = <values of include/includeIf "path">; Hooks = <values of core.hookspath> }
    $n = $T.Length; $i = 0; $isinc = $false; $iscore = $false; $hassub = $false
    $result = New-Object Collections.Generic.List[string]
    $hooks = New-Object Collections.Generic.List[string]
    while ($i -lt $n) {
        $c = $T[$i]
        if (Test-GuardSpace $c) { $i++; continue }
        if ($c -eq '#' -or $c -eq ';') { while ($i -lt $n -and $T[$i] -ne "`n") { $i++ }; continue }
        if ($c -eq '[') {
            $i++; $sec = ""; $hassub = $false
            while ($true) {
                if ($i -ge $n) { throw "unterminated section header" }
                $c = $T[$i]; $i++
                if ($c -eq ']') { break }
                if (Test-GuardSpace $c) {
                    if ($c -eq "`n") { throw "bad section header" }
                    while ($true) {
                        if ($i -ge $n) { throw "bad section header" }
                        $c = $T[$i]; $i++
                        if ($c -eq "`n") { throw "bad section header" }
                        if (-not (Test-GuardSpace $c)) { break }
                    }
                    if ($c -ne '"') { throw "bad section header" }
                    while ($true) {
                        if ($i -ge $n) { throw "bad section header" }
                        $c = $T[$i]; $i++
                        if ($c -eq "`n") { throw "bad section header" }
                        if ($c -eq '"') { break }
                        if ($c -eq '\') {
                            if ($i -ge $n) { throw "bad section header" }
                            $c = $T[$i]; $i++
                            if ($c -eq "`n") { throw "bad section header" }
                        }
                    }
                    if ($i -ge $n -or $T[$i] -ne ']') { throw "bad section header" }
                    $i++; $hassub = $true; break
                }
                if ($c -cmatch '^[a-zA-Z0-9.\-]$') { $sec += $c } else { throw "bad section header" }
            }
            $sec = $sec.ToLowerInvariant(); $first = $sec.Split('.')[0]
            $isinc = ($first -eq "include" -or $first -eq "includeif")
            # core.hooksPath lives in the plain [core] section (no subsection)
            $iscore = ($sec -eq "core" -and -not $hassub)
            continue
        }
        if ($c -cnotmatch '^[a-zA-Z]$') { throw "bad config line" }
        $name = ""
        while ($i -lt $n -and $T[$i] -cmatch '^[a-zA-Z0-9\-]$') { $name += $T[$i]; $i++ }
        $name = $name.ToLowerInvariant()
        while ($i -lt $n -and ($T[$i] -eq ' ' -or $T[$i] -eq "`t")) { $i++ }
        if ($i -ge $n -or $T[$i] -eq "`n") {
            if ($isinc -and $name -eq "path") { throw "include path without a value" }
            if ($iscore -and $name -eq "hookspath") { throw "core.hooksPath without a value" }
            continue
        }
        if ($T[$i] -ne '=') { throw "bad config line" }
        $i++
        $val = New-Object Text.StringBuilder; $quote = $false; $space = 0; $comment = $false
        while ($true) {
            if ($i -ge $n) { $c = "`n" } else { $c = $T[$i]; $i++ }
            if ($c -eq "`n") { if ($quote) { throw "unterminated quote" }; break }
            if ($comment) { continue }
            if (-not $quote -and (Test-GuardSpace $c)) { if ($val.Length -gt 0) { $space++ }; continue }
            if (-not $quote -and ($c -eq ';' -or $c -eq '#')) { $comment = $true; continue }
            while ($space -gt 0) { [void]$val.Append(' '); $space-- }
            if ($c -eq '\') {
                if ($i -ge $n) { $c = "`n" } else { $c = $T[$i]; $i++ }
                switch -CaseSensitive ([string]$c) {
                    "`n" { }
                    "t" { [void]$val.Append("`t") }
                    "b" { [void]$val.Append([char]8) }
                    "n" { [void]$val.Append("`n") }
                    "\" { [void]$val.Append('\') }
                    '"' { [void]$val.Append('"') }
                    default { throw "invalid escape sequence" }
                }
                continue
            }
            if ($c -eq '"') { $quote = -not $quote; continue }
            [void]$val.Append($c)
        }
        if ($isinc -and $name -eq "path") { $result.Add($val.ToString()) }
        if ($iscore -and $name -eq "hookspath") { $hooks.Add($val.ToString()) }
    }
    return @{ Inc = @($result); Hooks = @($hooks) }
}
function Resolve-GuardInclude([string]$Value, [string]$From) {
    if (-not $Value) { throw "empty include path" }
    if ($Value.StartsWith("~/")) {
        $home_ = $env:HOME; if (-not $home_) { $home_ = $env:USERPROFILE }
        if (-not $home_) { throw "no home directory for include path $Value" }
        return [IO.Path]::GetFullPath((Join-Path $home_ $Value.Substring(2)))
    }
    if ($Value.StartsWith("~")) { throw "unsupported include path (~user): $Value" }
    if ($Value.StartsWith("%(prefix)/")) { throw "unsupported include path (%(prefix)): $Value" }
    $p = $Value.Replace("/", "\")
    if (-not [IO.Path]::IsPathRooted($p)) { $p = Join-Path (Split-Path -Parent $From) $p }
    return [IO.Path]::GetFullPath($p)
}
function Get-GuardContentEntry([string]$Path) {
    $fs = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try {
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $h = ([BitConverter]::ToString($sha.ComputeHash($fs))).Replace("-", "").ToLowerInvariant() } finally { $sha.Dispose() }
    } finally { $fs.Dispose() }
    return "file $h"
}
# Records a top-level guard file (config, config.worktree, .git file, commondir). When it is a link, the string
# of the target is not enough: the content it points to is recorded as well, under "<key> (link content)", the
# same way include targets are. A directory behind the link is a failure; a dangling link is recorded as missing.
function Add-GuardFileEntry([hashtable]$State, [string]$Key, [string]$Path) {
    $State[$Key] = Get-GuardEntry $Path
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if (-not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return }
    $through = $null
    try { $through = Get-Item -LiteralPath $Path -ErrorAction Stop } catch { }
    if ($null -eq $through -or -not (Test-Path -LiteralPath $Path)) { $State["$Key (link content)"] = "missing"; return }
    if ($through.PSIsContainer) { throw "guarded path is a link to a directory: $Path" }
    $State["$Key (link content)"] = Get-GuardContentEntry $Path
}
function Add-GuardConfig([hashtable]$State, [string]$File, [int]$Depth, [hashtable]$Ctx) {
    # parses an already recorded config file and records every include target
    if ($Depth -gt 10) { throw "config include nesting is deeper than 10 at $File" }
    if ($Ctx.Stack.ContainsKey($File)) { throw "config include cycle at $File" }
    if ($Ctx.Done.ContainsKey($File)) { return }
    $Ctx.Stack[$File] = $true
    $bytes = [IO.File]::ReadAllBytes($File)
    $text = (New-Object Text.UTF8Encoding($false)).GetString($bytes).Replace("`r`n", "`n")
    if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
    try { $parsed = Get-GuardConfigIncludes $text } catch { throw "cannot parse config file ${File}: $($_.Exception.Message)" }
    foreach ($hv in $parsed.Hooks) { $Ctx.Hooks.Add([string]$hv) }
    foreach ($v in $parsed.Inc) {
        try { $target = Resolve-GuardInclude $v $File } catch { throw "cannot resolve include path '$v' in ${File}: $($_.Exception.Message)" }
        $item = $null
        try { $item = Get-Item -LiteralPath $target -Force -ErrorAction Stop } catch [Management.Automation.ItemNotFoundException] { }
        if ($null -eq $item) { $State[$target] = "missing"; continue }
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            $State[$target] = Get-GuardEntry $target
            $through = $null
            try { $through = Get-Item -LiteralPath $target -ErrorAction Stop } catch { }
            if ($null -eq $through -or -not (Test-Path -LiteralPath $target)) { $State["$target (link content)"] = "missing"; continue }
            if ($through.PSIsContainer) { throw "included path is not a file: $target" }
            $State["$target (link content)"] = Get-GuardContentEntry $target
            Add-GuardConfig $State $target ($Depth + 1) $Ctx
        } elseif ($item.PSIsContainer) {
            throw "included path is not a file: $target"
        } else {
            $State[$target] = Get-GuardEntry $target
            Add-GuardConfig $State $target ($Depth + 1) $Ctx
        }
    }
    $Ctx.Stack.Remove($File)
    $Ctx.Done[$File] = $true
}
# core.hooksPath: ~/ = home, ~user/ and %(prefix)/ fail, an empty value fails (git does not treat it as "use the
# default"), a relative path is relative to the working tree root
function Resolve-GuardHooksPath([string]$Value, [string]$Root) {
    if (-not $Value) { throw "empty core.hooksPath" }
    if ($Value.StartsWith("~/")) {
        $home_ = $env:HOME; if (-not $home_) { $home_ = $env:USERPROFILE }
        if (-not $home_) { throw "no home directory for core.hooksPath $Value" }
        return [IO.Path]::GetFullPath((Join-Path $home_ $Value.Substring(2)))
    }
    if ($Value.StartsWith("~")) { throw "unsupported core.hooksPath (~user): $Value" }
    if ($Value.StartsWith("%(prefix)/")) { throw "unsupported core.hooksPath (%(prefix)): $Value" }
    $p = $Value.Replace("/", "\")
    if (-not [IO.Path]::IsPathRooted($p)) { $p = Join-Path $Root $p }
    return [IO.Path]::GetFullPath($p)
}
# Records a hooks directory (default or core.hooksPath). A link (junction, symlink) is recorded as the link entry
# plus, under "<path> (link content)", the tree behind it (its files are keyed below the link path).
function Add-GuardHooksDir([hashtable]$State, [string]$Dir) {
    if (-not (Test-GuardExists $Dir)) { $State[$Dir] = "missing"; return }   # a later creation shows up as a change
    $item = Get-Item -LiteralPath $Dir -Force -ErrorAction Stop
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        $State[$Dir] = Get-GuardEntry $Dir
        if ([IO.Directory]::Exists($Dir)) {
            $State["$Dir (link content)"] = "dir"
            Add-GuardTree $State $Dir
        } elseif ([IO.File]::Exists($Dir)) {
            $State["$Dir (link content)"] = Get-GuardContentEntry $Dir
        } else { $State["$Dir (link content)"] = "missing" }
    } elseif ($item.PSIsContainer) {
        $State[$Dir] = "dir"   # the existence of a real hooks directory is recorded too
        Add-GuardTree $State $Dir
    } else {
        $State[$Dir] = Get-GuardEntry $Dir   # exists but is neither a directory nor a link: one entry
    }
}
function Get-GitGuardState([string]$Root) {
    $state = @{}
    $guardCtx = @{ Stack = @{}; Done = @{}; Hooks = (New-Object Collections.Generic.List[string]) }
    $dotGit = Join-Path $Root ".git"
    $gitDir = $dotGit
    $di = Get-Item -LiteralPath $dotGit -Force -ErrorAction Stop
    if (-not $di.PSIsContainer) {
        Add-GuardFileEntry $state "$dotGit (gitdir file)" $dotGit
        $text = [IO.File]::ReadAllText($dotGit)
        if ($text -notmatch '(?m)^gitdir:\s*(.+?)\s*$') { throw ".git file has no gitdir line" }
        $gitDir = Resolve-GuardDir $Root $matches[1]
        if (-not (Test-Path -LiteralPath $gitDir -PathType Container)) { throw "gitdir not found: $gitDir" }
    }
    $common = $gitDir
    $commonFile = Join-Path $gitDir "commondir"
    if (Test-GuardExists $commonFile) {
        Add-GuardFileEntry $state $commonFile $commonFile
        $c = ([IO.File]::ReadAllText($commonFile)).Trim()
        if (-not $c) { throw "commondir is empty: $commonFile" }
        $common = Resolve-GuardDir $gitDir $c
        if (-not (Test-Path -LiteralPath $common -PathType Container)) { throw "commondir target not found: $common" }
    }
    foreach ($dir in @($common, $gitDir) | Select-Object -Unique) {
        foreach ($name in @("config", "config.worktree")) {
            $f = Join-Path $dir $name
            if (Test-GuardExists $f) {
                Add-GuardFileEntry $state $f $f
                Add-GuardConfig $state ([IO.Path]::GetFullPath($f)) 0 $guardCtx   # follow include.path / includeIf.*.path
            }
        }
    }
    $hooks = Join-Path $common "hooks"
    if (Test-GuardExists $hooks) { Add-GuardHooksDir $state $hooks }
    # every core.hooksPath value found in a parsed config file (no precedence evaluation)
    foreach ($hv in $guardCtx.Hooks) {
        try { $hp = Resolve-GuardHooksPath $hv $Root } catch { throw "cannot resolve core.hooksPath '$hv': $($_.Exception.Message)" }
        Add-GuardHooksDir $state $hp
    }
    return $state
}
function Compare-GitGuardState($Before, $After) {
    $changes = New-Object Collections.Generic.List[string]
    foreach ($k in ($Before.Keys | Sort-Object)) {
        if (-not $After.ContainsKey($k)) { $changes.Add("removed: $k") }
        elseif ($After[$k] -ne $Before[$k]) { $changes.Add("modified: $k") }
    }
    foreach ($k in ($After.Keys | Sort-Object)) { if (-not $Before.ContainsKey($k)) { $changes.Add("added: $k") } }
    return @($changes)
}
function Fail([int]$Code,[string]$Message) {
    Remove-AllowTemp
    Write-Output "[ANTIGRAVITY_IMPLEMENT_ERROR] $Message"; [Console]::Error.WriteLine("Error: $Message"); exit $Code
}
if ($CloseSession -and -not $Session) { Fail 1 "-CloseSession requires -Session." }
if ($CloseSession -and $SpecFile) { Fail 1 "-CloseSession cannot be combined with -SpecFile." }
if ($AdoptChanges -and (-not $Session -or $CloseSession)) { Fail 1 "-AdoptChanges is only valid when continuing a session." }
if (-not $CloseSession -and -not $SpecFile) { Fail 1 "-SpecFile is required unless -CloseSession is given." }
if ($SpecFile -and -not (Test-Path -LiteralPath $SpecFile -PathType Leaf)) { Fail 1 "Spec file not found: $SpecFile" }
if (-not (Test-Path -LiteralPath $Repo -PathType Container)) { Fail 1 "Repository not found: $Repo" }
if ($Timeout -le 0) { Fail 1 "Timeout must be greater than zero." }

# Opt-in command execution (issue #34). The wrapper owns the validation (key ANTIGRAVITY_ALLOW_DANGEROUS=1
# and every command). Before any snapshot, session, lock or prompt exists, this helper reads -AllowCommand and
# -AllowCommandFile exactly once, writes the merged list to ONE temporary file, has the wrapper validate that
# file (-ValidateExecOptInOnly), and then hands the very same file to the real run: nothing is re-read or
# re-created in between, so the validated list is the list that is used. (-AllowCommand goes through a file
# because Windows PowerShell 5.1 does not pass embedded double quotes through a native call intact.)
# A value the wrapper must reject anyway (empty, control characters, a BOM, an unreadable or non-UTF-8 file)
# is forwarded unchanged to the validation, which fails; a surprise success there is still refused.
$hasAllowCmd = $PSBoundParameters.ContainsKey('AllowCommand')
$hasAllowFile = $PSBoundParameters.ContainsKey('AllowCommandFile')
$allowTemp = ""
$allowForPrompt = @()
$allowArgs = @()
$allowPassThrough = $false
function Initialize-AllowInputs {
    $cmdOk = $hasAllowCmd -and $AllowCommand.Length -gt 0 -and $AllowCommand -notmatch '\p{Cc}' -and $AllowCommand.IndexOf([char]0xFEFF) -lt 0
    $fileText = $null
    $fileOk = $false
    if ($hasAllowFile) {
        try {
            $fileText = (New-Object Text.UTF8Encoding($false, $true)).GetString([IO.File]::ReadAllBytes($AllowCommandFile))
            $fileOk = $true
        } catch { $fileOk = $false }
    }
    if (($hasAllowCmd -and -not $cmdOk) -or ($hasAllowFile -and -not $fileOk)) {
        $script:allowPassThrough = $true
        if ($hasAllowCmd) { $script:allowArgs += @("-AllowCommand", $AllowCommand) }
        if ($hasAllowFile) { $script:allowArgs += @("-AllowCommandFile", $AllowCommandFile) }
    } elseif ($hasAllowCmd -or $hasAllowFile) {
        $allowLines = New-Object Collections.Generic.List[string]
        if ($hasAllowCmd) { $allowLines.Add($AllowCommand) }
        if ($hasAllowFile) {
            $n = 0
            foreach ($l in @($fileText -split "`r`n|`n")) {
                $n++
                if ($n -eq 1 -and $l.Length -gt 0 -and $l[0] -eq [char]0xFEFF) { $l = $l.Substring(1) }
                if ($l -notmatch '^[ \t]*$') { $allowLines.Add($l) }
            }
        }
        $script:allowForPrompt = @($allowLines)
        $script:allowTemp = Join-Path $env:TEMP ("antigravity-allow-" + [guid]::NewGuid().ToString("N") + ".txt")
        # The wrapper validates exactly the bytes it is given, so the temporary file must not be a re-assembled
        # copy (dropping blank lines or re-joining lines would change what a leading BOM, a lone CR or an
        # invisible character means). With only a file it is the original text, unchanged. With -AllowCommand as
        # well, the command becomes line 1 and the file text follows verbatim; the one BOM the wrapper would
        # have stripped from the file's very first line is removed here (and only that one).
        $tempText = ""
        if ($hasAllowCmd) { $tempText = $AllowCommand + "`n" }
        if ($hasAllowFile) {
            $body = $fileText
            if ($hasAllowCmd -and $body.Length -gt 0 -and $body[0] -eq [char]0xFEFF) { $body = $body.Substring(1) }
            $tempText += $body
        }
        [IO.File]::WriteAllText($script:allowTemp, $tempText, (New-Object Text.UTF8Encoding($false)))
        $script:allowArgs += @("-AllowCommandFile", $script:allowTemp)
    }
    if ($DangerouslySkipPermissions) { $script:allowArgs += "-DangerouslySkipPermissions" }
}
if ($hasAllowCmd -or $hasAllowFile -or $DangerouslySkipPermissions) {
    if ($CloseSession) { Fail 1 "-AllowCommand, -AllowCommandFile and -DangerouslySkipPermissions cannot be combined with -CloseSession." }
    Initialize-AllowInputs
    $validateArgs = @($script:allowArgs)
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot "antigravity-wrapper.ps1") -ValidateExecOptInOnly @validateArgs
    $validateCode = $LASTEXITCODE
    if ($validateCode -ne 0) { Remove-AllowTemp; exit $validateCode }
    if ($allowPassThrough) { Fail 1 "The allow command options were not accepted." }
}
$requestedRoot = (Resolve-Path -LiteralPath $Repo).Path
$root = & git -C $requestedRoot -c core.excludesFile= rev-parse --show-toplevel
if ($LASTEXITCODE -ne 0 -or -not $root) { Fail 1 "Target is not a Git working tree" }
$root = (Resolve-Path -LiteralPath ($root | Select-Object -First 1)).Path
$verify = Join-Path $PSScriptRoot "antigravity-verify.ps1"
$wrapper = Join-Path $PSScriptRoot "antigravity-wrapper.ps1"

# Win32 real-path resolver: Resolve-Path/GetFullPath never resolve reparse
# points (symlinks/junctions), and .Target on Get-Item only shows the
# *immediate* link target, not a chain through further ancestor junctions.
# CreateFileW + GetFinalPathNameByHandleW ask the filesystem for the true
# underlying path, resolving every hop in one call -- this is the only
# reliable way to defeat an ancestor junction planted anywhere above a path.
Add-Type -Namespace AntigravityWin32 -Name NativeMethods -MemberDefinition @'
[DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
public static extern IntPtr CreateFileW(
    string lpFileName, uint dwDesiredAccess, uint dwShareMode,
    IntPtr lpSecurityAttributes, uint dwCreationDisposition,
    uint dwFlagsAndAttributes, IntPtr hTemplateFile);

[DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
public static extern uint GetFinalPathNameByHandleW(
    IntPtr hFile, System.Text.StringBuilder lpszFilePath, uint cchFilePath, uint dwFlags);

[DllImport("kernel32.dll", SetLastError = true)]
public static extern bool CloseHandle(IntPtr hObject);
'@

# Resolves $Path (which must exist as a directory) to its canonical, fully
# reparse-point-resolved absolute path. Throws (via Fail) if the OS cannot
# open or resolve it.
function Get-Win32RealPath([string]$Path) {
    $INVALID_HANDLE = [IntPtr]::new(-1)
    $FILE_SHARE_READ = 0x00000001
    $FILE_SHARE_WRITE = 0x00000002
    $FILE_SHARE_DELETE = 0x00000004
    $OPEN_EXISTING = 3
    $FILE_FLAG_BACKUP_SEMANTICS = 0x02000000
    $handle = [AntigravityWin32.NativeMethods]::CreateFileW(
        $Path, 0, ($FILE_SHARE_READ -bor $FILE_SHARE_WRITE -bor $FILE_SHARE_DELETE),
        [IntPtr]::Zero, $OPEN_EXISTING, $FILE_FLAG_BACKUP_SEMANTICS, [IntPtr]::Zero)
    if ($handle -eq $INVALID_HANDLE) { Fail 1 "Could not open path to resolve its real location: $Path" }
    try {
        $sb = New-Object Text.StringBuilder 32768
        $len = [AntigravityWin32.NativeMethods]::GetFinalPathNameByHandleW($handle, $sb, $sb.Capacity, 0)
        if ($len -eq 0 -or $len -ge $sb.Capacity) { Fail 1 "Could not resolve the real path of: $Path" }
        $resolved = $sb.ToString(0, [int]$len)
    } finally {
        [void][AntigravityWin32.NativeMethods]::CloseHandle($handle)
    }
    if ($resolved.StartsWith('\\?\UNC\')) { $resolved = '\\' + $resolved.Substring(8) }
    elseif ($resolved.StartsWith('\\?\')) { $resolved = $resolved.Substring(4) }
    return $resolved
}

$root = Get-Win32RealPath $root

# Display-only: join a list with commas, replacing embedded newlines with the
# literal text "\n" so a single log line cannot be split by a crafted filename.
# Never feed this back into comparison logic -- arrays/sets are the source of truth.
function Join-Display([string[]]$Items) {
    return (($Items | ForEach-Object { $_ -replace "`r?`n", '\n' }) -join ',')
}

function Get-SessionPath([string]$Path) {
    $full = [IO.Path]::GetFullPath($Path)
    $parent = Split-Path -Parent $full
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) { Fail 1 "Session directory not found: $parent" }
    # Resolve the parent through the real Win32 API: this follows every
    # reparse-point hop in the chain (not just the immediate parent), so an
    # ancestor junction anywhere above the session path cannot smuggle it
    # inside the repository.
    $realParent = Get-Win32RealPath $parent
    $full = Join-Path $realParent (Split-Path -Leaf $full)
    if ($full.StartsWith($root + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase) -or ($full -ieq $root)) {
        Fail 1 "Session file must be outside the repository: $Path"
    }
    return $full
}
function Test-IsLink([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return $false }
    $item = Get-Item -LiteralPath $Path -Force
    return (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)
}
function Test-ReparsePoint([string]$Path) {
    # true for a link of any kind, a dangling one included (the attributes of the entry itself are read)
    try { return (([IO.File]::GetAttributes($Path) -band [IO.FileAttributes]::ReparsePoint) -ne 0) } catch { return $false }
}
# Lower-case hex sha256 of a regular file's content.
function Get-FileSha256([string]$Path) {
    $fs = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try {
        $sha = [Security.Cryptography.SHA256]::Create()
        try { return ([BitConverter]::ToString($sha.ComputeHash($fs))).Replace("-", "").ToLowerInvariant() } finally { $sha.Dispose() }
    } finally { $fs.Dispose() }
}
# A fingerprint (kind and content hash) that is only ever kept in memory, so that a change made to the snapshot or to
# the session file while agy ran can be noticed afterwards (reads files only, no git).
function Get-Fingerprint([string]$Path) {
    if ([IO.Directory]::Exists($Path)) { return "dir" }
    if (-not [IO.File]::Exists($Path)) { return "missing" }
    if (Test-ReparsePoint $Path) { return "link" }
    return "file " + (Get-FileSha256 $Path)
}
# Unique (exact, ordinal comparison: git reports a path with the case it has in the index, and a name that differs
# only in case is a different path for the "owned" check) and sorted in ordinal order. Callers wrap the call in @().
function Get-SortedUnique([string[]]$Items) {
    $set = New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach ($x in @($Items)) { if ($x) { [void]$set.Add($x) } }
    $arr = New-Object string[] $set.Count
    $set.CopyTo($arr)
    [Array]::Sort($arr, [StringComparer]::Ordinal)
    return $arr
}
function New-FileExclusive([string]$Path) {
    # CreateNew fails if the file already exists, so a pre-existing link at
    # this path can never be followed when we first materialize it.
    try {
        $fs = [IO.File]::Open($Path, [IO.FileMode]::CreateNew)
        $fs.Close()
    } catch {
        Fail 1 "Could not create session file exclusively: $Path"
    }
}

function Get-DirtyPaths([switch]$Throw) {
    # Use -z output so filenames with spaces/unicode are unambiguous. For rename
    # entries ("R  old\0new\0") the old path is a separate NUL field that follows.
    # Fails closed: any non-zero git exit means the caller must not proceed.
    # -Throw (used after agy ran): throws instead of leaving with exit 1, so the caller can report the failure as a
    # session update failure (exit 4).
    $raw = & git -C $root -c core.excludesFile= status --porcelain=v1 --untracked-files=all --ignore-submodules=none -z 2>$null
    if ($LASTEXITCODE -ne 0) { if ($Throw) { throw "Could not read Git status." }; Fail 1 "Could not read Git status." }
    # PowerShell's native-output capture splits on newlines, not NUL, so a
    # multi-line $raw must be rejoined with actual newlines before splitting on
    # NUL -- otherwise a NUL-adjacent newline would be silently dropped.
    $joined = ($raw -join "`n")
    $bytes = [Text.Encoding]::UTF8.GetBytes($joined)
    $text = [Text.Encoding]::UTF8.GetString($bytes)
    $fields = New-Object Collections.Generic.List[string]
    foreach ($f in ($text -split "`0")) { if ($f -ne "") { $fields.Add($f) } }
    $paths = New-Object Collections.Generic.List[string]
    $i = 0
    while ($i -lt $fields.Count) {
        $entry = $fields[$i]
        if ($entry.Length -lt 3) { $i++; continue }
        $status = $entry.Substring(0,2)
        $path = $entry.Substring(3)
        $paths.Add($path.Replace("\","/"))
        if ($status[0] -eq 'R' -or $status[1] -eq 'R') {
            $i++
            if ($i -lt $fields.Count) { $paths.Add($fields[$i].Replace("\","/")) }
        }
        $i++
    }
    return (Get-SortedUnique $paths.ToArray())
}

function Test-OwnedPathValid([string]$Path) {
    # Non-empty, relative, forward-slash, no ".." segment, not absolute.
    if ([string]::IsNullOrEmpty($Path)) { Fail 1 "Session file is invalid: empty owned entry." }
    if ($Path.StartsWith("/") -or [IO.Path]::IsPathRooted($Path)) { Fail 1 "Session file is invalid: owned entry is absolute: $Path" }
    if ($Path -match '^[A-Za-z]:') { Fail 1 "Session file is invalid: owned entry is absolute: $Path" }
    if ($Path.Contains("\")) { Fail 1 "Session file is invalid: owned entry must use forward slashes: $Path" }
    foreach ($seg in $Path -split '/') { if ($seg -eq '..') { Fail 1 "Session file is invalid: owned entry contains '..': $Path" } }
}

function Read-SessionStrict([string]$Path, [string]$ExpectedSnapshot) {
    $raw = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
    try { $obj = $raw | ConvertFrom-Json } catch { Fail 1 "Session file is invalid: not valid JSON." }
    $props = @($obj.PSObject.Properties | ForEach-Object { $_.Name })
    $dupes = @($props | Group-Object | Where-Object { $_.Count -gt 1 })
    if ($dupes.Count) { Fail 1 "Session file is invalid: duplicated field '$($dupes[0].Name)'." }
    $known = @("version","repo","snapshot","snapshot_sha256","round","owned")
    $unknown = @($props | Where-Object { $known -notcontains $_ })
    if ($unknown.Count) { Fail 1 "Session file is invalid: unknown field '$($unknown[0])'." }
    foreach ($req in @("version","repo","snapshot","round")) {
        if (-not ($props -contains $req)) { Fail 1 "Session file is invalid: missing field '$req'." }
    }
    if (-not ($props -contains "snapshot_sha256")) {
        Fail 1 "Session file is invalid: it has no snapshot_sha256 field (it was created by an older version of this script). Remove the session file and its .snapshot file by hand and start the session again: $Path"
    }
    if ($obj.version -ne 1) { Fail 1 "Session file is invalid: unsupported version." }
    if ($obj.repo -isnot [string] -or $obj.repo -ine $root) { Fail 1 "Session belongs to a different repository: $($obj.repo)" }
    if ($obj.snapshot -isnot [string] -or $obj.snapshot -ine $ExpectedSnapshot) { Fail 1 "Session file is invalid: unexpected snapshot path: $($obj.snapshot)" }
    if ($obj.snapshot_sha256 -isnot [string] -or $obj.snapshot_sha256 -cnotmatch '^[0-9a-f]{64}$') { Fail 1 "Session file is invalid: snapshot_sha256 is not a sha256 value." }
    $roundOk = $false
    if ($obj.round -is [int] -or $obj.round -is [long]) { if ([int64]$obj.round -ge 1) { $roundOk = $true } }
    if (-not $roundOk) { Fail 1 "Session file is invalid: round is not a positive integer: $($obj.round)" }
    $ownedList = @()
    if ($props -contains "owned") {
        if ($null -ne $obj.owned) { $ownedList = @($obj.owned) }
    }
    foreach ($p in $ownedList) { Test-OwnedPathValid ([string]$p) }
    return [ordered]@{ round = [int]$obj.round; owned = @($ownedList | ForEach-Object { [string]$_ }); sha = [string]$obj.snapshot_sha256 }
}

# Writes a temporary file next to the session file (exclusive create, so it is always a file this call made) and
# replaces the session file with it, so a failure never leaves a half-written session file and never removes an
# existing one. The destination must be an existing regular file (not a directory or a link); after the replace it is
# read back and must hold exactly what was written. Throws on any failure; only the temporary and backup files this
# call created are ever removed.
function Write-Session([string]$Path, [string]$Snap, [string]$SnapSha, [int]$Round, [string[]]$Owned) {
    if ($SnapSha -cnotmatch '^[0-9a-f]{64}$') { throw "invalid snapshot checksum" }
    $obj = [ordered]@{ version=1; repo=$root; snapshot=$Snap; snapshot_sha256=$SnapSha; round=$Round; owned=@($Owned) }
    $bytes = (New-Object Text.UTF8Encoding($false)).GetBytes(($obj | ConvertTo-Json -Depth 8))
    if (-not [IO.File]::Exists($Path) -or (Test-ReparsePoint $Path)) { throw "The session file is not a regular file: $Path" }
    $tmp = "$Path.tmp." + [guid]::NewGuid().ToString("N")
    $bak = "$Path.bak." + [guid]::NewGuid().ToString("N")
    $fs = [IO.File]::Open($tmp, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try {
        try { $fs.Write($bytes, 0, $bytes.Length) } finally { $fs.Dispose() }
        [IO.File]::Replace($tmp, $Path, $bak)
        try { if ([IO.File]::Exists($bak)) { [IO.File]::Delete($bak) } } catch { }
    } catch {
        try { if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) } } catch { }
        throw
    }
    if (-not [IO.File]::Exists($Path) -or (Test-ReparsePoint $Path)) { throw "The session file is not a regular file after the update: $Path" }
    $back = [IO.File]::ReadAllBytes($Path)
    if ($back.Length -ne $bytes.Length) { throw "The session file does not hold what was written: $Path" }
    for ($bi = 0; $bi -lt $bytes.Length; $bi++) { if ($back[$bi] -ne $bytes[$bi]) { throw "The session file does not hold what was written: $Path" } }
}

$lockPath = $null
$lockHeld = $false
$lockContent = ""
function Enter-SessionLock([string]$Path) {
    # Exclusive create. The lock counts as held from the moment it exists, and the exact text this run wrote is kept
    # in memory: Exit-SessionLock removes the file only when it still holds exactly that text.
    $script:lockPath = "$Path.lock"
    $fs = $null
    try {
        $fs = [IO.File]::Open($script:lockPath, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    } catch {
        $info = ""
        if ([IO.File]::Exists($script:lockPath)) {
            try { $info = ([IO.File]::ReadAllText($script:lockPath, (New-Object Text.UTF8Encoding($false)))) -replace "[\r\n]+", " " } catch { }
        }
        Fail 1 "Session is locked by another run (lock: $($script:lockPath), $($info.Trim())). Remove the lock file manually if that run is no longer active."
    }
    $script:lockHeld = $true
    try {
        try {
            $iso = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
            $script:lockContent = "pid=$PID time=$iso token=$([guid]::NewGuid().ToString('N'))`n"
            $lockBytes = (New-Object Text.UTF8Encoding($false)).GetBytes($script:lockContent)
            $fs.Write($lockBytes, 0, $lockBytes.Length)
        } finally { $fs.Dispose() }
    } catch {
        # the content could not be written: the empty lock this run just created is removed again
        $script:lockHeld = $false
        try { Remove-Item -LiteralPath $script:lockPath -Force -ErrorAction Stop } catch { }
        Fail 1 "Unable to write the session lock: $($script:lockPath)"
    }
}
function Exit-SessionLock {
    if ($script:lockHeld) {
        $script:lockHeld = $false
        # only a lock whose whole content is exactly what this run wrote is removed; anything else is left in place
        $cur = ""
        try {
            if ([IO.File]::Exists($script:lockPath) -and -not (Test-ReparsePoint $script:lockPath)) {
                $cur = [IO.File]::ReadAllText($script:lockPath, (New-Object Text.UTF8Encoding($false)))
            }
        } catch { $cur = "" }
        if ($script:lockContent -and $cur -ceq $script:lockContent) {
            try { Remove-Item -LiteralPath $script:lockPath -Force -ErrorAction Stop }
            catch { [Console]::Error.WriteLine("ANTIGRAVITY: warning: failed to remove the session lock: $($script:lockPath)") }
        } else {
            [Console]::Error.WriteLine("ANTIGRAVITY: warning: the session lock was changed during the run and is left in place: $($script:lockPath)")
        }
    }
}

if ($Session) {
    $sessionPath = Get-SessionPath $Session
    $snapshotSidecar = "$sessionPath.snapshot"
    # Refuse if either path already exists as a link: following it could write
    # session data through an attacker-controlled link.
    if (Test-IsLink $sessionPath) { Fail 1 "Session file must not be a link." }
    if (Test-IsLink $snapshotSidecar) { Fail 1 "Session file must not be a link." }
}

if ($CloseSession) {
    Enter-SessionLock $sessionPath
    try {
        if (-not (Test-Path -LiteralPath $sessionPath -PathType Leaf)) { Fail 1 "Session file not found: $Session" }
        # only a valid session of this repository is removed (nothing is deleted when the file is something else)
        $closeParsed = Read-SessionStrict $sessionPath $snapshotSidecar
        if ([IO.File]::Exists($snapshotSidecar) -or [IO.Directory]::Exists($snapshotSidecar) -or (Test-ReparsePoint $snapshotSidecar)) {
            if (-not [IO.File]::Exists($snapshotSidecar) -or (Test-ReparsePoint $snapshotSidecar)) {
                Fail 1 "Session snapshot is not a regular file, nothing was removed (inspect the files and remove them by hand): $snapshotSidecar"
            }
            # only the file this session recorded is deleted: any other content is left in place and nothing is removed
            try { $closeSha = Get-FileSha256 $snapshotSidecar } catch { Fail 1 "Unable to read the session snapshot, nothing was removed (inspect the files and remove them by hand): $snapshotSidecar" }
            if ($closeSha -cne $closeParsed.sha) {
                Fail 1 "Session snapshot does not match the checksum recorded in the session file, nothing was removed (inspect the files and remove them by hand): $snapshotSidecar"
            }
            # the snapshot goes first and the session file last, so a failed close can be repeated with the same command
            try { Remove-Item -LiteralPath $snapshotSidecar -Force -ErrorAction Stop } catch { Fail 1 "Unable to remove the session snapshot: $snapshotSidecar" }
        } else {
            [Console]::Error.WriteLine("ANTIGRAVITY: the session snapshot was already missing: $snapshotSidecar")
        }
        try { Remove-Item -LiteralPath $sessionPath -Force -ErrorAction Stop } catch { Fail 1 "Unable to remove the session file: $sessionPath" }
        Write-Output "[ANTIGRAVITY_SESSION] closed path=$sessionPath"
        exit 0
    } finally { Exit-SessionLock }
}

if ($Session) { Enter-SessionLock $sessionPath }

$isContinuation = $false
$owned = @()
$round = 1

try {
    if ($Session -and (Test-Path -LiteralPath $sessionPath -PathType Leaf)) {
        $isContinuation = $true
        $parsed = Read-SessionStrict $sessionPath $snapshotSidecar
        $snapshot = $snapshotSidecar
        # the sidecar is identified by its content, not only by its name
        if (-not [IO.File]::Exists($snapshot) -and -not [IO.Directory]::Exists($snapshot) -and -not (Test-ReparsePoint $snapshot)) { Fail 1 "Session snapshot not found: $snapshot" }
        if (-not [IO.File]::Exists($snapshot) -or (Test-ReparsePoint $snapshot)) { Fail 1 "Session snapshot is not a regular file: $snapshot" }
        try { $gotSha = Get-FileSha256 $snapshot } catch { Fail 1 "Unable to read the session snapshot: $snapshot" }
        if ($gotSha -cne $parsed.sha) { Fail 1 "Session snapshot does not match the checksum recorded in the session file (it was replaced or modified): $snapshot . The session cannot be continued (-CloseSession refuses it too); inspect the files and remove them by hand." }
        $snapSha = $parsed.sha
        # Verify the sidecar snapshot's own repo field matches before using it.
        $snapObj = Get-Content -LiteralPath $snapshot -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($snapObj.repo -and ($snapObj.repo -ine $root)) { Fail 1 "Session snapshot belongs to a different repository: $($snapObj.repo)" }
        $owned = @($parsed.owned)
        $round = [int]$parsed.round + 1
        $dirtyNow = Get-DirtyPaths
        # exact (case-sensitive) comparison: git reports a path with the case it has in the index
        $ownedSet = New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
        foreach ($p in $owned) { [void]$ownedSet.Add($p) }
        $outside = @($dirtyNow | Where-Object { -not $ownedSet.Contains($_) })
        if ($outside.Count) {
            if (-not $AdoptChanges) {
                Fail 1 "Working tree has changes outside this delegation session: $(Join-Display $outside)"
            }
            $owned = @(Get-SortedUnique @($owned + $outside))
            Write-Output "[ANTIGRAVITY_SESSION] adopted=$($outside.Count) paths=$(Join-Display $outside)"
            [Console]::Error.WriteLine("ANTIGRAVITY: adopted=$(Join-Display $outside)")
        }
    } else {
        if ($AdoptChanges) { Fail 1 "-AdoptChanges is only valid when continuing a session." }
        $dirty = & git -C $root -c core.excludesFile= status --porcelain=v1 --untracked-files=all --ignore-submodules=none
        if ($LASTEXITCODE -ne 0) { Fail 1 "Could not read Git status" }
        if ($dirty) { Fail 1 "Working tree is not clean. Commit or stash changes before delegation." }
        if ($Session) {
            $snapshot = $snapshotSidecar
            # antigravity-verify.ps1 would silently overwrite an existing file
            # (including a pre-existing link) at -Snapshot, so refuse here first.
            if (Test-Path -LiteralPath $snapshot) { Fail 1 "Session snapshot already exists: $snapshot" }
        } else {
            $snapshot = Join-Path $env:TEMP ("antigravity-verify-" + [guid]::NewGuid().ToString("N") + ".json")
        }
        & powershell -NoProfile -ExecutionPolicy Bypass -File $verify snapshot -Repo $root -Snapshot $snapshot | Out-Null
        if ($LASTEXITCODE -ne 0) { Fail $LASTEXITCODE "Could not create pre-execution snapshot." }
        if ($Session) {
            New-FileExclusive $sessionPath
            # the checksum of the snapshot is recorded once, in round 1, and written again by every later round: the
            # next round refuses to run when the sidecar no longer matches it
            try {
                $snapSha = Get-FileSha256 $snapshot
                Write-Session $sessionPath $snapshot $snapSha 1 @()
            } catch {
                # both files were created by this run a moment ago: take them back so no half-made session is left
                Remove-Item -LiteralPath $sessionPath,$snapshot -Force -ErrorAction SilentlyContinue
                Fail 1 "Could not write the session file: $sessionPath"
            }
        }
    }

    $promptFile = Join-Path $env:TEMP ("antigravity-prompt-" + [guid]::NewGuid().ToString("N") + ".txt")
    $spec = Get-Content -LiteralPath $SpecFile -Raw -Encoding UTF8
    $safety = Get-Content -LiteralPath (Join-Path $PSScriptRoot "antigravity-implement-safety.txt") -Raw -Encoding UTF8
    # Opt-in command execution (issue #34). The wrapper validates the commands and the environment key
    # (ANTIGRAVITY_ALLOW_DANGEROUS=1) and rejects before starting agy; this block only forwards the options
    # and tells the agent what is allowed. -AllowCommand goes to the wrapper through a temporary file, because
    # Windows PowerShell 5.1 does not pass embedded double quotes through a native call intact. A value the
    # wrapper has to reject anyway (empty, control characters, missing file) is forwarded unchanged.
    $addendum = ""
    if ($allowForPrompt.Count -or $DangerouslySkipPermissions) {
        $addLines = @('## 実行許可の追記(この呼び出しのみ。第 6 項の例外)')
        if ($DangerouslySkipPermissions) { $addLines += '呼び出し元の明示的な指示により、この呼び出しではシェルコマンドの実行が承認なしで許可されている。' }
        if ($allowForPrompt.Count) {
            $addLines += '呼び出し元の明示的な指示により、この呼び出しでは次のコマンドの実行が許可されている(完全一致のみ。引数や形を変えたものは拒否される)。'
            foreach ($c in $allowForPrompt) { $addLines += "- $c" }
        }
        $addLines += '許可されたコマンドは、依頼の検証に必要な範囲でだけ実行する。実行した場合は結果を報告し、実行しなかった・できなかったものは `### Verification Plan` に書く。'
        $addLines += '第 1〜4 項の制約(対象リポジトリ外の変更、`.git`・認証情報・`.env` の変更、破壊的 Git 操作、commit、push、PR 作成、外部への送信、依存追加)は変わらない。許可されたコマンドの実行を口実にこれらを行わない。'
        $addendum = ($addLines -join "`n")
    }
    $promptText = if ($addendum) { "$safety`n`n$addendum`n`n---`n`n$spec" } else { "$safety`n`n---`n`n$spec" }
    [IO.File]::WriteAllText($promptFile, $promptText, (New-Object Text.UTF8Encoding($false)))
    try {
        $procArgs = @("-PromptFile",$promptFile,"-WorkDir",$root,"-Timeout",[string]$Timeout,"-AgentMode","accept-edits")
        $procArgs += $allowArgs
        if ($Attachment) { $procArgs += @("-Attachment", $Attachment) }
        if ($AttachmentList) { $procArgs += @("-AttachmentList", $AttachmentList) }
        if ($Model) { $procArgs += @("-Model",$Model) }
        # Do not capture the wrapper output: it is emitted as soon as the wrapper
        # finishes, so the agent's report precedes the verification log (same
        # order as antigravity-implement.sh).
        # Git execution guard (every run, every session round): record .git/config, config.worktree and
        # hooks/* now (agy has not started), and compare them again right after agy, before any git command.
        # A failure to record (before) stops without starting agy: exit 7 [ANTIGRAVITY_GIT_GUARD_FAILED].
        # A failure to compare (after) is treated as a change: exit 6 [ANTIGRAVITY_GIT_CONFIG_CHANGED].
        try { $guardBefore = Get-GitGuardState $root }
        catch {
            [Console]::Error.WriteLine("ANTIGRAVITY: git guard: cannot record the Git control files: $($_.Exception.Message)")
            Write-Output "[ANTIGRAVITY_GIT_GUARD_FAILED] The state of the files that control Git execution could not be recorded, so agy was not started and no further git command was run. $($_.Exception.Message)"
            exit 7
        }
        # Fingerprints (kind and content hash), kept only in memory, of what the verification and the session depend
        # on and agy could reach: the snapshot used for the check (a plain run's temporary snapshot too) and, in a
        # session, the session file. A location outside the repository is not a protection by itself (agy's sandbox
        # may allow it), so a change made during the run is detected afterwards, before the check.
        try {
            $fpSnapBefore = Get-Fingerprint $snapshot
            if ($Session) { $fpSessBefore = Get-Fingerprint $sessionPath }
        } catch { Fail 1 "Unable to fingerprint the snapshot or the session file." }
        & powershell -NoProfile -ExecutionPolicy Bypass -File $wrapper @procArgs
        $code = $LASTEXITCODE
        try { $guardChanges = @(Compare-GitGuardState $guardBefore (Get-GitGuardState $root)) }
        catch { $guardChanges = @("unverifiable: $($_.Exception.Message)") }
        if ($guardChanges.Count) {
            foreach ($c in $guardChanges) { [Console]::Error.WriteLine("ANTIGRAVITY: git guard: $c") }
            Write-Output "[ANTIGRAVITY_GIT_CONFIG_CHANGED] Files that control Git execution changed during the run, so no git command was run (no verification, no session update; the working tree was left as is). Changed: $($guardChanges -join '; ')"
            exit 6
        }

        # Did agy touch the snapshot or the session file? (reads files only, no git command)
        $snapChanged = $false
        $sessChanged = $false
        try { $fpSnapAfter = Get-Fingerprint $snapshot } catch { $fpSnapAfter = "unreadable" }
        if ($fpSnapAfter -cne $fpSnapBefore) { $snapChanged = $true }
        if ($Session) {
            try { $fpSessAfter = Get-Fingerprint $sessionPath } catch { $fpSessAfter = "unreadable" }
            if ($fpSessAfter -cne $fpSessBefore) { $sessChanged = $true }
        }

        if ($snapChanged) {
            # the snapshot is the reference of the check: a changed one is not trusted, so nothing is compared with it
            Write-Output "[ANTIGRAVITY_VERIFY_ERROR] The snapshot changed during the run; verification was not performed."
            $verifyCode = 1
        } else {
            & powershell -NoProfile -ExecutionPolicy Bypass -File $verify check -Repo $root -Snapshot $snapshot
            $verifyCode = $LASTEXITCODE
        }

        # Failure ordering precedence (most severe first):
        #   1. session write failure -> exit 4, reporting the wrapper/verify codes too
        #   2. verify (check) failure -> its own exit code
        #   3. wrapper failure -> its own exit code
        #   4. success -> exit 0
        # A session is not updated when the snapshot or the session file changed during the run: the snapshot is the
        # reference of every later round, so a session on a changed snapshot must not go on, and a session file that
        # agy wrote is not written over.
        $sessionWriteFailed = $false
        $sessionFailReason = "the session file could not be written"
        if ($Session) {
            if ($snapChanged) { $sessionWriteFailed = $true; $sessionFailReason = "the snapshot changed during the run" }
            elseif ($sessChanged) { $sessionWriteFailed = $true; $sessionFailReason = "the session file changed during the run" }
            else {
                $finalDirty = $null
                try { $finalDirty = @(Get-DirtyPaths -Throw) } catch { $sessionWriteFailed = $true; $sessionFailReason = "Could not read Git status." }
                if (-not $sessionWriteFailed) { $newOwned = @(Get-SortedUnique @($owned + $finalDirty)) }
                if (-not $sessionWriteFailed) { try {
                    Write-Session $sessionPath $snapshot $snapSha $round $newOwned
                    Write-Output "[ANTIGRAVITY_SESSION] round=$round owned=$($newOwned.Count) path=$sessionPath"
                    [Console]::Error.WriteLine("ANTIGRAVITY: owned=$(Join-Display $newOwned)")
                } catch { $sessionWriteFailed = $true } }
            }
        }

        if ($sessionWriteFailed) {
            [Console]::Error.WriteLine("[ANTIGRAVITY_IMPLEMENT_ERROR] Could not update session file $sessionPath (wrapper_exit=$code verify_exit=$verifyCode): $sessionFailReason")
            exit 4
        }
        if ($verifyCode -ne 0) { Fail $verifyCode "Post-execution verification failed. Changes were not rolled back." }
        if ($code -ne 0) { Fail $code "Antigravity run failed with exit code $code. See the wrapper output above." }
    } finally {
        if (-not $Session) {
            Remove-Item -LiteralPath $snapshot -Force -ErrorAction SilentlyContinue
        }
        Remove-Item -LiteralPath $promptFile -Force -ErrorAction SilentlyContinue
        if ($allowTemp) { Remove-Item -LiteralPath $allowTemp -Force -ErrorAction SilentlyContinue }
    }
} finally {
    Exit-SessionLock
}
