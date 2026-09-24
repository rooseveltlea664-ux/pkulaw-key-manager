# pkulaw-key-manager

[![Antigravity Skill](https://img.shields.io/badge/Antigravity-Skill-blue.svg)](https://github.com/)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)
[![Platform](https://img.shields.io/badge/Platform-Windows%20%7C%20PowerShell-blue)](https://microsoft.com)

北大法宝 (pkulaw) MCP 密钥池管理、智能自动轮换与官网福利积分自动领取技能。

专为 Google Antigravity / Claude Code / Cursor 等 MCP 客户端设计，解决北大法宝 API 积分易耗尽、多账号轮换繁琐以及每日赠送积分需手动领取的痛点。

---

## 🌟 核心特性

1. **每日首次调用自动领积分**
   * 每天第一次调用北大法宝 MCP 服务时，后台自动触发官方福利积分领取接口（每日赠送 10,000 积分），无需人工登录网页打卡。
2. **积分不足秒级无感轮换 (Zero Downtime Failover)**
   * 当调用遇到 `401 Unauthorized`、`90001`、`remaining points` 或积分耗尽错误时，桥接器自动捕获并在毫秒级切换至密钥池中的下一个备用密钥。
   * **原地重试机制**：无需用户重新发送问题，系统在当前请求生命周期内自动使用新密钥重试，检索工作流零中断。
3. **切换密钥自动补给**
   * 轮换至新密钥时，若该密钥今日尚未领取过福利积分，系统会自动优先为新密钥执行官网领取，最大化利用免费配额。
4. **多密钥池化管理**
   * 支持添加任意数量的北大法宝 MCP 密钥（主账号、备用账号1、备用账号2...）。
   * 提供 CLI 命令行工具（`manage_keys.ps1`），支持快速增删查改、在线探测积分余额、手动切换和 Web 认证凭据绑定。
5. **隐私与安全保护**
   * 本地敏感信息隔离：Token、JWT 与会话凭据仅保存在本机 `pkulaw_keys.json` 中，默认加入 `.gitignore`，绝不上传云端或泄露至代码仓库。

---

## 🏗️ 架构原理解析

```mermaid
flowchart TD
    UserReq["用户法律检索或工具调用请求"] --> Bridge["pkulaw_bridge.ps1 智能网关桥接器"]
    Bridge --> DailyCheck{"今日首次调用 / 切换新密钥?"}
    DailyCheck -- 是 --> AutoClaim["自动调用 claim_daily.ps1<br/>官网领取每日福利积分 (10000分)"]
    DailyCheck -- 否 --> APICall["向北大法宝 APIM 网关发起请求"]
    AutoClaim --> APICall
    APICall --> RespCheck{"HTTP 响应是否提示<br/>积分不足 / 401 90001?"}
    RespCheck -- 正常 --> ReturnData["输出标准 JSON-RPC 结果给 Antigravity"]
    RespCheck -- 积分不足 --> Rotate["将当前 Token 标记为 exhausted<br/>从 pkulaw_keys.json 提取下一个可用备用密钥"]
    Rotate --> HasNext{"是否存在可用备用密钥?"}
    HasNext -- 存在 --> SyncConfig["设为激活密钥并同步 mcp_config.json<br/>自动为新密钥领取今日官网积分"]
    SyncConfig --> Retry["原地实时重试本次请求 (Zero Downtime)"]
    Retry --> APICall
    HasNext -- 全部耗尽 --> FriendlyErr["返回标准 JSON-RPC 错误提示：<br/>所有密钥均已耗尽，引导添加新密钥或充值"]
```

---

## 📁 目录结构

```text
pkulaw-key-manager/
├── SKILL.md                          # Antigravity 技能清单与 Agent 提示词配置
├── install.ps1                       # 一键本地安装/部署脚本
├── bridges/
│   └── pkulaw_bridge.ps1             # 智能网关桥接器 (支持多密钥解析、积分拦截与原地重试)
├── scripts/
│   ├── manage_keys.ps1               # 密钥池管理 CLI 工具 (添加/查看/切换/查余额)
│   └── claim_daily.ps1               # 官网福利积分自动领取脚本
├── config/
│   ├── pkulaw_keys.example.json      # 密钥池配置文件模板 (脱敏)
│   └── mcp_config.example.json       # Antigravity MCP 配置文件模板
├── .gitignore                        # Git 忽略文件配置 (防止私有 Token 泄露)
├── LICENSE                           # MIT 开源许可证
└── README.md                         # 项目使用说明文档
```

---

## 🚀 快速安装与配置

### 1. 克隆或下载本仓库
```bash
git clone https://github.com/rooseveltlea664-ux/pkulaw-key-manager.git
cd pkulaw-key-manager
```

### 2. 运行一键安装脚本
在 PowerShell 中运行：
```powershell
powershell -ExecutionPolicy Bypass -File .\install.ps1
```
> 安装脚本将自动将桥接器复制到 `~/.gemini/config/bridges/`，将 Skill 复制到 `~/.gemini/config/skills/`，并初始化密钥池配置文件。

### 3. 添加你的北大法宝 Token
```powershell
powershell -ExecutionPolicy Bypass -File "C:\Users\<用户名>\.gemini\config\skills\pkulaw-key-manager\scripts\manage_keys.ps1" add "<你的Token>" -Name "主账号"
```

### 4. （可选）配置官网 WebToken 开启全自动后台静默领积分
登录 [北大法宝控制台](https://mcp.pkulaw.com/console/points)，按 `F12` 在网络（Network）标签页中右键任意请求（如 `daily`），选择 **“以 cURL 格式复制”**，获取请求头中的 `Authorization: Bearer <JWT>`，然后运行：
```powershell
powershell -ExecutionPolicy Bypass -File "C:\Users\<用户名>\.gemini\config\skills\pkulaw-key-manager\scripts\manage_keys.ps1" set-web-auth 0 -WebToken "<你的JWT>"
```

---

## 💻 常用 CLI 管理命令

所有操作均可通过 `manage_keys.ps1` 完成：

| 功能 | 命令示例 |
|---|---|
| **查看密钥池列表** | `manage_keys.ps1 list` |
| **添加新密钥** | `manage_keys.ps1 add "<Token>" -Name "备用账号2"` |
| **手动切换密钥** | `manage_keys.ps1 switch 1` |
| **查询所有密钥积分** | `manage_keys.ps1 check-balance -All` |
| **手动触发领积分** | `manage_keys.ps1 claim -All` |
| **绑定 Web 凭据** | `manage_keys.ps1 set-web-auth 0 -WebToken "<JWT>"` |
| **移除指定密钥** | `manage_keys.ps1 remove 1` |

---

## 🔒 隐私声明

* 本项目严格遵循安全设计，所有 Token、Cookie 及个人信息均保存在本地计算机上。
* 请勿在公共 Issue 或 Pull Request 中粘贴包含个人手机号或 Bearer Token 的内容。

## 📄 开源许可证

本项目采用 [MIT License](LICENSE) 授权。
