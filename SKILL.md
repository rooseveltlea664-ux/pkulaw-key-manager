---
name: pkulaw-key-manager
description: 北大法宝 (pkulaw) MCP 密钥管理与自动轮换运维技能。实现三大核心功能：(1) 在 Antigravity 每天第一次需要调用北大法宝 MCP 或切换密钥时，自动在北大法宝官网领取每日福利积分；(2) 当调用北大法宝 MCP 提示积分不够时，自动无感替换新密钥并立即重试；(3) 支持添加多个北大法宝 MCP 密钥构成密钥池，实现多密钥轮换与余额监控。
metadata:
  short-description: 北大法宝MCP多密钥自动轮换、积分自动领取与余额监控
---

# 北大法宝 MCP 密钥管理与自动轮换技能 (pkulaw-key-manager)

本 Skill 为 Antigravity 接入北大法宝（pkulaw）MCP 服务提供全自动的**密钥轮换**、**积分监控**以及**每日官网福利积分自动领取**能力。

---

## 一、核心功能架构

```mermaid
flowchart TD
    UserReq["用户法律检索或工具调用请求"] --> Bridge["pkulaw_bridge.ps1 智能网关桥接器"]
    Bridge --> CheckDaily{"今日首次调用 / 切换新密钥?"}
    CheckDaily -- 是 --> AutoClaim["自动调用 claim_daily.ps1<br/>在法宝官网领取每日福利积分"]
    CheckDaily -- 否 --> ExecReq["向法宝 APIM 网关发送请求"]
    AutoClaim --> ExecReq
    ExecReq --> CheckResp{"返回结果是否提示<br/>积分不足 / 401 90001?"}
    CheckResp -- 否 (正常) --> SuccessOutput["输出标准 JSON-RPC 结果<br/>返回给 Antigravity"]
    CheckResp -- 是 (积分耗尽) --> AutoRotate["自动将当前密钥标记为 exhausted<br/>从 pkulaw_keys.json 选取下一可用备用密钥"]
    AutoRotate --> HasNext{"是否存在可用备用密钥?"}
    HasNext -- 存在 --> SyncConfig["更新激活密钥<br/>自动同步 mcp_config.json<br/>触发新密钥每日领积分"]
    SyncConfig --> RetryReq["原地自动重试原请求 (Zero Downtime)"]
    RetryReq --> ExecReq
    HasNext -- 全部耗尽 --> ReturnError["返回友好提示：所有密钥积分已耗尽<br/>引导充值或通过 manage_keys.ps1 添加新密钥"]
```

---

## 二、三大功能工作机制

### 1. 每日首次调用或切换密钥时，自动在官网领取积分
* **触发时机**：
  1. **每天首次调用**：当天首次有北大法宝 MCP 相关的工具调用时，系统比对当前密钥的 `lastDailyClaimDate`，若非今日，则自动触发领取。
  2. **切换密钥时**：无论是因积分耗尽自动轮换，还是用户手动执行 `switch` 切换，若新密钥今日尚未领取过，立即触发新密钥的领取。
* **官网领取接口**：
  * 状态检测：`GET https://gateway.pkulaw.com/api-portal/rewards/daily`
  * 积分领取：`POST https://gateway.pkulaw.com/api-portal/rewards/daily/claim`
* **静默自动与交互模式**：
  * **全自动静默领取**：通过 `manage_keys.ps1 set-web-auth <序号> -WebToken <JWT>` 为密钥绑定 Web 凭据后，脚本在后台 100% 静默完成领取，积分自动到账。
  * **浏览器辅助模式**：若未配置 WebToken，脚本将自动记录状态并支持使用 `-OpenBrowser` 唤起本地 Microsoft Edge 浏览器直达 [法宝积分控制台](https://mcp.pkulaw.com/console/points) 一键手动点击。

### 2. 积分不足时自动无感替换新密钥并重试
* **精准识别积分耗尽**：
  网关桥接器 `pkulaw_bridge.ps1` 实时捕获以下特征：
  * HTTP 状态码 401/403/429
  * 错误码 `90001`、`Unclassified Authentication Failure`
  * 错误详情含 `remaining points`、`积分不足`、`可用积分为 0`、`请到门户充值`
* **秒级无感轮换 (Zero Downtime)**：
  * 发生积分不足时，当前工具调用**不会直接报错中断**。
  * 桥接器将当前 Token 标记为 `exhausted`，立即从密钥池提取下一个处于 `idle` 或 `active` 的备用密钥。
  * 自动更新 `mcp_config.json` 与 `pkulaw_keys.json`。
  * **直接在本次调用中以新密钥原地重试**，使对话和检索流程顺畅无阻。

### 3. 多密钥池管理（添加、查询余额、轮换、移除）
* 密钥池统一保存在本地配置文件：`C:\Users\HUAWEI\.gemini\config\pkulaw_keys.json`
* 支持维护多套不同账号的北大法宝 MCP Token。
* 具备余额探测能力：添加新密钥时，自动调用 `pkulaw-account.get_points_balance` 探测剩余积分。

---

## 三、管理命令参考 (`manage_keys.ps1`)

所有命令均位于：`C:\Users\HUAWEI\.gemini\config\skills\pkulaw-key-manager\scripts\manage_keys.ps1`

### 1. 查看密钥池列表与状态
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "C:\Users\HUAWEI\.gemini\config\skills\pkulaw-key-manager\scripts\manage_keys.ps1" list
```
* 输出示例：
  ```text
  ================================ 北大法宝 MCP 密钥池 ================================
  Index Active Name        Token           Status    Points ClaimDate AutoClaim
  ----- ------ ----        -----           ------    ------ --------- ---------
      0 ★ 激活中  默认主密钥  ea4c13a2...6553 exhausted      0 2026-09-24 未配置   
      1   备用    法宝账号2   7b8c21e4...8891 active       150 2026-09-24 已启用   
  ```

### 2. 添加新密钥
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "C:\Users\HUAWEI\.gemini\config\skills\pkulaw-key-manager\scripts\manage_keys.ps1" add "<NEW_TOKEN>" -Name "备用法宝密钥2"
```
* 若当前激活密钥积分为 0，新添加的密钥若有积分，将**自动设为当前激活密钥**并同步至 `mcp_config.json`。

### 3. 手动切换激活密钥
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "C:\Users\HUAWEI\.gemini\config\skills\pkulaw-key-manager\scripts\manage_keys.ps1" switch 1
```
* 支持按序号（0, 1, 2...）或完整 Token 切换。切换时会自动触发新密钥当天的每日积分领取。

### 4. 刷新查询所有密钥积分余额
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "C:\Users\HUAWEI\.gemini\config\skills\pkulaw-key-manager\scripts\manage_keys.ps1" check-balance -All
```

### 5. 绑定官网 Web 登录凭据（开启全自动每日静默领积分）
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "C:\Users\HUAWEI\.gemini\config\skills\pkulaw-key-manager\scripts\manage_keys.ps1" set-web-auth 0 -WebToken "<JWT_TOKEN>"
```

### 6. 手动触发每日领积分
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "C:\Users\HUAWEI\.gemini\config\skills\pkulaw-key-manager\scripts\manage_keys.ps1" claim -All
```

---

## 四、核心文件清单

| 文件路径 | 作用说明 |
|---|---|
| `C:\Users\HUAWEI\.gemini\config\bridges\pkulaw_bridge.ps1` | 北大法宝 MCP 统一网关桥接器，承载动态密钥解析、自动领积分触发、积分耗尽拦截与原地重试 |
| `C:\Users\HUAWEI\.gemini\config\pkulaw_keys.json` | 密钥池状态管理数据库（存储密钥列表、激活索引、积分快照、领取记录与 Web 凭据） |
| `C:\Users\HUAWEI\.gemini\config\skills\pkulaw-key-manager\scripts\manage_keys.ps1` | 密钥管理 CLI 工具（添加、列表、切换、查余额、移除） |
| `C:\Users\HUAWEI\.gemini\config\skills\pkulaw-key-manager\scripts\claim_daily.ps1` | 官网每日福利积分领取执行脚本 |
| `C:\Users\HUAWEI\.gemini\config\pkulaw_bridge.log` | 桥接与轮换运行审计日志 |
| `C:\Users\HUAWEI\.gemini\config\mcp_config.json` | Antigravity 全局 MCP 配置文件（自动同步当前激活密钥） |

---

## 五、Agent 响应指南

当用户在对话中提到：
1. **“添加北大法宝密钥” / “我有个新密钥”**：
   * 引导或直接调用 `manage_keys.ps1 add <token>`，探测积分并自动更新密钥池。
2. **“北大法宝积分不够了” / “提示积分用完”**：
   * 若用户提供了新密钥，立即运行 `manage_keys.ps1 add <token>`。
   * 若密钥池中已有备用密钥，系统会自动秒级接管，也可运行 `manage_keys.ps1 switch <序号>` 手动切换。
   * 查看当前密钥余额：运行 `manage_keys.ps1 check-balance`。
3. **“帮我领取北大法宝每日积分” / “今天领积分了吗”**：
   * 运行 `manage_keys.ps1 claim`，并汇报领取结果。
   * 提示用户可通过 `set-web-auth` 绑定 WebToken，实现每天全自动静默领取。
