param(
    [ValidateSet('Boot','Capture','Analyze','Check')][string]$Mode='Boot',
    [ValidateSet('Desktop','WiFi','Register','Data','Full')][string]$Profile='Desktop', [string]$Log,
    [ValidateRange(1,1800)][int]$Seconds=180
)
$ErrorActionPreference='Stop'
$uefi='UEFI000001'
$dir=Join-Path $PSScriptRoot ('logs/'+(Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
New-Item -ItemType Directory -Path $dir -Force | Out-Null
$summary=Join-Path $dir 'wifi-report.txt'
function Note([string]$Text) {
    Write-Host $Text
    Add-Content -LiteralPath (Join-Path $dir 'session.txt') -Value $Text -Encoding UTF8
}
function Pick-File([string]$Path,[string]$Name) {
    if (!$Path) { $Path=Join-Path $PSScriptRoot $Name }
    if (!(Test-Path -LiteralPath $Path -PathType Leaf)) {
        Add-Type -AssemblyName System.Windows.Forms
        $box=New-Object System.Windows.Forms.OpenFileDialog
        $box.Title="选择 $Name"
        $box.Filter="文件|*$([IO.Path]::GetExtension($Name))|所有文件|*.*"
        if ($box.ShowDialog().ToString() -ne 'OK') { throw '已取消选择' }
        $Path=$box.FileName
    }
    return (Get-Item -LiteralPath $Path).FullName
}
function Find-Tool([string]$Name) {
    foreach ($base in @("$PSScriptRoot/platform-tools",$PSScriptRoot,"$env:LOCALAPPDATA/Android/Sdk/platform-tools")) {
        $file=Join-Path $base "$Name.exe"
        if (Test-Path -LiteralPath $file -PathType Leaf) { return $file }
    }
    $app=Get-Command "$Name.exe" -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (!$app) { throw "缺少 $Name.exe。请解压官方 Android platform-tools 到工具目录。" }
    return $app.Source
}
function Run-Tool([string]$Exe,[string[]]$Argv,[int]$Limit=25) {
    $p=New-Object Diagnostics.Process
    $p.StartInfo.FileName=$Exe
    $p.StartInfo.Arguments=($Argv | ForEach-Object {
        if ($_ -match '["\r\n]') { throw '参数含非法字符' }
        '"'+$_+'"'
    }) -join ' '
    $p.StartInfo.UseShellExecute=$false
    $p.StartInfo.CreateNoWindow=$true
    $p.StartInfo.RedirectStandardOutput=$true
    $p.StartInfo.RedirectStandardError=$true
    $p.StartInfo.StandardOutputEncoding=[Text.Encoding]::UTF8
    $p.StartInfo.StandardErrorEncoding=[Text.Encoding]::UTF8
    try {
        [void]$p.Start()
        $out=$p.StandardOutput.ReadToEndAsync()
        $err=$p.StandardError.ReadToEndAsync()
        if (!$p.WaitForExit($Limit*1000)) {
            try { $p.Kill() } catch {}
            throw "$($Argv[0]) 命令超时，已停止等待。请检查设备状态。"
        }
        $text=$out.Result+[Environment]::NewLine+$err.Result
        if ($p.ExitCode -ne 0) { throw "$([IO.Path]::GetFileName($Exe)) 失败 $text" }
        return $text.Trim()
    } finally { $p.Dispose() }
}
function Get-AdbList {
    $s=Run-Tool $adb @('devices')
    foreach ($m in [regex]::Matches($s,'(?m)^([^\s]+)[ \t]+(device|offline|unauthorized|recovery|sideload|bootloader|rescue)\b')) {
        [pscustomobject]@{ID=$m.Groups[1].Value;State=$m.Groups[2].Value}
    }
}
function Get-FastList {
    $s=Run-Tool $fb @('devices')
    foreach ($m in [regex]::Matches($s,'(?m)^([^\s]+)\s+fastboot\b')) { $m.Groups[1].Value }
}
function Read-Loader([string]$Command) { Run-Tool $adb @('-s',$uefi,'shell',$Command) }
function Check-Files {
    foreach ($file in @($Image,$Payload)) {
        $hash=(Get-FileHash -Algorithm SHA256 -LiteralPath $file).Hash
        Note "$([IO.Path]::GetFileName($file)) SHA256 $hash"
        if (Test-Path -LiteralPath "$file.sha256") {
            $expected=((Get-Content -LiteralPath "$file.sha256" -TotalCount 1).Trim() -split '\s+')[0]
            if ($expected -ne $hash) { throw 'SHA256 校验失败，已停止。' }
        } else { throw '缺少 SHA256 文件。请重新准备。' }
    }
    if ((Get-Item -LiteralPath $Image).Length -lt 4096) { throw '镜像长度异常' }
    $stream=[IO.File]::OpenRead($Image)
    try {
        $b=New-Object byte[] 8
        if ($stream.Read($b,0,8) -ne 8 -or [Text.Encoding]::ASCII.GetString($b) -cne 'ANDROID!') { throw '启动镜像头错误' }
    } finally { $stream.Dispose() }
    $r=[IO.BinaryReader]::new([IO.File]::OpenRead($Payload))
    try {
        if ($r.ReadUInt32() -ne 0x50554e58) { throw '载荷不是 XNUP' }
        $cmd=""
        $end=8L+$r.ReadUInt32()
        if ($end -ne $r.BaseStream.Length -or $end -gt 0x3fff000) { throw 'XNUP 被截断' }
        $entries=@{}
        while ($r.BaseStream.Position+24 -le $end) {
            $key=[Text.Encoding]::ASCII.GetString($r.ReadBytes(16)).TrimEnd([char]0)
            $n=[long]$r.ReadUInt32()
            [void]$r.ReadUInt32()
            if (!$key) { break }
            $next=$r.BaseStream.Position+$n+((16-$n%16)%16)
            if ($next -gt $end -or $entries.ContainsKey($key)) { throw 'XNUP 条目异常' }
            $entries[$key]=$n
            if ($key -eq 'cmdline') {
                if ($n -gt 16384) { throw '启动参数过长' }
                $cmd=[Text.Encoding]::UTF8.GetString($r.ReadBytes([int]$n)).TrimEnd([char]0)
            }
            $r.BaseStream.Position=$next
        }
        foreach ($key in @('loader.efi','usb-driver','kernel','ramdisk','identity','cmdline')) {
            if (!$entries[$key]) { throw "Phase 8 XNUP 缺少 $key" }
        }
        $wifi=if ($Profile -in 'WiFi','Full') {4} else {0}
        $cell=if ($Profile -in 'Register','Data','Full') {1} else {0}
        $keys=@{}
        foreach ($token in ($cmd -split '\s+')) {
            $parts=$token -split '=',2
            if ($parts.Length -ne 2) { continue }
            if ($keys.ContainsKey($parts[0])) { throw "重复参数 $token" }
            $keys[$parts[0]]=$parts[1]
        }
        foreach ($want in ("cpus=7 root_apfs=ufs_darwin2 metal=2 adreno8=14 gpu_coherent=1 dpu_flip=1 dpu_scale=1 cs35l43=5 adsp_sm8750=1 audio_sm8750=1 thermal=2 th_boot_grace=0 th_critical=950 wifi_sm8750=$wifi modem_sm8750=$cell" -split ' ')) {
            $k,$v=$want -split '=',2
            if ($keys[$k] -ne $v) { throw "配置不符 $want" }
        }
        if ($Profile -eq 'Register') {
            if ($keys['modem_sm8750_noipa'] -ne '1') { throw '注册模式错误' }
        } elseif ($keys.ContainsKey('modem_sm8750_noipa')) { throw '蜂窝参数冲突' }
        Note "$Profile Metal2 + ADSP + Haptics, Wi-Fi=$wifi, modem=$cell"
        Note "XNUP 结构通过。启动指令 $startCmd"
    } finally { $r.Dispose() }
}
function Boot-Phone {
    $fast=@(Get-FastList)
    $devices=@(Get-AdbList)
    if (($fast.Count+$devices.Count) -ne 1) { throw '请只连接一台手机，检查 USB 驱动和调试授权。' }
    if (!$fast.Count) {
        $d=$devices[0]
        if ($d.ID -eq $uefi) { throw 'UEFI 已在线。若系统正在运行，请使用 6-Capture.cmd。' }
        if ($d.State -ne 'device') { throw '请解锁手机并允许 USB 调试，或先手动进入 Fastboot。' }
        $model=Run-Tool $adb @('-s',$d.ID,'shell','getprop','ro.product.device')
        if ($model -ne 'haotian') { throw 'Android 机型不是 haotian，已停止。' }
        Note 'Android 已确认 haotian，正在进入 Bootloader。'
        [void](Run-Tool $adb @('-s',$d.ID,'reboot','bootloader'))
        $until=(Get-Date).AddSeconds(75)
        do { Start-Sleep 2; $fast=@(Get-FastList) } until ($fast.Count -or (Get-Date) -gt $until)
        if ($fast.Count -ne 1 -or $fast[0] -cne $d.ID) { throw '未找到同序列号的 Fastboot 设备。请检查驱动，在手机已处于 Fastboot 时重新运行。' }
    }
    $id=$fast[0]
    $product=Run-Tool $fb @('-s',$id,'getvar','product')
    if ($product -notmatch '(?im)^\s*(?:\(bootloader\)\s*)?product:\s*haotian\s*$') { throw "Fastboot 机型检查未通过 $product" }
    Note '已确认 haotian，正在 fastboot boot 临时启动。'
    Note (Run-Tool $fb @('-s',$id,'boot',$Image) 120)
    $until=(Get-Date).AddSeconds(90)
    do {
        Start-Sleep 2
        $list=@(Get-AdbList)
        if ($list.Count -gt 1) { throw '检测到多台设备，停止推送。' }
        if ($list.Count -eq 1 -and $list[0].ID -ceq $uefi -and $list[0].State -eq 'device') { break }
        if ((Get-Date) -gt $until) { throw '未等到 UEFI000001。检查 Windows ADB 驱动以及镜像是否支持常驻 ADB。' }
    } while ($true)
    $help=Read-Loader 'help'
    if ($help -notmatch 'adb push' -or $help -notmatch 'start') { throw '无法识别 ADB loader。' }
    Note (Run-Tool $adb @('-s',$uefi,'push',$Payload,'/ram/') 120)
    $info=Read-Loader 'images'
    if ($info -notmatch 'kernel\s+[1-9]\d* bytes, its RAM disk [1-9]\d*') { throw 'loader 未识别内核和 RAM disk，未发送 start。' }
    $reply=Read-Loader $startCmd
    if ($reply -notmatch 'starting:') { throw "启动被拒绝 $reply" }
    Note 'loader 已接受启动指令。'
}
function Write-Report([string]$Raw) {
    $matchBoot='(?i)wifi_(?:sm8750|coex|credits|settle)=\d+|th_boot_grace=\d+|metal=\d+|\d+ checks, \d+ failed|ignition sequence complete|Early boot complete|exec: (?:SpringBoard|backboardd|PosterBoard) gets|MiniIOSurface: (?:SpringBoard|backboardd|PosterBoard)\[\d+\] created surface \d+|fps: [0-9.]+|input: (?:DOWN|UP)|(?:SpringBoard|backboardd|mobileactivationd|PosterBoard)\[\d+\] ends by signal \d+|panic\(cpu|HTC credits: offered=\d+ capped=\d+|wmi command \d+ timeout|scan request failed: -?\d+|wmi credits 0|firmware restarted \(\d+ of \d+\)|Triggering SYS_ERR|sta_scan done \(bss=\d+\)|ath12k: stage=\d+ scans=\d+ bss=\d+ err=-?\d+'
    $matchBoot+='|adsp_sm8750=\d+|audio_sm8750=\d+|cs35l43=\d+|adreno8=\d+|gpu_coherent=\d+|modem_sm8750(?:_noipa)?=\d+|SM8750 LPASS ADSP READY|LIVE Darwin haptics active|AnnibaleMetal|GPU fault|the data session is (?:UP|down)|SIM READY|SG_SPEAKER|GPU OOB released'
    $boot=@(foreach ($x in [regex]::Matches($Raw,$matchBoot)) { $x.Value })
    $temps=@([regex]::Matches($Raw,'tl: h at (\d+) hottest (\d+) sensor'))
    $stats=@('Boot report')
    if ($temps.Count) {
        $peak=($temps | ForEach-Object { [int]$_.Groups[2].Value } | Measure-Object -Maximum).Maximum
        $stats+="peak C = $($peak/10), last uptime s = $([math]::Round([double]$temps[-1].Groups[1].Value/1e6))"
        if ($peak -ge 950 -and !$script:warnHeat) { $script:warnHeat=$true; Write-Warning '检测到芯片温度达到 95°C，请立即结束测试，重启回 Android 降温。关闭窗口不会停止手机运行。' }
    }
    if ($Raw -match 'stuck: firmware restarted' -and !$script:warnWifi) { $script:warnWifi=$true; Write-Warning 'Wi-Fi 固件正在重启，建议停止本轮并重启回 Android。' }
    ($stats + $boot) | Set-Content -LiteralPath (Join-Path $dir 'boot-report.txt') -Encoding UTF8
    if ($Raw -match 'wifi_sm8750=0\b') { return }
    # Only copy known event tokens, never raw log lines or credentials.
    $pattern='(?i)wifi_sm8750=\d+|wifi_native_tx=\d+|ath12k\.o not linked|nw_wifi_start returned -?\d+|station attached|sta_scan done \(bss=\d+\)|sta_join result=\d+|sta_join timed out|sta_join\([^\r\n]{0,80}?\) -> (?:res=\d+|ETIMEDOUT)|wifi: connected(?:; TX (?:native|Ethernet))?|wifi: associated|key handshake timed out|network not in the scan list|network security not supported|link lost(?: \(reason=\d+\))?|DHCP (?:queued|rx|dropped) (?:DISCOVER|OFFER|REQUEST|ACK|NAK|DECLINE|RELEASE|INFORM)|DHCP TX (?:no 802\.11 ACK|802\.11 ACK|freed without status)|failed to transmit frame -?\d+|MHI_CB_EE_RDDM|firmware restarted|et=0x0800 p=17/(?:68->67|67->68)|net: en0[^\r\n]{0,75}? is (?:up|down)\b|panic\(cpu'
    $pattern+='|ath12k: stage=\d+ scans=\d+ bss=\d+ err=-?\d+|frames: tx=\d+ drop=\d+ rx=\d+|wifi: connecting to|wifi: keys installed|wifi: authentication sent again|sta_scan skipped while state=\d+|sta_join timed out|scan timeout|sta_power\((?:ON|OFF)\)|wifi: access point ended the connection: reason \d+|et=0x0806 p=[12]/0->0|wifi: channel setup failed: -?\d+|wifi: station setup failed: -?\d+'
    # Preserve directions from net_trace without copying IP addresses.
    $Raw=$Raw -replace 'IPv4 UDP [0-9.]+:68 -> [0-9.]+:67\b','DHCP UDP 68->67'
    $Raw=$Raw -replace 'IPv4 UDP [0-9.]+:67 -> [0-9.]+:68\b','DHCP UDP 67->68'
    $pattern+='|DHCP UDP (?:68->67|67->68)'
    $events=@(foreach ($m in [regex]::Matches($Raw,$pattern)) {
        $event=$m.Value -replace '^sta_join\(.*\) -> ','join ' -replace '^net: en0.* is ','en0 '
        $event
    })
    $from=0
    for ($i=0;$i -lt $events.Count;$i++) {
        if ($events[$i] -match '^wifi: (connecting to|associated|connected|access point ended)|^sta_power|^DHCP queued DISCOVER|^link lost|^firmware restarted|^en0 down|^sta_join timed out|^(sta_join result|join res)=[1-9]') { $from=$i }
    }
    $last=($events | Select-Object -Skip $from) -join "`n"
    $verdict=switch -Regex ($last) {
        'DHCP rx (ACK|NAK)' {
            if (@([regex]::Matches($last,'DHCP rx (ACK|NAK)'))[-1].Value -eq 'DHCP rx NAK') { '收到 DHCP NAK，服务端拒绝租约。' }
            else { '已收到 DHCP ACK。请核对实际地址、默认路由和 DNS，仍需验证联网。' }
            break
        }
        'DHCP rx OFFER' { '已收到 OFFER，尚未看到 ACK。检查 REQUEST 和服务端租约记录。'; break }
        'DHCP TX 802\.11 ACK' { '热点已确认无线帧，尚未看到 DHCP 回复。对照路由器 DHCP 日志检查下行。'; break }
        'DHCP dropped|DHCP TX (no|freed)' { '检测到丢包或缺少无线确认。检查驱动队列、发送完成状态和链路。'; break }
        'DHCP queued' { 'DHCP 请求已入队，尚未看到无线确认或回复。'; break }
        'DHCP UDP 67->68|p=17/67->68' { '看到服务端发往客户端的 DHCP 端口流量。此内核无法区分 OFFER、ACK、NAK，需核对租约。'; break }
        'DHCP UDP 68->67|p=17/68->67' { '看到 DHCP 请求端口流量，未看到回复。请对照热点的 DHCP 服务日志。'; break }
        'p=17/' { '旧版驱动记录了 DHCP 端口流量，无法据此确认租约。'; break }
        'link lost|access point ended|firmware restarted|key handshake timed out|sta_join timed out|(?:result|res)=[1-9]' { '关联失败、断开或固件重启，请检查最后一次连接事件。'; break }
        'wifi: connected|en0 up|(?:result|res)=0' { '已看到连接事件，缺少 DHCP 证据。检查 configd、缓存租约及驱动日志版本。'; break }
        'wifi: associated' { '已关联，未看到密钥握手完成。'; break }
        default { if ($Raw -match 'wmi command \d+ timeout') { '发现 WMI 超时，请检查启动摘要。' } else { '无线证据不足。' } }
    }
    @("Haotian Wi-Fi / $(Get-Date -Format s)",$verdict,'仅按最近可见事件初判，可能有日志截断。','--- 时间顺序 ---') + $events |
        Set-Content -LiteralPath $summary -Encoding UTF8
    Write-Host $verdict
}
function Capture-Logs {
    $list=@(Get-AdbList)
    if ($list.Count -ne 1 -or $list[0].ID -cne $uefi -or $list[0].State -ne 'device') { throw '需要唯一在线的 UEFI000001 调试设备。' }
    Note "开始采集 $Seconds 秒。观察是否出现锁屏。机身异常发烫请立即重启降温。"
    $until=(Get-Date).AddSeconds($Seconds)
    $previous=''
    $count=0
    $errors=0
    do {
        try { $raw=Read-Loader 'log'; if (!$raw) { throw '空日志' } }
        catch {
            $errors++
            Note "读取失败 $errors/3 $_"
            if ($errors -ge 3) { throw '日志中断。已保留成功采集的部分。' }
            Start-Sleep 2
            continue
        }
        $errors=0
        if ($raw -cne $previous) {
            $count++
            if ($previous -and !$raw.StartsWith($previous,[StringComparison]::Ordinal)) {
                # A ring rollover can replace a snapshot. Keep prior raw copies separately.
                $previous | Set-Content -LiteralPath (Join-Path $dir "raw-before-$count.log") -Encoding UTF8
            }
            $previous=$raw
            $raw | Set-Content -LiteralPath (Join-Path $dir 'raw-latest.log') -Encoding UTF8
            Write-Report $raw
        }
        if ((Get-Date) -ge $until) { break }
        Start-Sleep -Seconds 5
    } while ($true)
    if (!$count) { throw '未取得有效日志。' }
}
try {
    Note "本地输出 $dir"
    if ($Mode -eq 'Analyze') {
        $Log=Pick-File $Log 'raw-latest.log'
        Write-Report ([IO.File]::ReadAllText($Log))
    } else {
        if ($Mode -in 'Boot','Check') {
            $Image=Join-Path $PSScriptRoot 'boot-p8-adb.img'
            $Payload=Join-Path $PSScriptRoot "$Profile.xnup"
            $rev=(Get-Content -LiteralPath (Join-Path $PSScriptRoot 'revision.txt') -Raw).Trim()
            if ($rev -notmatch '^[a-f0-9]{40}$' -or (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'READY') -Raw).Trim() -ne $rev) { throw '请先运行 0-Prepare.cmd' }
            $startCmd='start'
            Check-Files
            if ($Mode -eq 'Check') { exit 0 }
        }
        $adb=Find-Tool 'adb'
        if ($Mode -eq 'Boot') {
            $fb=Find-Tool 'fastboot'
            if ($Profile -in 'Data','Full') { Write-Warning '会启用移动数据，可能产生流量费用。' }
            Note "镜像 $Image"
            Note "载荷 $Payload"
            if ((Read-Host '确认使用可信文件临时启动？若在 Android 将自动重启。输入 YES 继续') -cne 'YES') { throw '已取消，未操作设备。' }
            Boot-Phone
        }
        Capture-Logs
    }
    Note "完成。只分享本目录的 boot-report.txt，勿分享原始日志。"
} catch {
    Note "停止。$_"
    if (Test-Path -LiteralPath $summary) { Note "部分报告 $summary" }
    exit 1
}
