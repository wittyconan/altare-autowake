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


## 2026-12-31 实测结论（已部署）

- GitHub runner 直连 console.altare.gg/api 与 altare.gg/install.sh 均被 Cloudflare 403 挑战拦截；改用仓库内 vendored 官方 altr 0.8.1 二进制（bin/altr，sha256 校验），altr 在 runner 上可用。
- 仓库 wittyconan/altare-autowake：workflow 每 15 分钟巡检 net3(400)+bond(200)，连挂 3 次用 altr server start 开机；Secret ALTARE_TOKEN（autowake2，view/power/schedules/console，只限 Altare-SG，永不过期），Variable ALTARE_APP_NAME=Altare-SG。TG Secrets 未填，无 TG 通知。
- altr server cmd 即使带 servers:console 仍 Unauthorized，恢复命令不靠它。
- Altare 原生 Schedule autowake-native 每 5 分钟：power start + 延时 60 秒执行恢复命令（起 crond + altare-watchdog.sh）。面板直接建 */5 报错，须先建每小时再改 */5；改 */15 保存多次失败，保持 */5。
- 停机演练两阶段均成功：(1) 面板停机后手动 GitHub check 检出 530、altr 开机、约 1.5 分钟恢复；(2) 禁用 workflow 后停机，原生 Schedule 约 5 分钟内自拉起。

## GitHub 独当一面版（2026-12-31）

- workflow 每 15 分钟巡检（sparse checkout，只取 scripts+state；altr 二进制仅在真停机时才下载校验），健康时只发 2 个 curl 就退出，最低消耗。
- 自适应：停机/恢复事件写入 state/history.csv 并由 workflow 自动 commit 回仓库；若近 30 天当前 UTC 小时 ±1h 内有 ≥2 次真实停机，该轮改为密切监视约 12 分钟（每 60 秒查、确认挂了立即开机），其余时间保持低频。
- 每日 03:17 UTC 更新 time.txt 并 commit，防止仓库 60 天无活动被 GitHub 禁用定时 workflow。
- 机内状态监控 /usr/local/bin/altare-state-monitor.sh：15 秒心跳，恢复后在 /var/log/altare-state/events.log 记录最后心跳、恢复时间、间隔与类型（整机重建/暂停冻结）；cron 每分钟保活（pgrep 模式须用 [.] 防自匹配）。
- 助手公钥已加入 Altare-SG /root/.ssh/authorized_keys，可 SSH 代办（172.241.7.103:25422，经 egress 代理 CONNECT）。
