$ErrorActionPreference='Stop'
Set-Location -LiteralPath $PSScriptRoot
$repo='soundmidsummer-cloud/haotian-hakios'
$rev=(Get-Content -LiteralPath revision.txt -Raw).Trim()
if ($rev -notmatch '^[a-f0-9]{40}$') { throw 'Bad revision.txt' }
Get-Command gh.exe,wsl.exe -CommandType Application | Out-Null
& wsl.exe --exec bash -c 'command -v python3 && command -v sha256sum && test -f build/local.sh'
if ($LASTEXITCODE) { throw 'Open a local Windows folder. Install WSL Ubuntu with Python 3 first.' }
& gh.exe auth status --hostname github.com
if ($LASTEXITCODE) { throw 'Run gh auth login for github.com first.' }
$raw=& gh.exe run list --repo $repo --commit $rev --limit 50 --json databaseId,headSha,workflowName,status,conclusion,event,headBranch
if ($LASTEXITCODE) { throw 'Cannot query GitHub Actions' }
$runs=($raw -join "`n" | ConvertFrom-Json)
$run=$runs | Where-Object { $_.headSha -eq $rev -and $_.workflowName -eq 'kernel' -and $_.headBranch -eq 'haotian/dada-network' -and $_.event -in 'push','workflow_dispatch' -and $_.conclusion -eq 'success' } | Select-Object -First 1
if (!$run) {
    $runs | Format-Table databaseId,workflowName,status,conclusion
    throw "No successful kernel run for $rev. Check https://github.com/$repo/actions and retry after completion."
}
$id=$run.databaseId
Write-Host "Same revision $rev, run $id"
$tmp=Join-Path $PSScriptRoot ('stage-'+[guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp | Out-Null
try {
    foreach ($pair in @{'kernel'='kernel';'metal'='annibale-metal-arm64e'}.GetEnumerator()) {
        & gh.exe run download $id --repo $repo --name "haotian-$($pair.Value)-$rev" --dir (Join-Path $tmp $pair.Key)
        if ($LASTEXITCODE) { throw 'Artifact download failed. Check permissions and expiry.' }
    }
    if (Test-Path -LiteralPath READY) { Remove-Item -LiteralPath READY }
    & wsl.exe --exec bash build/local.sh ([IO.Path]::GetFileName($tmp))
    if ($LASTEXITCODE) { throw 'Local packaging failed' }
    & "$PSScriptRoot/Verify.ps1"
    if ($LASTEXITCODE) { throw 'Verification failed' }
} finally { Remove-Item -LiteralPath $tmp -Recurse -Force }
