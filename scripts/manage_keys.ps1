param(
    [Parameter(Position=0)]
    [string]$Action = "list",

    [Parameter(Position=1)]
    [string]$Target = "",

    [string]$Name = "",
    [string]$WebToken = "",
    [string]$WebCookie = "",
    [switch]$MakeActive,
    [switch]$Force,
    [switch]$OpenBrowser,
    [switch]$All
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$configPath = "C:\Users\HUAWEI\.gemini\config\pkulaw_keys.json"
$mcpConfigPath = "C:\Users\HUAWEI\.gemini\config\mcp_config.json"
$logPath = "C:\Users\HUAWEI\.gemini\config\pkulaw_bridge.log"
$claimScriptPath = "C:\Users\HUAWEI\.gemini\config\skills\pkulaw-key-manager\scripts\claim_daily.ps1"

function Write-Log {
    param([string]$Message)
    $ts = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    $line = "[$ts] $Message"
    Add-Content -Path $logPath -Value $line -Encoding UTF8 -ErrorAction SilentlyContinue
    Write-Output $line
}

function Load-Config {
    if (-not (Test-Path $configPath)) {
        $init = @{
            currentIndex = 0
            lastGlobalClaimDate = ""
            keys = @()
        }
        $init | ConvertTo-Json -Depth 10 | Set-Content -Path $configPath -Encoding UTF8
    }
    return (Get-Content -Path $configPath -Raw -Encoding UTF8 | ConvertFrom-Json)
}

function Save-Config {
    param($cfg)
    $json = $cfg | ConvertTo-Json -Depth 10
    [System.IO.File]::WriteAllText($configPath, $json, [System.Text.Encoding]::UTF8)
}

function Update-McpConfig {
    param([string]$NewToken)
    if (-not (Test-Path $mcpConfigPath)) { return $false }
    try {
        $content = Get-Content -Path $mcpConfigPath -Raw -Encoding UTF8
        $json = $content | ConvertFrom-Json
        $count = 0
        foreach ($prop in $json.mcpServers.PSObject.Properties) {
            $server = $prop.Value
            if ($server.command -eq "powershell.exe" -and $server.args -contains "C:\Users\HUAWEI\.gemini\config\bridges\pkulaw_bridge.ps1") {
                $server.args[-1] = $NewToken
                $count++
            }
        }
        $updatedJson = $json | ConvertTo-Json -Depth 10
        [System.IO.File]::WriteAllText($mcpConfigPath, $updatedJson, [System.Text.Encoding]::UTF8)
        Write-Log "已同步更新 mcp_config.json 中 $count 个北大法宝 MCP 服务的 Token 为: $NewToken"
        return $true
    } catch {
        Write-Log "更新 mcp_config.json 失败: $($_.Exception.Message)"
        return $false
    }
}

function Query-PkulawBalance {
    param([string]$Token)
    Add-Type -AssemblyName System.Net.Http -ErrorAction SilentlyContinue
    $client = [System.Net.Http.HttpClient]::new()
    $client.DefaultRequestHeaders.Add("Authorization", "Bearer $Token")
    $client.DefaultRequestHeaders.Add("Accept", "application/json, text/event-stream")
    $postData = '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"pkulaw-account.get_points_balance","arguments":{}}}'
    $content = [System.Net.Http.StringContent]::new($postData, [System.Text.Encoding]::UTF8, "application/json")
    try {
        $resp = $client.PostAsync("https://apim-gateway.pkulaw.com/mcp-law-agg/mcp", $content).GetAwaiter().GetResult()
        $respText = $resp.Content.ReadAsStringAsync().GetAwaiter().GetResult()
        $lines = $respText -split "`r?`n"
        foreach ($l in $lines) {
            if ($l.StartsWith("data: ")) {
                $json = $l.Substring(6) | ConvertFrom-Json
                if ($json.result -and $json.result.content) {
                    $raw = $json.result.content[0].text
                    $pts = -1
                    if ($raw -match '可用积分为\s*(\d+)') {
                        $pts = [int]$matches[1]
                    }
                    return @{ Success = $true; Points = $pts; Raw = $raw }
                }
            }
        }
        return @{ Success = $false; Points = -1; Raw = $respText }
    } catch {
        return @{ Success = $false; Points = -1; Raw = $_.Exception.Message }
    }
}

$cfg = Load-Config

switch ($Action.ToLower()) {
    "list" {
        Write-Output "================================ 北大法宝 MCP 密钥池 ================================"
        if ($cfg.keys.Count -eq 0) {
            Write-Output "密钥池当前为空。可运行: manage_keys.ps1 add <token> [-Name <名称>] 添加新密钥。"
            return
        }
        $i = 0
        $rows = @()
        foreach ($k in $cfg.keys) {
            $isActive = ($i -eq $cfg.currentIndex)
            $tokenMasked = if ($k.token.Length -gt 12) {
                $k.token.Substring(0, 8) + "..." + $k.token.Substring($k.token.Length - 4)
            } else { $k.token }
            
            $hasWebAuth = (-not [string]::IsNullOrWhiteSpace($k.webToken) -or -not [string]::IsNullOrWhiteSpace($k.webCookie))
            
            $rows += [PSCustomObject]@{
                Index = $i
                Active = if ($isActive) { "★ 激活中" } else { "  备用" }
                Name = $k.name
                Token = $tokenMasked
                Status = $k.status
                Points = if ($k.lastPoints -ge 0) { $k.lastPoints } else { "未测" }
                ClaimDate = if ($k.lastDailyClaimDate) { $k.lastDailyClaimDate } else { "未领" }
                AutoClaim = if ($hasWebAuth) { "已启用" } else { "未配置" }
            }
            $i++
        }
        $rows | Format-Table -AutoSize
        Write-Output "当前激活密钥序号: $($cfg.currentIndex) ($($cfg.keys[$cfg.currentIndex].token))"
        Write-Output "--------------------------------------------------------------------------------------"
    }

    "add" {
        $newToken = if ($Target) { $Target.Trim() } else { "" }
        if ([string]::IsNullOrWhiteSpace($newToken)) {
            Write-Output "错误: 请提供要添加的密钥 Token，例如: manage_keys.ps1 add <token> [-Name <名称>]"
            exit 1
        }

        # Check duplicate
        $existing = $cfg.keys | Where-Object { $_.token -eq $newToken }
        if ($existing) {
            Write-Output "提示: 密钥已存在于密钥池中: $($existing.name) ($newToken)"
            return
        }

        $id = "key_" + ($cfg.keys.Count + 1)
        $keyName = if ($Name) { $Name } else { "备用密钥 $($cfg.keys.Count + 1)" }

        Write-Log "正在探测新密钥的积分余额..."
        $balInfo = Query-PkulawBalance -Token $newToken
        $pts = $balInfo.Points
        $status = "idle"
        if ($pts -eq 0) {
            $status = "exhausted"
            Write-Log "新密钥可用积分为 0"
        } elseif ($pts -gt 0) {
            $status = "active"
            Write-Log "新密钥可用积分: $pts"
        }

        $newKeyObj = @{
            id = $id
            token = $newToken
            name = $keyName
            status = $status
            lastPoints = $pts
            lastChecked = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
            lastDailyClaimDate = ""
            lastClaimResult = ""
            webToken = $WebToken
            webCookie = $WebCookie
            note = if ($balInfo.Raw) { $balInfo.Raw } else { "" }
        }

        $cfg.keys = @($cfg.keys) + @($newKeyObj)
        $newIdx = $cfg.keys.Count - 1

        # Check if current active key is exhausted, or if MakeActive was requested
        $currentKey = $cfg.keys[$cfg.currentIndex]
        $shouldActivate = $MakeActive -or ($currentKey.status -eq "exhausted" -and $pts -gt 0)

        if ($shouldActivate) {
            $cfg.currentIndex = $newIdx
            Save-Config $cfg
            Update-McpConfig -NewToken $newToken
            Write-Log "已自动将新密钥 [$keyName] 设为当前激活密钥！"
            # Trigger daily claim for the newly activated key
            Write-Log "触发新激活密钥的每日积分领取..."
            & powershell -NoProfile -ExecutionPolicy Bypass -File $claimScriptPath -KeyToken $newToken
        } else {
            Save-Config $cfg
            Write-Log "已成功添加新密钥 [$keyName] 到备用密钥池。"
        }
        Write-Output "操作完成。"
    }

    "switch" {
        $targetIdent = if ($Target) { $Target.Trim() } else { "" }
        if ([string]::IsNullOrWhiteSpace($targetIdent)) {
            Write-Output "错误: 请指定要切换的目标序号或 Token，例如: manage_keys.ps1 switch 1"
            exit 1
        }

        $targetIdx = -1
        if ($targetIdent -match '^\d+$') {
            $targetIdx = [int]$targetIdent
        } else {
            for ($i = 0; $i -lt $cfg.keys.Count; $i++) {
                if ($cfg.keys[$i].token -eq $targetIdent -or $cfg.keys[$i].id -eq $targetIdent) {
                    $targetIdx = $i
                    break
                }
            }
        }

        if ($targetIdx -lt 0 -or $targetIdx -ge $cfg.keys.Count) {
            Write-Output "错误: 未找到对应的密钥: $targetIdent"
            exit 1
        }

        $cfg.currentIndex = $targetIdx
        $activeKey = $cfg.keys[$targetIdx]
        Save-Config $cfg
        Update-McpConfig -NewToken $activeKey.token
        Write-Log "已成功切换激活密钥为: [$($activeKey.name)] ($($activeKey.token))"

        # Check and trigger daily points claim for new key
        Write-Log "检查并触发新激活密钥的每日积分领取..."
        & powershell -NoProfile -ExecutionPolicy Bypass -File $claimScriptPath -KeyToken $activeKey.token
        Write-Output "密钥切换完成！"
    }

    "remove" {
        $targetIdent = if ($Target) { $Target.Trim() } else { "" }
        if ([string]::IsNullOrWhiteSpace($targetIdent)) {
            Write-Output "错误: 请指定要移除的密钥序号或 Token，例如: manage_keys.ps1 remove 1"
            exit 1
        }

        $targetIdx = -1
        if ($targetIdent -match '^\d+$') {
            $targetIdx = [int]$targetIdent
        } else {
            for ($i = 0; $i -lt $cfg.keys.Count; $i++) {
                if ($cfg.keys[$i].token -eq $targetIdent -or $cfg.keys[$i].id -eq $targetIdent) {
                    $targetIdx = $i
                    break
                }
            }
        }

        if ($targetIdx -lt 0 -or $targetIdx -ge $cfg.keys.Count) {
            Write-Output "错误: 未找到对应的密钥: $targetIdent"
            exit 1
        }

        $removed = $cfg.keys[$targetIdx]
        $newKeys = @()
        for ($i = 0; $i -lt $cfg.keys.Count; $i++) {
            if ($i -ne $targetIdx) {
                $newKeys += $cfg.keys[$i]
            }
        }
        $cfg.keys = $newKeys

        if ($cfg.currentIndex -ge $cfg.keys.Count) {
            $cfg.currentIndex = [Math]::Max(0, $cfg.keys.Count - 1)
        }

        Save-Config $cfg
        Write-Log "已移除密钥: [$($removed.name)] ($($removed.token))"

        if ($cfg.keys.Count -gt 0) {
            $newActive = $cfg.keys[$cfg.currentIndex]
            Update-McpConfig -NewToken $newActive.token
            Write-Log "当前激活密钥变更为: [$($newActive.name)] ($($newActive.token))"
        }
        Write-Output "密钥移除完成。"
    }

    "check-balance" {
        Write-Output "正在查询法宝账户积分余额..."
        $targets = @()
        if ($All) {
            $targets = $cfg.keys
        } elseif (-not [string]::IsNullOrWhiteSpace($Target)) {
            $matched = $cfg.keys | Where-Object { $_.token -eq $Target -or $_.id -eq $Target }
            if ($matched) { $targets = @($matched) } else { $targets = @($cfg.keys[$cfg.currentIndex]) }
        } else {
            $targets = @($cfg.keys[$cfg.currentIndex])
        }

        foreach ($k in $targets) {
            Write-Output "--------------------------------------------------"
            Write-Output "查询密钥: [$($k.name)] ($($k.token))"
            $info = Query-PkulawBalance -Token $k.token
            $k.lastChecked = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
            if ($info.Success) {
                $k.lastPoints = $info.Points
                if ($info.Points -eq 0) {
                    $k.status = "exhausted"
                } elseif ($info.Points -gt 0) {
                    $k.status = "active"
                }
                Write-Output $info.Raw
            } else {
                Write-Output "查询失败: $($info.Raw)"
            }
        }
        Save-Config $cfg
        Write-Output "--------------------------------------------------"
        Write-Output "余额核验完成。"
    }

    "set-web-auth" {
        $targetIdent = if ($Target) { $Target.Trim() } else { "" }
        $targetKey = $null
        if ([string]::IsNullOrWhiteSpace($targetIdent)) {
            $targetKey = $cfg.keys[$cfg.currentIndex]
        } elseif ($targetIdent -match '^\d+$') {
            $idx = [int]$targetIdent
            if ($idx -ge 0 -and $idx -lt $cfg.keys.Count) { $targetKey = $cfg.keys[$idx] }
        } else {
            $targetKey = $cfg.keys | Where-Object { $_.token -eq $targetIdent -or $_.id -eq $targetIdent } | Select-Object -First 1
        }

        if (-not $targetKey) {
            Write-Output "错误: 未找到目标密钥。"
            exit 1
        }

        if ($WebToken) { $targetKey.webToken = $WebToken }
        if ($WebCookie) { $targetKey.webCookie = $WebCookie }

        Save-Config $cfg
        Write-Log "已为密钥 [$($targetKey.name)] 更新 Web 认证凭据。"
        Write-Output "Web 凭据保存成功！"
    }

    "claim" {
        Write-Output "正在触发每日积分领取..."
        $argsList = @()
        if ($All) { $argsList += "-All" }
        if ($Force) { $argsList += "-Force" }
        if ($OpenBrowser) { $argsList += "-OpenBrowser" }
        if ($Target) { $argsList += "-KeyToken", $Target }
        if ($WebToken) { $argsList += "-WebToken", $WebToken }
        if ($WebCookie) { $argsList += "-WebCookie", $WebCookie }

        & powershell -NoProfile -ExecutionPolicy Bypass -File $claimScriptPath @argsList
    }

    "sync-config" {
        $activeKey = $cfg.keys[$cfg.currentIndex]
        if ($activeKey) {
            Update-McpConfig -NewToken $activeKey.token
            Write-Output "已将当前激活密钥 [$($activeKey.name)] ($($activeKey.token)) 同步至 mcp_config.json。"
        }
    }

    default {
        Write-Output @"
北大法宝 MCP 密钥管理脚本用法:
  manage_keys.ps1 list                                     列出所有密钥及状态与积分
  manage_keys.ps1 add <token> [-Name <名称>] [-MakeActive] 添加新密钥并自动测算积分
  manage_keys.ps1 switch <序号或Token>                     手动切换激活密钥并触发每日领积分
  manage_keys.ps1 check-balance [-All]                     刷新查询密钥积分余额
  manage_keys.ps1 remove <序号或Token>                     移除指定密钥
  manage_keys.ps1 claim [-All] [-Force] [-OpenBrowser]     执行每日积分领取
  manage_keys.ps1 set-web-auth <序号> -WebToken <JWT>      绑定官网登录Token以实现全自动每日静默领取
  manage_keys.ps1 sync-config                              强制同步当前激活密钥至 mcp_config.json
"@
    }
}
