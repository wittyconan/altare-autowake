# Altare 自动唤醒 + 保活（不用 VPS）

三层防线，全部免费、不用任何 VPS：

1. **机内看门狗**（已装）：cron 每分钟查 sing-box / net3 连接器 / pansou / nginx，死了自动拉起。防进程死。
2. **Altare 原生 Schedule**（本包 setup 创建）：平台侧每 10 分钟执行 `power start` + 60 秒后恢复命令。整机被停也能被平台自己拉起来，恢复命令把 crond 和全部服务带起来。
3. **GitHub Actions 外部巡检**（本包 workflow）：每 10 分钟测 net3（期望 400）和 982694.bond（期望 200），连续 3 次不健康才调 Altare API 开机 + 跑恢复 Schedule + 验证恢复，成功/失败都发 TG。防平台 Schedule 没触发、节点排队等情况。

保活口径：Pause when idle 已确认关闭，不需要刷 CPU/流量假装活跃；巡检请求本身就是正常健康检查，整机被停后 10 分钟内自动恢复。

## 部署步骤（约 5 分钟）

### 1. 建 Altare API token
Altare 控制台 → **Team → Settings → API tokens** → Create token：
- 名字：`autowake`
- 权限选 **Custom**，只勾：`servers:view`、`servers:power`、`servers:schedules`
- 范围：**Only some apps**，只选这台 sandbox
- 有效期：1 年或永不过期
- token 只显示一次，复制备用。**不要发到聊天里。**

### 2. 建 GitHub 仓库
- 新建仓库 `altare-autowake`，**Public**（公开仓库 Actions 分钟数不限；私有仓库每月 2000 分钟，*/10 巡检不够用。代码里没有任何密钥，密钥都在 Secrets）。
- 把本包全部文件传上去（`.github/workflows/altare-autowake.yml`、`scripts/` 两个脚本）。
- 仓库 **Settings → Secrets and variables → Actions**：
  - Secrets：`ALTARE_TOKEN` = 上一步的 token；`TG_BOT_TOKEN`、`TG_CHAT_ID` = 你现有的 TG 通知机器人（可选，不填就不发 TG）。
  - Variables：`ALTARE_APP_NAME` = 这台 sandbox 在 Altare 面板里的名字（必须一字不差）。

### 3. 一次性 setup
仓库 **Actions → altare-autowake → Run workflow**，mode 选 **setup**，运行。
成功输出里有 `SETUP DONE` 和两个 Schedule（`autowake-10min`、`restore-now`）。
setup 可重复跑，不会建重复 Schedule。

### 4. 验证（重要，别跳过）
1. 先手动 Run workflow，mode=check：服务正常时输出 `OK, nothing to do.`。
2. 真停机演练：面板里 Stop 这台 sandbox，等 1 分钟确认 net3 回 530，然后手动 Run workflow mode=check，应看到 power start → restore → Recovered，TG 收到通知。或者什么都不做，等最多 10 分钟看原生 Schedule / 定时巡检自动拉起。
3. 演练时顺便确认恢复命令真的在 sandbox 里执行了（服务全起 = 执行了）。如果开机了但服务没起，说明 console command 不是 shell 执行方式，把 Actions 日志贴回来改走 SSH 方案。

## 说明与限制

- GitHub 定时任务最密 5 分钟，且高峰期可能延迟几分钟；这里用 */10，恢复延迟上限约 10-15 分钟。想要 1 分钟级可换 Cloudflare Workers Cron（免费），逻辑相同。
- 节点满时 Altare 开机可能排队（API 回 202），脚本会继续等验证，超时发 TG 告警。
- token 泄露的影响面：只能看/开关机/改 Schedule 这一台 sandbox，改不了 SSH 密码、动不了计费。怀疑泄露就在面板 Revoke 重建，更新 GitHub Secret 即可。
- 停用：删掉两个 Schedule + 禁用 workflow 即可，互不影响。
