param(
    [string]$Branch = ''
)
$ErrorActionPreference='Stop'
Set-Location -LiteralPath $PSScriptRoot
$repo='soundmidsummer-cloud/haotian-hakios'
$rev=(Get-Content -LiteralPath revision.txt -Raw).Trim()
if ($rev -notmatch '^[a-f0-9]{40}$') { throw 'Bad revision.txt' }
if (!$Branch -and (Test-Path -LiteralPath branch.txt -PathType Leaf)) {
    $b=Get-Content -LiteralPath branch.txt -Raw
    if ($b) { $Branch=$b.Trim() }
}
if (!(Get-Command gh.exe -CommandType Application -ErrorAction SilentlyContinue)) { throw 'Install GitHub CLI from https://cli.github.com/ and reopen the terminal.' }
if (!(Get-Command wsl.exe -CommandType Application -ErrorAction SilentlyContinue)) { throw 'Install WSL Ubuntu with Python 3 first.' }
& wsl.exe --exec bash -c 'command -v python3 && command -v sha256sum && test -f build/local.sh'
if ($LASTEXITCODE) { throw 'Open a local Windows folder. Install WSL Ubuntu with Python 3 first.' }
& gh.exe auth status --hostname github.com
if ($LASTEXITCODE) { throw 'Run gh auth login for github.com first.' }
$listArgs=@('run','list','--repo',$repo,'--workflow','kernel-macos.yml','--commit',$rev,'--limit','50','--json','databaseId,headSha,workflowName,status,conclusion,event,headBranch')
if ($Branch) { $listArgs += @('--branch',$Branch) }
$raw=& gh.exe @listArgs
if ($LASTEXITCODE) { throw 'Cannot query GitHub Actions' }
$runs=@(($raw -join "`n" | ConvertFrom-Json) | ForEach-Object { $_ })
$candidates=@($runs | Where-Object {
    $_.headSha -eq $rev -and $_.workflowName -eq 'kernel' -and
    (!$Branch -or $_.headBranch -eq $Branch) -and
    $_.event -in 'push','workflow_dispatch' -and $_.conclusion -eq 'success'
} | Sort-Object @{ Expression = { if ($_.headBranch -eq 'main') { 0 } else { 1 } }; Ascending = $true }, @{ Expression = { $_.databaseId }; Descending = $true })
# A successful arm64 or older kernel-only run may lack the arm64e Metal artifact.
$matched=$null
foreach ($run in $candidates) {
    $names=@(& gh.exe api "repos/$repo/actions/runs/$($run.databaseId)/artifacts?per_page=100" --paginate --jq '.artifacts[] | select(.expired == false) | .name')
    if ($LASTEXITCODE) { throw 'Cannot check artifact availability' }
    if ($names -contains "haotian-kernel-$rev" -and $names -contains "haotian-annibale-metal-arm64e-$rev") {
        $matched=$run
        break
    }
}
if (!$matched) {
    $runs | Format-Table databaseId,headBranch,workflowName,status,conclusion
    $scope=if ($Branch) { "branch '$Branch'" } else { 'any branch' }
    throw "No successful arm64e kernel run with both artifacts for $rev ($scope). Check https://github.com/$repo/actions/workflows/kernel-macos.yml"
}
$id=$matched.databaseId
Write-Host "$($matched.headBranch) revision $rev, kernel + Metal run $id"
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
