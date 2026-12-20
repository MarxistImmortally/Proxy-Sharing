param([ValidateSet('Connect','Restore')][string]$Mode='Connect')
$ErrorActionPreference='Stop'
$key='HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
$clash='127.0.0.1:7897'
$state=Join-Path $PSScriptRoot '热点地址.txt'
$changed=$false

function Set-LocalProxy([string]$endpoint,[int]$enabled) {
    if (-not ('VivoLanNotify' -as [type])) {
        Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class VivoLanNotify {
    [DllImport("wininet.dll", SetLastError=true)]
    public static extern bool InternetSetOption(IntPtr h, uint opt, IntPtr data, uint size);
}
"@
    }
    Set-ItemProperty -LiteralPath $key -Name ProxyServer -Value $endpoint
    Set-ItemProperty -LiteralPath $key -Name ProxyEnable -Type DWord -Value $enabled
    foreach ($option in @(39,37)) {
        if (-not ([VivoLanNotify]::InternetSetOption([IntPtr]::Zero,$option,[IntPtr]::Zero,0))) {
            Write-Warning '请重新打开应用以读取代理设置。'
        }
    }
}

function Get-WiFiProxyCandidates {
    $wifi=@([Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() | Where-Object {
        $_.OperationalStatus -eq 'Up' -and $_.NetworkInterfaceType -eq 'Wireless80211'
    })
    if ($wifi.Count -eq 0) {throw '没有检测到已连接的 Wi-Fi 网卡。请先连接手机热点。'}
    $seen=New-Object 'System.Collections.Generic.HashSet[string]'
    $result=@()
    foreach($adapter in $wifi) {
        $gateways=@($adapter.GetIPProperties().GatewayAddresses | ForEach-Object {
            $_.Address.IPAddressToString
        } | Where-Object {
            $_ -match '^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)'
        })
        foreach($gateway in $gateways) {
            $endpoint=$gateway+':7890'
            if($seen.Add($endpoint)) {
                $result += [pscustomobject]@{
                    Interface=$adapter.Name
                    Gateway=$gateway
                    Endpoint=$endpoint
                }
            }
        }
    }
    if($result.Count -eq 0) {throw '没有识别到 Wi-Fi 网关。请确认电脑已连接手机热点。'}
    return $result
}

function Read-ProxyPage([string]$url,[System.Net.IWebProxy]$proxy,[string]$kind) {
    $response=$null
    $reader=$null
    try {
        $request=[Net.WebRequest]::Create([uri]$url)
        $request.Proxy=$proxy
        $request.Timeout=12000
        $request.ReadWriteTimeout=12000
        $request.KeepAlive=$false
        $request.UserAgent='Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36'
        $request.AllowAutoRedirect=$true
        $request.AutomaticDecompression=[Net.DecompressionMethods]::GZip -bor [Net.DecompressionMethods]::Deflate
        $response=$request.GetResponse()
        if([int]$response.StatusCode -ne 200) {return $false}
        $reader=[IO.StreamReader]::new($response.GetResponseStream())
        $html=$reader.ReadToEnd()
        $visible=[regex]::Replace($html,'(?is)<(script|style)\b[^>]*>.*?</\1>',' ')
        if($kind -eq 'Google') {
            return ($response.ResponseUri.Host -eq 'www.google.com' -and
                $visible -match '(?is)<title[^>]*>\s*Google\s*</title>' -and
                $visible -match '(?is)<form\b[^>]*action="?/search' -and
                $visible -match '(?is)<(input|textarea)\b[^>]*name="q"' -and
                $visible -notmatch '(?i)unusual traffic|g-recaptcha|/sorry/index')
        }
        if($kind -eq 'YouTube') {
            return ($response.ResponseUri.Host -eq 'www.youtube.com' -and
                $visible -match '(?is)<title[^>]*>\s*YouTube\s*</title>' -and
                $visible -match '(?i)YouTube|Shorts|订阅|搜索')
        }
        return $false
    } catch {
        return $false
    } finally {
        if($reader) {$reader.Dispose()}
        if($response) {$response.Dispose()}
    }
}

function Test-PhoneEndpoint([string]$endpoint) {
    $proxy=[Net.WebProxy]::new('http://'+$endpoint)
    $google=$false
    $youtube=$false
    for($attempt=0;$attempt -lt 2 -and !$google;$attempt++) {
        $google=Read-ProxyPage 'https://www.google.com/' $proxy 'Google'
        if(!$google -and $attempt -eq 0) {Start-Sleep -Milliseconds 700}
    }
    for($attempt=0;$attempt -lt 2 -and !$youtube;$attempt++) {
        $youtube=Read-ProxyPage 'https://www.youtube.com/' $proxy 'YouTube'
        if(!$youtube -and $attempt -eq 0) {Start-Sleep -Milliseconds 700}
    }
    return [pscustomobject]@{Google=$google;YouTube=$youtube;Passed=($google -and $youtube)}
}

function Is-PhoneEndpoint([string]$endpoint) {
    return ($endpoint -match '^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)\d{1,3}(\.\d{1,3}){2}:7890$')
}

try {
    $old=Get-ItemProperty -LiteralPath $key
    $last=''
    if(Test-Path -LiteralPath $state) {
        $saved=[IO.File]::ReadAllText($state).Trim()
        if(Is-PhoneEndpoint $saved) {$last=$saved}
    }

    if ($Mode -eq 'Restore') {
        if (-not (Is-PhoneEndpoint ([string]$old.ProxyServer)) -and $old.ProxyServer -ne $last) {
            Write-Host '当前系统代理不是本脚本设置的手机代理，保留现有设置。'
            exit 0
        }
        $listening=[Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners() |
            Where-Object {$_.Port -eq 7897 -and $_.Address.ToString() -in @('127.0.0.1','0.0.0.0','::')}
        if ($listening -and (Get-Process -Name 'verge-mihomo' -ErrorAction SilentlyContinue)) {
            Set-LocalProxy $clash 1
            Write-Host '已恢复 Clash Verge 代理 127.0.0.1:7897。'
        } else {
            Set-LocalProxy $clash 0
            Write-Host 'Clash Verge 未运行，已关闭 Windows 手动代理，电脑将直接联网。'
        }
        exit 0
    }

    $candidates=@(Get-WiFiProxyCandidates)
    $lan=$null
    foreach($candidate in $candidates) {
        Write-Host "正在检测 $($candidate.Interface) 网关 $($candidate.Gateway):7890 ..."
        $test=Test-PhoneEndpoint $candidate.Endpoint
        if($test.Passed) {
            $lan=$candidate.Endpoint
            Write-Host '检测通过，Google 和 YouTube 均可访问。'
            break
        }
    }
    if(!$lan) {
        throw '没有找到可用的手机代理。请确认手机 VPN 已连接、局域网代理已开启且端口为 7890。'
    }

    $oldIsAllowed=($old.ProxyServer -eq $clash) -or ($old.ProxyServer -eq $last) -or (Is-PhoneEndpoint ([string]$old.ProxyServer))
    if ($old.AutoConfigURL -or ($old.ProxyEnable -eq 1 -and !$oldIsAllowed)) {
        throw '电脑正在使用其他代理。为避免覆盖，已保留原设置。'
    }

    $changed=$true
    Set-LocalProxy $lan 1
    $now=Get-ItemProperty -LiteralPath $key
    if ($now.ProxyEnable -ne 1 -or $now.ProxyServer -ne $lan) {
        throw 'Windows 未采用手机代理。'
    }

    $viaWindows=[Net.WebRequest]::GetSystemWebProxy()
    $systemGoogle=Read-ProxyPage 'https://www.google.com/' $viaWindows 'Google'
    $systemYouTube=Read-ProxyPage 'https://www.youtube.com/' $viaWindows 'YouTube'
    if(!$systemGoogle -or !$systemYouTube) {
        throw 'Windows 系统代理没有通过 Google 和 YouTube 测试，已尝试恢复原设置。'
    }

    [IO.File]::WriteAllText($state,$lan,[Text.Encoding]::ASCII)
    Write-Host "已通过 Wi-Fi 连接手机代理，系统代理为 $lan。"
    Write-Host 'Google 和 YouTube 均已通过测试。'
    Write-Host '切换到其他网络前，请运行“恢复电脑代理.cmd”。'
} catch {
    $reason=$_.Exception.Message
    if ($changed -and $old -and (Get-ItemProperty -LiteralPath $key).ProxyServer -eq $lan) {
        Set-LocalProxy ([string]$old.ProxyServer) ([int]$old.ProxyEnable)
    }
    Write-Host $reason -ForegroundColor Red
    exit 1
}

