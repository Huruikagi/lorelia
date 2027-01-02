#requires -Version 7.3
# Windows -> Mac. Send source files only, including edits that have not yet been committed.
[CmdletBinding()]
param(
    [ValidateSet('check','preflight','sign','validate','upload','status','distribute')]
    [string]$Action = 'check',
    [switch]$Committed,
    [switch]$Debrief,
    [ValidatePattern('^[0-9]+\.[0-9]+\.[0-9]+\z')][string]$Version,
    [ValidateRange(1,2147483647)][int]$Build
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
Push-Location (Join-Path $PSScriptRoot '..')
try {
    $options = @('-o','BatchMode=yes','-o','ConnectTimeout=8','-o','ForwardAgent=no','-o','StrictHostKeyChecking=yes')
    $head = git rev-parse HEAD
    $Action = $Action.ToLowerInvariant()
    $unlockFile = Join-Path $HOME 'Lorelia-Signing/iOS-Distribution/mac-keychain.dpapi'
    $unlock = $Action -in @('preflight','sign','validate','upload') -and (Test-Path -LiteralPath $unlockFile)
    if ($Action -eq 'preflight' -and $unlock) {
        if ((git branch --show-current) -ne 'main') { throw 'Use the trusted main branch for preflight.' }
        $Committed = $true
    }
    if ($Action -notin @('check','preflight')) {
        if (-not $Version -or -not $Build) { throw 'Specify -Version and -Build.' }
        if ((git branch --show-current) -ne 'main' -or (git status --porcelain)) { throw 'Use a clean main branch.' }
        $upstream = git ls-remote --exit-code origin refs/heads/main
        if (($upstream -split '\s+')[0] -ne $head) { throw 'Local HEAD differs from origin/main.' }
        $Committed = $true
    }
    $archive = Join-Path (Get-Location) 'target/mac-source.tar'
    New-Item -ItemType Directory -Force -Path target | Out-Null
    $paths = @('Cargo.toml','Cargo.lock','core','ios')
    if ($Committed) {
        $files = git ls-tree -r --name-only $head -- @paths
    } else {
        $files = git ls-files --cached --others --exclude-standard -- @paths
        $files = $files | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf }
    }
    $source = $files | Where-Object {
        $_ -cmatch '^(Cargo\.(toml|lock)|core/[\w./-]+\.(rs|sql|svg\.in)|ios/((App|Tests)/[\w./-]+\.swift|Background\.plist|project\.yml|icon\.swift|prepare(-core)?\.sh|mac-(check|release)\.sh|distribution\.sh|(verify-build|mac-keychain)\.py|sign\.sh|upload\.sh|internal-test(\.spec)?\.mjs))$'
    }
    if ($Committed) {
        git archive --format=tar "--output=$archive" $head -- @source
    } else {
        foreach ($path in $source) {
            if ((Get-Item -LiteralPath $path).LinkType) { throw "Unexpected link: $path" }
        }
        tar -cf $archive -- @source
    }
    $digest = (Get-FileHash -Algorithm SHA256 -LiteralPath $archive).Hash.ToLowerInvariant()
    $mode = if ($Committed) { 'commit' } else { 'working tree' }
    Write-Host "Checking $mode at $head ($digest)"
    $remote = ssh @options lorelia-ios 'set -eu; umask 077; cd "$HOME"; mkdir -p Library/Caches/lorelia-ios; mktemp -d Library/Caches/lorelia-ios/check.XXXXXXXX'
    if ($remote -isnot [string] -or $remote -cnotmatch '^Library/Caches/lorelia-ios/check\.[a-zA-Z0-9]{8}$') { throw 'Unexpected Mac workspace' }
    Write-Host "Mac workspace: $remote"
    scp @options -q $archive "lorelia-ios:$remote/source.tar"
    $task = if ($Action -eq 'check') { 'bash ios/mac-check.sh' }
            elseif ($Action -eq 'preflight') { 'bash ios/mac-release.sh preflight' }
            else { "bash ios/mac-release.sh $Action $Version $Build" }
    $feature = if ($Debrief) { 'LORELIA_DEBRIEF' } else { '' }
    $task = "env LORELIA_FEATURES=$feature $task"
    $command = @'
set -eu
umask 077
cd "$HOME/__WORK__"
echo "__HASH__  source.tar" | shasum -a 256 -c -
tar -xf source.tar
mkdir -p ../cargo-target
ln -s ../cargo-target target
caffeinate -i __TASK__
# Keep the screenshots and shared Cargo cache, not a new Xcode build tree per run.
if [[ -d ios/DerivedData/previews && "$PWD" == "$HOME/__WORK__" ]]; then
    mv ios/DerivedData/previews ./previews
    rm -rf ios/Generated ios/DerivedData
fi
'@
    $remoteCommand = ($command.Replace('__WORK__',$remote).Replace('__HASH__',$digest).Replace('__TASK__',$task).Replace("`r",''))
    if ($unlock) {
        $secret = [Security.Cryptography.ProtectedData]::Unprotect(
            [IO.File]::ReadAllBytes($unlockFile), $null, [Security.Cryptography.DataProtectionScope]::CurrentUser)
        try {
            [Convert]::ToHexString($secret) | ssh @options lorelia-ios $remoteCommand
        } finally {
            [Array]::Clear($secret,0,$secret.Length)
        }
    } else {
        ssh @options lorelia-ios $remoteCommand
    }
    if ($Action -in @('check','sign','validate','upload')) { Write-Host "Mac previews: $remote/previews" }
} finally {
    Pop-Location
}
