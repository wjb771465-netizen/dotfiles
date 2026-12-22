# mihomo control-plane manager: port of .config/shell/mihomo.sh for Windows.
# Controls the local mihomo external-controller (default http://127.0.0.1:9090)
# and the Windows service (default mihomo) without requiring python3.
# ASCII only: Windows PowerShell 5.1 parses BOM-less .ps1 files as ANSI.

# Set UTF-8 stdout on profile load before any command locks redirected stdout to CP936.
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}

function _mihomo_default_group {
    return [char]::ConvertFromUtf32(0x1F530) + " $([char]0x9009)$([char]0x62E9)$([char]0x8282)$([char]0x70B9)"
}

function _mihomo_config {
    $group = if ($env:MIHOMO_GROUP) { $env:MIHOMO_GROUP } else { _mihomo_default_group }
    $api = if ($env:MIHOMO_API) { $env:MIHOMO_API.TrimEnd('/') } else { 'http://127.0.0.1:9090' }
    $secret = if ($env:MIHOMO_SECRET) { $env:MIHOMO_SECRET } else { '' }
    $githubUrl = if ($env:MIHOMO_GITHUB_URL) { $env:MIHOMO_GITHUB_URL } else { 'https://github.com/robots.txt' }
    $testTimeout = if ($env:MIHOMO_TEST_TIMEOUT) { [int]$env:MIHOMO_TEST_TIMEOUT } else { 5000 }
    $verifyTimeout = if ($env:MIHOMO_VERIFY_TIMEOUT) { [int]$env:MIHOMO_VERIFY_TIMEOUT } else { 8 }
    $proxyPort = if ($env:PROXY_PORT) { $env:PROXY_PORT } else { '7892' }
    $service = if ($env:MIHOMO_SERVICE) { $env:MIHOMO_SERVICE } else { 'mihomo' }
    $logPath = if ($env:MIHOMO_LOG) { $env:MIHOMO_LOG } else { Join-Path $HOME '.config\mihomo\mihomo.log' }
    return [pscustomobject]@{
        Api           = $api
        Group         = $group
        Secret        = $secret
        GithubUrl     = $githubUrl
        TestTimeout   = $testTimeout
        VerifyTimeout = $verifyTimeout
        ProxyPort     = $proxyPort
        Service       = $service
        LogPath       = $logPath
    }
}

function _mihomo_api {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [string]$Method = 'GET',
        $Payload = $null,
        [int]$TimeoutSec = 10
    )
    $cfg = _mihomo_config
    $url = "$($cfg.Api)$Path"
    [System.Net.HttpWebRequest]$req = [System.Net.WebRequest]::Create($url)
    $req.Method = $Method
    $req.Proxy = $null
    $req.Timeout = $TimeoutSec * 1000
    $req.ReadWriteTimeout = $TimeoutSec * 1000
    if ($cfg.Secret) {
        $req.Headers['Authorization'] = "Bearer $($cfg.Secret)"
    }
    if ($null -ne $Payload) {
        $req.ContentType = 'application/json'
        $json = $Payload | ConvertTo-Json -Compress -Depth 10
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
        $req.ContentLength = $bytes.Length
        $reqStream = $req.GetRequestStream()
        try {
            $reqStream.Write($bytes, 0, $bytes.Length)
        } finally {
            $reqStream.Close()
        }
    }
    try {
        $resp = $req.GetResponse()
        try {
            $reader = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
            try {
                $raw = $reader.ReadToEnd()
            } finally {
                $reader.Close()
            }
        } finally {
            $resp.Close()
        }
        if ($raw -and $raw.Trim()) {
            return ($raw | ConvertFrom-Json)
        }
        return $null
    } catch [System.Net.WebException] {
        $ex = $_.Exception
        if ($null -ne $ex.Response) {
            try {
                $reader = New-Object System.IO.StreamReader($ex.Response.GetResponseStream(), [System.Text.Encoding]::UTF8)
                try { $body = $reader.ReadToEnd().Trim() } finally { $reader.Close() }
            } finally {
                $ex.Response.Close()
            }
            $code = [int]$ex.Response.StatusCode
            $detail = if ($body) { $body } else { $ex.Message }
            throw "mihomo API error ($code): $detail"
        }
        throw "mihomo API unreachable ($($cfg.Api)): $($ex.Message)"
    }
}

function _mihomo_get_group([string]$Group) {
    $data = _mihomo_api '/proxies'
    $proxies = $data.proxies
    $prop = if ($proxies) { $proxies.PSObject.Properties[$Group] } else { $null }
    if (-not $prop -or -not $prop.Value) {
        throw "proxy group not found: $Group"
    }
    return [pscustomobject]@{
        Proxies = $proxies
        Group   = $prop.Value
    }
}

function _mihomo_switch_node([string]$Group, [string]$Name) {
    $encoded = [uri]::EscapeDataString($Group)
    _mihomo_api "/proxies/$encoded" 'PUT' @{ name = $Name } | Out-Null
}

function _mihomo_group_delay([string]$Group, [string]$Url, [int]$TimeoutMs) {
    $encodedGroup = [uri]::EscapeDataString($Group)
    $encodedUrl = [uri]::EscapeDataString($Url)
    $timeoutSec = [Math]::Max(10, [int]($TimeoutMs / 1000) + 5)
    return _mihomo_api "/group/$encodedGroup/delay?timeout=$TimeoutMs&url=$encodedUrl" 'GET' $null $timeoutSec
}

function _mihomo_verify_github($Cfg) {
    $curlBin = 'C:\Program Files\Git\mingw64\bin\curl.exe'
    if (-not (Test-Path -LiteralPath $curlBin)) { $curlBin = 'curl.exe' }
    $prevAll = [Environment]::GetEnvironmentVariable('ALL_PROXY', 'Process')
    try {
        Remove-Item env:ALL_PROXY -ErrorAction SilentlyContinue
        $out = & $curlBin -o NUL -sS -w '%{time_total}' `
            -x "http://127.0.0.1:$($Cfg.ProxyPort)" `
            --connect-timeout $Cfg.VerifyTimeout `
            --max-time $Cfg.VerifyTimeout `
            $Cfg.GithubUrl 2>$null
        $ec = $LASTEXITCODE
    } finally {
        if ($null -ne $prevAll) {
            [Environment]::SetEnvironmentVariable('ALL_PROXY', $prevAll, 'Process')
        }
    }
    if ($ec -eq 0) {
        $text = ($out | Out-String).Trim()
        [double]$secs = 0
        if ([double]::TryParse($text, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$secs)) {
            return [int]($secs * 1000)
        }
    }
    return $null
}

function mihomo {
    $a = @($args)
    $action = if ($a.Count -gt 0) { [string]$a[0] } else { 'status' }
    $arg = if ($a.Count -gt 1) { [string]$a[1] } else { '' }

    if ($action -like '-*') {
        $exe = Get-Command mihomo -CommandType Application -ErrorAction Stop | Select-Object -First 1
        & $exe @a
        return
    }

    try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}
    $cfg = _mihomo_config

    try {
        switch ($action) {
            'status' {
                $svc = Get-Service -Name $cfg.Service -ErrorAction SilentlyContinue
                if ($svc) {
                    Write-Output "service: $($svc.Status)"
                }
                $verObj = _mihomo_api '/version'
                $ver = if ($verObj -and $verObj.version) { $verObj.version } else { 'unknown' }
                $info = _mihomo_get_group $cfg.Group
                $now = if ($info.Group.now) { $info.Group.now } else { '<unset>' }
                Write-Output "mihomo API: $($cfg.Api) (version $ver)"
                Write-Output "group: $($cfg.Group)"
                Write-Output "current: $now"
            }
            { $_ -eq 'list' -or $_ -eq 'ls' } {
                $info = _mihomo_get_group $cfg.Group
                $now = [string]$info.Group.now
                foreach ($name in $info.Group.all) {
                    $mark = if ($name -eq $now) { '*' } else { ' ' }
                    $pObj = $info.Proxies.PSObject.Properties[$name]
                    $history = if ($pObj -and $pObj.Value) { $pObj.Value.history } else { $null }
                    $delay = if ($history -and $history.Count -gt 0 -and $history[-1].delay) { "$($history[-1].delay) ms" } else { '-' }
                    Write-Output " $mark $name ($delay)"
                }
            }
            'test' {
                $testUrl = if ($arg) { $arg } else { $cfg.GithubUrl }
                $delays = _mihomo_group_delay $cfg.Group $testUrl $cfg.TestTimeout
                $entries = @()
                if ($delays) {
                    $entries = @($delays.PSObject.Properties |
                        ForEach-Object { [pscustomobject]@{ Name = $_.Name; Ms = [int]$_.Value } } |
                        Sort-Object Ms)
                }
                if ($entries.Count -eq 0) {
                    Write-Output "no available nodes for $testUrl"
                    $global:LASTEXITCODE = 1
                    return
                }
                Write-Output "available nodes for $testUrl ($($entries.Count)):"
                foreach ($e in $entries) {
                    Write-Output ('  {0,4} ms  {1}' -f $e.Ms, $e.Name)
                }
            }
            'use' {
                if (-not $arg) {
                    [Console]::Error.WriteLine('usage: mihomo use <keyword>')
                    $global:LASTEXITCODE = 1
                    return
                }
                $info = _mihomo_get_group $cfg.Group
                $nodes = @($info.Group.all)
                if ($nodes -ccontains $arg) {
                    $found = @($arg)
                } else {
                    $q = $arg.ToLowerInvariant()
                    $found = @($nodes | Where-Object { ([string]$_).ToLowerInvariant().Contains($q) })
                }
                if ($found.Count -eq 0) {
                    [Console]::Error.WriteLine("no node matching '$arg' in $($cfg.Group)")
                    $global:LASTEXITCODE = 1
                    return
                }
                if ($found.Count -gt 1) {
                    [Console]::Error.WriteLine("multiple nodes match '$arg':")
                    foreach ($m in $found) {
                        [Console]::Error.WriteLine("  $m")
                    }
                    $global:LASTEXITCODE = 1
                    return
                }
                _mihomo_switch_node $cfg.Group $found[0]
                Write-Output "switched $($cfg.Group) -> $($found[0])"
            }
            'auto' {
                $info = _mihomo_get_group $cfg.Group
                $prev = [string]$info.Group.now
                $delays = _mihomo_group_delay $cfg.Group $cfg.GithubUrl $cfg.TestTimeout
                $candidates = @()
                if ($delays) {
                    $candidates = @($delays.PSObject.Properties |
                        Where-Object { $_.Name -notin @('DIRECT', 'REJECT') } |
                        ForEach-Object { [pscustomobject]@{ Name = $_.Name; Ms = [int]$_.Value } } |
                        Sort-Object Ms)
                }
                if ($arg) {
                    $q = $arg.ToLowerInvariant()
                    $candidates = @($candidates | Where-Object { ([string]$_.Name).ToLowerInvariant().Contains($q) })
                }
                if ($candidates.Count -eq 0) {
                    $suffix = if ($arg) { " matching '$arg'" } else { '' }
                    [Console]::Error.WriteLine("no available nodes for GitHub$suffix")
                    $global:LASTEXITCODE = 1
                    return
                }
                $top = @($candidates | Select-Object -First 5)
                foreach ($c in $top) {
                    _mihomo_switch_node $cfg.Group $c.Name
                    $realMs = _mihomo_verify_github $cfg
                    if ($null -ne $realMs) {
                        Write-Output "switched $($cfg.Group) -> $($c.Name) (api $($c.Ms) ms, curl $realMs ms)"
                        $global:LASTEXITCODE = 0
                        return
                    }
                    [Console]::Error.WriteLine("skip $($c.Name) (api $($c.Ms) ms, curl verify timeout)")
                }
                if ($prev) {
                    _mihomo_switch_node $cfg.Group $prev
                }
                [Console]::Error.WriteLine('all top candidates failed curl verification')
                $global:LASTEXITCODE = 1
            }
            'logs' {
                $n = if ($arg) { [int]$arg } else { 20 }
                if (-not (Test-Path -LiteralPath $cfg.LogPath)) {
                    [Console]::Error.WriteLine("log file not found: $($cfg.LogPath)")
                    $global:LASTEXITCODE = 1
                    return
                }
                Get-Content -LiteralPath $cfg.LogPath -Tail $n -Encoding UTF8
            }
            { $_ -in @('start', 'stop', 'restart') } {
                $svc = Get-Service -Name $cfg.Service -ErrorAction Stop
                if ($action -eq 'start') {
                    Start-Service -Name $cfg.Service -ErrorAction Stop
                } elseif ($action -eq 'stop') {
                    Stop-Service -Name $cfg.Service -ErrorAction Stop
                } else {
                    Restart-Service -Name $cfg.Service -ErrorAction Stop
                }
                if ($action -ne 'stop') {
                    $deadline = (Get-Date).AddSeconds(3)
                    while ((Get-Date) -lt $deadline) {
                        try {
                            _mihomo_api '/version' 'GET' $null 2 | Out-Null
                            break
                        } catch {
                            Start-Sleep -Milliseconds 200
                        }
                    }
                }
                $svc = Get-Service -Name $cfg.Service -ErrorAction Stop
                Write-Output "service: $($svc.Status)"
            }
            default {
                [Console]::Error.WriteLine('usage: mihomo {status|list|test [url]|use <keyword>|auto [keyword]|logs [n]|start|stop|restart}')
                $global:LASTEXITCODE = 1
            }
        }
    } catch {
        [Console]::Error.WriteLine($_.Exception.Message)
        $global:LASTEXITCODE = 1
    }
}
