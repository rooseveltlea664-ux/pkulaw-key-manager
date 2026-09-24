param([switch]$Force)
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

Write-Output "正在安装 pkulaw-key-manager 技能到当前用户的 Antigravity 环境..."

$userHome = $env:USERPROFILE
$targetSkills = Join-Path $userHome ".gemini\config\skills\pkulaw-key-manager"
$targetBridges = Join-Path $userHome ".gemini\config\bridges"
$targetKeys = Join-Path $userHome ".gemini\config\pkulaw_keys.json"

New-Item -ItemType Directory -Force -Path $targetSkills | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $targetSkills "scripts") | Out-Null
New-Item -ItemType Directory -Force -Path $targetBridges | Out-Null

Copy-Item "SKILL.md" (Join-Path $targetSkills "SKILL.md") -Force
Copy-Item "scripts\manage_keys.ps1" (Join-Path $targetSkills "scripts\manage_keys.ps1") -Force
Copy-Item "scripts\claim_daily.ps1" (Join-Path $targetSkills "scripts\claim_daily.ps1") -Force
Copy-Item "bridges\pkulaw_bridge.ps1" (Join-Path $targetBridges "pkulaw_bridge.ps1") -Force

if (-not (Test-Path $targetKeys)) {
    Copy-Item "config\pkulaw_keys.example.json" $targetKeys -Force
    Write-Output "已初始化默认配置文件: $targetKeys"
}

Write-Output "安装完成！可在 Antigravity 中直接使用 pkulaw-key-manager 技能。"
