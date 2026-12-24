$ErrorActionPreference='Stop'
foreach ($p in 'Desktop','WiFi','Register','Data','Full') {
    & "$PSScriptRoot/Haotian.ps1" -Mode Check -Profile $p
    if ($LASTEXITCODE -ne 0) { exit 1 }
}
Write-Host 'All 5 profiles verified. No USB commands issued.'
