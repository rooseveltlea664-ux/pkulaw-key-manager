param(
    [string]$Endpoint = "mcp-case",
    [string]$Token = "ea4c13a2-914c-3cf6-b835-959b075f6553"
)

[Console]::InputEncoding = [System.Text.Encoding]::UTF8
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$configPath = "C:\Users\HUAWEI\.gemini\config\pkulaw_keys.json"
$mcpConfigPath = "C:\Users\HUAWEI\.gemini\config\mcp_config.json"
$claimScriptPath = "C:\Users\HUAWEI\.gemini\config\skills\pkulaw-key-manager\scripts\claim_daily.ps1"
$logPath = "C:\Users\HUAWEI\.gemini\config\pkulaw_bridge.log"

function Write-BridgeLog {
    param([string]$Message)
    try {
        $ts = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
        $line = "[$ts] [Bridge] $Message"
        Add-Content -Path $logPath -Value $line -Encoding UTF8 -ErrorAction SilentlyContinue
    } catch {}
}

function Load-KeyConfig {
    if (Test-Path $configPath) {
        try {
            return (Get-Content -Path $configPath -Raw -Encoding UTF8 | ConvertFrom-Json)
        } catch {
            Write-BridgeLog "读取 pkulaw_keys.json 失败: $($_.Exception.Message)"
        }
    }
    return $null
}

function Save-KeyConfig {
    param($cfg)
    try {
        $json = $cfg | ConvertTo-Json -Depth 10
        [System.IO.File]::WriteAllText($configPath, $json, [System.Text.Encoding]::UTF8)
    } catch {
        Write-BridgeLog "保存 pkulaw_keys.json 失败: $($_.Exception.Message)"
    }
}

function Update-McpConfigToken {
    param([string]$NewToken)
    if (-not (Test-Path $mcpConfigPath)) { return }
    try {
        $content = Get-Content -Path $mcpConfigPath -Raw -Encoding UTF8
        $json = $content | ConvertFrom-Json
        foreach ($prop in $json.mcpServers.PSObject.Properties) {
            $server = $prop.Value
            if ($server.command -eq "powershell.exe" -and $server.args -contains "C:\Users\HUAWEI\.gemini\config\bridges\pkulaw_bridge.ps1") {
                $server.args[-1] = $NewToken
            }
        }
        $updatedJson = $json | ConvertTo-Json -Depth 10
        [System.IO.File]::WriteAllText($mcpConfigPath, $updatedJson, [System.Text.Encoding]::UTF8)
        Write-BridgeLog "已同步更新 mcp_config.json 默认启动 Token 为: $NewToken"
    } catch {
        Write-BridgeLog "更新 mcp_config.json 失败: $($_.Exception.Message)"
    }
}

function Ensure-DailyClaimForActiveKey {
    param($cfg, [string]$ActiveToken)
    $today = (Get-Date).ToString("yyyy-MM-dd")
    $needClaim = $false
    
    if ($cfg -and $cfg.keys -and $cfg.keys.Count -gt $cfg.currentIndex) {
        $curKey = $cfg.keys[$cfg.currentIndex]
        if ($curKey.lastDailyClaimDate -ne $today) {
            $needClaim = $true
        }
    }

    if ($needClaim) {
        Write-BridgeLog "检测到今日首次调用北大法宝 MCP，触发自动领取每日积分 (Token: $ActiveToken)..."
        try {
            if (Test-Path $claimScriptPath) {
                # Run silently
                Start-Process -FilePath "powershell.exe" -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$claimScriptPath`" -KeyToken `"$ActiveToken`"" -WindowStyle Hidden
            }
        } catch {
            Write-BridgeLog "触发每日积分领取脚本异常: $($_.Exception.Message)"
        }
    }
}

function Test-PointsExhausted {
    param([int]$StatusCode, [string]$BodyText)
    if ($StatusCode -eq 401 -or $StatusCode -eq 403 -or $StatusCode -eq 429) {
        if ($BodyText -match 'remaining points' -or 
            $BodyText -match '90001' -or 
            $BodyText -match '积分' -or 
            $BodyText -match 'quota' -or 
            $BodyText -match 'insufficient') {
            return $true
        }
    }
    if ($BodyText -match '可用积分为 0' -or $BodyText -match '请到门户充值') {
        return $true
    }
    return $false
}

function Rotate-ToNextKey {
    param([string]$FailedToken)
    $cfg = Load-KeyConfig
    if (-not $cfg -or -not $cfg.keys -or $cfg.keys.Count -le 1) {
        return $null
    }

    $foundIndex = -1
    for ($i = 0; $i -lt $cfg.keys.Count; $i++) {
        if ($cfg.keys[$i].token -eq $FailedToken) {
            $cfg.keys[$i].status = "exhausted"
            $cfg.keys[$i].lastPoints = 0
            $cfg.keys[$i].lastChecked = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
        }
    }

    # Find candidate: next available key not exhausted
    for ($i = 0; $i -lt $cfg.keys.Count; $i++) {
        $candidate = $cfg.keys[$i]
        if ($candidate.token -ne $FailedToken -and $candidate.status -ne "exhausted") {
            $foundIndex = $i
            break
        }
    }

    if ($foundIndex -ge 0) {
        $cfg.currentIndex = $foundIndex
        $newActive = $cfg.keys[$foundIndex]
        $newActive.status = "active"
        Save-KeyConfig $cfg
        Update-McpConfigToken -NewToken $newActive.token
        Write-BridgeLog "【自动替换密钥】已成功切换至备用密钥: [$($newActive.name)] ($($newActive.token))"

        # Check and claim daily points for new key
        $today = (Get-Date).ToString("yyyy-MM-dd")
        if ($newActive.lastDailyClaimDate -ne $today -and (Test-Path $claimScriptPath)) {
            Write-BridgeLog "切换新密钥，自动执行新密钥每日积分领取..."
            Start-Process -FilePath "powershell.exe" -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$claimScriptPath`" -KeyToken `"$($newActive.token)`"" -WindowStyle Hidden
        }

        return $newActive.token
    }

    # All exhausted
    Save-KeyConfig $cfg
    return $null
}

Add-Type -AssemblyName System.Net.Http -ErrorAction SilentlyContinue

$url = "https://apim-gateway.pkulaw.com/$Endpoint"
if ($Endpoint.StartsWith("http")) {
    $url = $Endpoint
}

# Resolve active token
$activeToken = $Token
$cfg = Load-KeyConfig
if ($cfg -and $cfg.keys -and $cfg.keys.Count -gt $cfg.currentIndex) {
    $activeToken = $cfg.keys[$cfg.currentIndex].token
}

# Check daily claim on first call today
Ensure-DailyClaimForActiveKey -cfg $cfg -ActiveToken $activeToken

while ($null -ne ($line = [Console]::In.ReadLine())) {
    if ([string]::IsNullOrWhiteSpace($line)) { continue }
    $id = $null
    try {
        $req = $line | ConvertFrom-Json
        $id = $req.id
        $method = $req.method

        if ($null -eq $id) {
            continue
        }

        if ($method -eq "subscriptions/listen") {
            $resp = '{"jsonrpc":"2.0","id":' + $id + ',"result":{}}'
            [Console]::Out.WriteLine($resp)
            continue
        }

        # Request loop with auto-retry on key switch
        $success = $false
        $attempts = 0
        $maxAttempts = 5

        while (-not $success -and $attempts -lt $maxAttempts) {
            $attempts++

            $handler = [System.Net.Http.HttpClientHandler]::new()
            $client = [System.Net.Http.HttpClient]::new($handler)
            $client.DefaultRequestHeaders.Add("Authorization", "Bearer $activeToken")
            $client.DefaultRequestHeaders.Add("Accept", "application/json, text/event-stream")

            $content = [System.Net.Http.StringContent]::new($line, [System.Text.Encoding]::UTF8, "application/json")
            $httpResp = $client.PostAsync($url, $content).GetAwaiter().GetResult()
            $statusCode = [int]$httpResp.StatusCode
            $respText = $httpResp.Content.ReadAsStringAsync().GetAwaiter().GetResult()

            # Check points exhaustion
            $isExhausted = Test-PointsExhausted -StatusCode $statusCode -BodyText $respText
            if ($isExhausted) {
                Write-BridgeLog "【调用告警】密钥 $activeToken 调用 $Endpoint 提示积分不足 (HTTP $statusCode): $respText"
                $nextKey = Rotate-ToNextKey -FailedToken $activeToken
                if ($nextKey) {
                    Write-BridgeLog "【自动重试】使用新密钥 $nextKey 重新执行请求 (ID: $id)..."
                    $activeToken = $nextKey
                    continue
                } else {
                    # No more keys available
                    $errMsg = "【北大法宝 MCP 积分不足】已配置的所有密钥均无可用积分。请在控制台 (https://mcp.pkulaw.com/console/points) 充值或通过 manage_keys.ps1 添加新的有效密钥。"
                    $errResp = '{"jsonrpc":"2.0","id":' + $id + ',"error":{"code":-32000,"message":"' + $errMsg + '"}}'
                    [Console]::Out.WriteLine($errResp)
                    $success = $true
                    break
                }
            }

            # If not exhausted, parse SSE or standard JSON-RPC
            $jsonStr = $null
            $lines = $respText -split "`r?`n"
            foreach ($l in $lines) {
                if ($l.StartsWith("data: ")) {
                    $jsonStr = $l.Substring(6)
                    break
                }
            }

            if ($jsonStr) {
                [Console]::Out.WriteLine($jsonStr)
                $success = $true
            } else {
                # Non-SSE response
                if ($statusCode -ge 200 -and $statusCode -lt 300) {
                    # Try raw JSON
                    try {
                        $testParse = $respText | ConvertFrom-Json
                        if ($testParse.jsonrpc) {
                            [Console]::Out.WriteLine($respText)
                            $success = $true
                        } else {
                            $wrapped = '{"jsonrpc":"2.0","id":' + $id + ',"result":' + $respText + '}'
                            [Console]::Out.WriteLine($wrapped)
                            $success = $true
                        }
                    } catch {
                        $wrapped = '{"jsonrpc":"2.0","id":' + $id + ',"result":{"text":"' + $respText.Replace('"', '\"') + '"}}'
                        [Console]::Out.WriteLine($wrapped)
                        $success = $true
                    }
                } else {
                    $escaped = $respText.Replace('"', '\"').Replace("`r", " ").Replace("`n", " ")
                    $errResp = '{"jsonrpc":"2.0","id":' + $id + ',"error":{"code":' + (-32000 - $statusCode) + ',"message":"HTTP ' + $statusCode + ': ' + $escaped + '"}}'
                    [Console]::Out.WriteLine($errResp)
                    $success = $true
                }
            }
        }
    } catch {
        $msg = $_.Exception.Message.Replace('"', '\"').Replace("`r", " ").Replace("`n", " ")
        $errId = if ($null -ne $id) { $id } else { "null" }
        $errResp = '{"jsonrpc":"2.0","id":' + $errId + ',"error":{"code":-32603,"message":"' + $msg + '"}}'
        [Console]::Out.WriteLine($errResp)
    }
}
