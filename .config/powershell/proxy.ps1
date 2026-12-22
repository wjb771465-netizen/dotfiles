# Proxy helpers: port of .config/shell/proxy.sh for Windows.
# Clash/mihomo listens on 127.0.0.1:7892; proxy auto runs when the profile loads.
# ASCII only: Windows PowerShell 5.1 parses BOM-less .ps1 files as ANSI.

$env:PROXY_PORT = if ($env:PROXY_PORT) { $env:PROXY_PORT } else { '7892' }
$env:PROXY_LATENCY_URL = if ($env:PROXY_LATENCY_URL) { $env:PROXY_LATENCY_URL } else { 'https://www.google.com/generate_204' }
$env:PROXY_LATENCY_FALLBACK_URL = if ($env:PROXY_LATENCY_FALLBACK_URL) { $env:PROXY_LATENCY_FALLBACK_URL } else { 'http://connectivitycheck.platform.hicloud.com/generate_204' }
$env:PROXY_LATENCY_TIMEOUT = if ($env:PROXY_LATENCY_TIMEOUT) { $env:PROXY_LATENCY_TIMEOUT } else { '5' }
$env:PROXY_GITHUB_URL = if ($env:PROXY_GITHUB_URL) { $env:PROXY_GITHUB_URL } else { 'https://github.com/robots.txt' }
$env:PROXY_GITHUB_TIMEOUT = if ($env:PROXY_GITHUB_TIMEOUT) { $env:PROXY_GITHUB_TIMEOUT } else { '12' }

function _proxy_probe([int]$Port = $env:PROXY_PORT) {
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $client.ConnectAsync('127.0.0.1', $Port).Wait(300) | Out-Null
        return $client.Connected
    } catch { return $false }
    finally { $client.Close() }
}

function _proxy_curl_latency([string]$Url, [int]$Timeout = [int]$env:PROXY_LATENCY_TIMEOUT) {
    $curlBin = 'C:\Program Files\Git\mingw64\bin\curl.exe'
    if (-not (Test-Path -LiteralPath $curlBin)) { $curlBin = 'curl.exe' }
    $prevAll = [Environment]::GetEnvironmentVariable('ALL_PROXY', 'Process')
    try {
        Remove-Item env:ALL_PROXY -ErrorAction SilentlyContinue
        $out = & $curlBin -o NUL -sS -w '%{time_total}' `
            --connect-timeout $Timeout --max-time $Timeout `
            $Url 2>$null
        $ec = $LASTEXITCODE
    } finally {
        if ($null -ne $prevAll) {
            [Environment]::SetEnvironmentVariable('ALL_PROXY', $prevAll, 'Process')
        }
    }
    [double]$secs = 0
    $text = ($out | Out-String).Trim()
    $parsed = [double]::TryParse($text, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$secs)
    return [pscustomobject]@{
        ExitCode = $ec
        Secs     = if ($ec -eq 0 -and $parsed) { $secs } else { $null }
    }
}

function _proxy_check_latency {
    $via = if ($env:HTTP_PROXY) { $env:HTTP_PROXY } else { 'direct' }
    $timeout = [int]$env:PROXY_LATENCY_TIMEOUT
    $primary = $env:PROXY_LATENCY_URL
    $fallback = $env:PROXY_LATENCY_FALLBACK_URL

    $res = _proxy_curl_latency $primary $timeout
    if ($res.ExitCode -eq 0 -and $null -ne $res.Secs) {
        Write-Output ('latency: {0:F0} ms [{1}] (google)' -f ($res.Secs * 1000), $via)
        return
    }
    $label = if ($res.ExitCode -eq 28) { "TIMEOUT (>${timeout}s)" } else { "FAIL (curl $($res.ExitCode))" }

    $res2 = _proxy_curl_latency $fallback $timeout
    if ($res2.ExitCode -eq 0 -and $null -ne $res2.Secs) {
        Write-Output ('latency: {0} google; {1:F0} ms [{2}] (cn fallback)' -f $label, ($res2.Secs * 1000), $via)
        return
    }
    if ($res2.ExitCode -eq 28) {
        Write-Output "latency: $label google; TIMEOUT (>${timeout}s) cn [$via]"
    } else {
        Write-Output "latency: $label google; FAIL (curl $($res2.ExitCode)) cn [$via]"
    }
    $global:LASTEXITCODE = 1
}

function _proxy_check_github {
    $via = if ($env:HTTP_PROXY) { $env:HTTP_PROXY } else { 'direct' }
    $timeout = [int]$env:PROXY_GITHUB_TIMEOUT

    $res = _proxy_curl_latency $env:PROXY_GITHUB_URL $timeout
    if ($res.ExitCode -eq 0 -and $null -ne $res.Secs) {
        Write-Output ('github latency: {0:F0} ms [{1}]' -f ($res.Secs * 1000), $via)
        return
    }
    if ($res.ExitCode -eq 28) {
        Write-Output "github latency: TIMEOUT (>${timeout}s) [$via]"
    } else {
        Write-Output "github latency: FAIL (curl $($res.ExitCode)) [$via]"
    }
    $global:LASTEXITCODE = 1
}

function _proxy_shell_on([int]$Port = $env:PROXY_PORT) {
    $env:HTTP_PROXY  = "http://127.0.0.1:$Port"
    $env:HTTPS_PROXY = "http://127.0.0.1:$Port"
    $env:NO_PROXY    = 'localhost,127.0.0.1,*.local'
}

function _proxy_shell_off {
    foreach ($v in 'HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'NO_PROXY') {
        Remove-Item "env:$v" -ErrorAction SilentlyContinue
    }
}

function _proxy_vscode_set([bool]$Enabled, [int]$Port = $env:PROXY_PORT) {
    $settingsPath = Join-Path $env:APPDATA 'Code\User\settings.json'
    $settings = $null
    if (Test-Path -LiteralPath $settingsPath) {
        $raw = Get-Content -LiteralPath $settingsPath -Raw
        if ($raw -and $raw.Trim()) {
            $settings = $raw | ConvertFrom-Json
        }
    }
    if ($null -eq $settings) {
        $settings = [pscustomobject]@{}
    }

    if ($Enabled) {
        $settings | Add-Member -NotePropertyName 'http.proxy' -NotePropertyValue "http://127.0.0.1:$Port" -Force
        $settings | Add-Member -NotePropertyName 'http.proxySupport' -NotePropertyValue 'override' -Force
        $settings | Add-Member -NotePropertyName 'http.proxyStrictSSL' -NotePropertyValue $false -Force
    } else {
        $settings | Add-Member -NotePropertyName 'http.proxySupport' -NotePropertyValue 'off' -Force
        $settings.PSObject.Properties.Remove('http.proxy')
        $settings.PSObject.Properties.Remove('http.proxyStrictSSL')
    }

    $settingsDir = Split-Path $settingsPath
    New-Item -ItemType Directory -Force -Path $settingsDir | Out-Null
    $json = ($settings | ConvertTo-Json -Depth 100) + "`n"
    [System.IO.File]::WriteAllText($settingsPath, $json, (New-Object System.Text.UTF8Encoding($false)))
}

function proxy {
    param([string]$Action = 'status', [int]$Port = $env:PROXY_PORT)
    switch ($Action) {
        'on' {
            _proxy_shell_on $Port
            _proxy_vscode_set $true $Port
            "proxy on (port $Port)"
        }
        'off' {
            _proxy_shell_off
            _proxy_vscode_set $false $Port
            "proxy off"
        }
        'auto' {
            if (_proxy_probe $Port) {
                _proxy_shell_on $Port
            } else {
                _proxy_shell_off
            }
        }
        'status' {
            if (_proxy_probe $Port) { "port $Port : up" } else { "port $Port : down" }
            foreach ($v in 'HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'NO_PROXY') {
                "{0,-11} {1}" -f $v, (Get-Item "env:$v" -ErrorAction SilentlyContinue).Value
            }
            $settingsPath = Join-Path $env:APPDATA 'Code\User\settings.json'
            if (Test-Path -LiteralPath $settingsPath) {
                $raw = Get-Content -LiteralPath $settingsPath -Raw
                if ($raw -and $raw.Trim()) {
                    $settings = $raw | ConvertFrom-Json
                    "VS Code http.proxy: $($settings.'http.proxy')"
                    "VS Code http.proxySupport: $($settings.'http.proxySupport')"
                } else {
                    'VS Code settings.json: empty'
                }
            } else {
                'VS Code settings.json: not found'
            }
            _proxy_check_latency
        }
        { $_ -eq 'github' -or $_ -eq 'gh' } {
            _proxy_check_github
        }
        default {
            [Console]::Error.WriteLine('usage: proxy {on|off|status|github|auto} [port]')
            $global:LASTEXITCODE = 1
        }
    }
}

proxy auto
