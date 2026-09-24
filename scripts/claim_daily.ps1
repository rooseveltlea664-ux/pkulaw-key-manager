param(
    [string]$KeyToken = "",
    [switch]$All,
    [switch]$Force,
    [switch]$OpenBrowser,
    [string]$WebToken = "",
    [string]$WebCookie = ""
)

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$configPath = "C:\Users\HUAWEI\.gemini\config\pkulaw_keys.json"
$logPath = "C:\Users\HUAWEI\.gemini\config\pkulaw_bridge.log"

function Write-Log {
    param([string]$Message)
    $ts = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    $logLine = "[$ts] $Message"
    Add-Content -Path $logPath -Value $logLine -Encoding UTF8 -ErrorAction SilentlyContinue
    Write-Output $logLine
}

if (-not (Test-Path $configPath)) {
    Write-Log "错误: 密钥配置文件不存在: $configPath"
    exit 1
}

$today = (Get-Date).ToString("yyyy-MM-dd")
$config = Get-Content -Path $configPath -Raw -Encoding UTF8 | ConvertFrom-Json

$targets = @()
if ($All) {
    $targets = $config.keys
} elseif (-not [string]::IsNullOrWhiteSpace($KeyToken)) {
    $matched = $config.keys | Where-Object { $_.token -eq $KeyToken -or $_.id -eq $KeyToken }
    if ($matched) {
        $targets = @($matched)
    } else {
        Write-Log "警告: 未找到匹配密钥 $KeyToken，使用当前激活密钥"
        $targets = @($config.keys[$config.currentIndex])
    }
} else {
    $targets = @($config.keys[$config.currentIndex])
}

$results = @()

foreach ($k in $targets) {
    $keyName = if ($k.name) { $k.name } else { $k.token.Substring(0, [Math]::Min(8, $k.token.Length)) }
    Write-Log "正在处理密钥 [$keyName] ($($k.token)) 的每日积分领取..."

    if ($k.lastDailyClaimDate -eq $today -and -not $Force) {
        $msg = "密钥 [$keyName] 今日 ($today) 已领取过每日积分，跳过重复领取。"
        Write-Log $msg
        $results += @{ Key = $k.token; Name = $keyName; Success = $true; Message = $msg }
        continue
    }

    $jwt = if ($WebToken) { $WebToken } else { $k.webToken }
    $cookie = if ($WebCookie) { $WebCookie } else { $k.webCookie }

    $claimSuccess = $false
    $claimMessage = ""

    if (-not [string]::IsNullOrWhiteSpace($jwt) -or -not [string]::IsNullOrWhiteSpace($cookie)) {
        try {
            $claimUrl = "https://gateway.pkulaw.com/api-portal/rewards/daily/claim"
            $headers = @{
                "Accept" = "application/json"
                "Content-Type" = "application/json"
            }
            if (-not [string]::IsNullOrWhiteSpace($jwt)) {
                $headers["Authorization"] = "Bearer $jwt"
            }
            if (-not [string]::IsNullOrWhiteSpace($cookie)) {
                $headers["Cookie"] = $cookie
            }

            $bodyJson = "{}"
            $resp = Invoke-RestMethod -Uri $claimUrl -Method Post -Headers $headers -Body $bodyJson -TimeoutSec 10 -ErrorAction Stop
            
            if ($resp.code -eq 200 -or $resp.code -eq 0 -or $resp.success -eq $true) {
                $claimSuccess = $true
                $data = $resp.data
                if ($data.alreadyClaimed) {
                    $claimMessage = "今日已成功领取过每日积分 (已领天数: $($data.claimedDays))"
                } else {
                    $claimMessage = "每日积分领取成功！获得: $($data.grantedPoints) 积分，当前账户余额: $($data.balanceAfter) 积分"
                }
                $k.lastDailyClaimDate = $today
                $k.lastClaimResult = $claimMessage
                if ($k.status -eq "exhausted" -and $data.balanceAfter -gt 0) {
                    $k.status = "active"
                }
                Write-Log "[$keyName] $claimMessage"
            } else {
                $claimMessage = "领取接口返回失败: code=$($resp.code), msg=$($resp.message)"
                Write-Log "[$keyName] $claimMessage"
                $k.lastClaimResult = $claimMessage
            }
        } catch {
            $errMsg = $_.Exception.Message
            $claimMessage = "调用领取接口异常: $errMsg"
            Write-Log "[$keyName] $claimMessage"
            $k.lastClaimResult = $claimMessage
        }
    } else {
        $claimMessage = "未配置Web登录凭据 (webToken/webCookie)。请访问 https://mcp.pkulaw.com/console/points 领取每日福利积分，或通过 manage_keys.ps1 set-web-auth 绑定凭据以开启全自动静默领取。"
        Write-Log "[$keyName] $claimMessage"
        $k.lastClaimResult = $claimMessage
    }

    if ($OpenBrowser) {
        Write-Log "正在打开 Microsoft Edge 浏览器访问北大法宝控制台积分页面..."
        Start-Process "msedge.exe" "https://mcp.pkulaw.com/console/points"
    }

    $results += @{
        Key = $k.token
        Name = $keyName
        Success = $claimSuccess
        Message = $claimMessage
    }
}

$config.lastGlobalClaimDate = $today
$updatedJson = $config | ConvertTo-Json -Depth 10
[System.IO.File]::WriteAllText($configPath, $updatedJson, [System.Text.Encoding]::UTF8)

Write-Log "每日领取处理完成。"
$results | ForEach-Object {
    [PSCustomObject]$_
}
