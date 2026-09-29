# Proxy helpers: port of .config/shell/proxy.sh for Windows.
# Clash listens on 127.0.0.1:7892; proxy auto runs when the profile loads.
# ASCII only: Windows PowerShell 5.1 parses BOM-less .ps1 files as ANSI.
# The latency measurement of proxy status (curl + google/huawei fallback) is
# not ported; a TCP probe is enough to answer "is Clash up".

$env:PROXY_PORT = if ($env:PROXY_PORT) { $env:PROXY_PORT } else { '7892' }

function _proxy_probe([int]$Port = $env:PROXY_PORT) {
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $client.ConnectAsync('127.0.0.1', $Port).Wait(300) | Out-Null
        return $client.Connected
    } catch { return $false }
    finally { $client.Close() }
}

function _proxy_shell_on([int]$Port = $env:PROXY_PORT) {
    $env:HTTP_PROXY  = "http://127.0.0.1:$Port"
    $env:HTTPS_PROXY = "http://127.0.0.1:$Port"
    $env:ALL_PROXY   = "socks5://127.0.0.1:$Port"
    $env:NO_PROXY    = 'localhost,127.0.0.1,*.local'
}

function _proxy_shell_off {
    foreach ($v in 'HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'NO_PROXY') {
        Remove-Item "env:$v" -ErrorAction SilentlyContinue
    }
}

function _proxy_vscode_set([bool]$Enabled, [int]$Port = $env:PROXY_PORT) {
    $settingsPath = Join-Path $env:APPDATA 'Code\User\settings.json'
    if (Test-Path -LiteralPath $settingsPath) {
        $settings = Get-Content -LiteralPath $settingsPath -Raw | ConvertFrom-Json
    } else {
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
    $json = $settings | ConvertTo-Json -Depth 100
    Set-Content -LiteralPath $settingsPath -Value $json -Encoding UTF8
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
                _proxy_vscode_set $true $Port
                "proxy on (port $Port)"
            } else {
                _proxy_shell_off
                _proxy_vscode_set $false $Port
                "proxy off"
            }
        }
        'status' {
            if (_proxy_probe $Port) { "port $Port : up" } else { "port $Port : down" }
            foreach ($v in 'HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'NO_PROXY') {
                "{0,-11} {1}" -f $v, (Get-Item "env:$v" -ErrorAction SilentlyContinue).Value
            }
            $settingsPath = Join-Path $env:APPDATA 'Code\User\settings.json'
            if (Test-Path -LiteralPath $settingsPath) {
                $settings = Get-Content -LiteralPath $settingsPath -Raw | ConvertFrom-Json
                "VS Code http.proxy: $($settings.'http.proxy')"
                "VS Code http.proxySupport: $($settings.'http.proxySupport')"
            } else {
                'VS Code settings.json: not found'
            }
        }
        default { "usage: proxy {on|off|status|auto} [port]"; return 1 }
    }
}

proxy auto