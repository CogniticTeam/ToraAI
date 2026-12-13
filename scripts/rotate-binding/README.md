# 通过 SSH 轮换服务器密钥

`rotate-binding.sh` 在本机运行：它把 `rotate-binding.mjs` 临时上传到 API 服务器，在服务器上轮换 `bindings.json`（自托管服务启动时由 `TORA_BINDINGS_FILE` 读取一次）里的**一个**密钥，结束后删除上传的脚本。

脚本里没有服务器地址、用户名、路径或服务名，全部通过环境变量传入。建议把它们写进一个**不提交**的文件，例如 `~/.config/covey/rotate.env`，用时 `source`。

模型渠道密钥（DeepSeek、枢流云等）请优先在管理后台「模型与渠道」里换，那里保存即生效、可以一键回滚，见 `docs/remote-model-catalog.md`。这个脚本用于其他密钥，以及渠道还在引用环境变量时的回退值。

## 流程

1. 校验变量名在白名单里（管理密钥 `ADMIN_TOKEN` / `ADMIN_TOKEN_SHA256` 和加密主密钥 `MODEL_CATALOG_ENCRYPTION_KEY` 永远不能改）。
2. 读取新值：终端里隐藏输入两次；或从管道读取。新值不会出现在命令行参数、日志、终端输出或 shell 历史里。
3. 备份 `bindings.json` 到同目录的 `bindings.json.bak-<UTC 时间>`，权限 600。
4. 写入临时文件（权限 600，保留原文件的属主），`fsync` 后 `rename` 覆盖，保证原子性。
5. 执行重启命令，然后做健康检查（默认最多 20 次，每次间隔 1.5 秒）。
6. 重启失败或健康检查不通过：自动恢复原文件、再次重启并检查。

## 配置

| 变量 | 说明 |
|---|---|
| `ROTATE_SSH_TARGET` | ssh 目标，推荐用 `~/.ssh/config` 里的别名（必填） |
| `ROTATE_BINDINGS_FILE` | 服务器上 bindings.json 的路径（必填） |
| `ROTATE_RESTART_CMD` | 服务器上的重启命令，例如 `systemctl restart <服务名>`（必填） |
| `ROTATE_HEALTH_URL` | 在服务器上能访问的健康检查地址，例如本机端口的 `/health`；或用 `ROTATE_HEALTH_CMD` 给一条退出码为 0 即健康的命令（二选一） |
| `ROTATE_EXPECT_EDITION` | 可选，健康检查 JSON 里的 `edition` 必须等于它（`china` 或 `global`） |
| `ROTATE_HEALTH_ATTEMPTS` / `ROTATE_HEALTH_INTERVAL_MS` | 可选，检查次数和间隔 |
| `ROTATE_REMOTE_NODE` | 可选，服务器上的 node 路径，默认 `node` |
| `ROTATE_REMOTE_PREFIX` | 可选，例如 `sudo -n`；不能是会要密码的命令 |
| `ROTATE_SSH_OPTS` | 可选，额外的 ssh/scp 参数 |

## 用法

```bash
source ~/.config/covey/rotate.env
```

先演练（会读取并校验新值，但不写文件、不重启）：

```bash
sh scripts/rotate-binding/rotate-binding.sh RESEND_API_KEY --dry-run
```

正式轮换（提示时输入新值，不回显）：

```bash
sh scripts/rotate-binding/rotate-binding.sh RESEND_API_KEY
```

多行的值（`APPLE_PRIVATE_KEY`）只能从管道传入：

```bash
cat AuthKey.p8 | sh scripts/rotate-binding/rotate-binding.sh APPLE_PRIVATE_KEY
```

变量原本不在 bindings.json 里时需要加 `--allow-new`。

可轮换的变量：`RESEND_API_KEY`、`TURNSTILE_SECRET`、`GITHUB_CLIENT_SECRET`、`APPLE_CLIENT_SECRET`、`APPLE_PRIVATE_KEY`、`AFD_TOKEN`、`AFD_WEBHOOK_KEY`、`DOUBAO_REALTIME_API_KEY`、`DOUBAO_REALTIME_ACCESS_TOKEN`、`OPENAI_REALTIME_API_KEY`、`OPENAI_API_KEY`、`MESSAGE_TRANSLATION_API_KEY`、`ZHIPU_API_KEY`、`MOBILE_CHINA_RELAY_KEY`、`POLL_FRAUD_SECRET`、`TORA_WEB_GUEST_SECRET`、`TORA_IOS_OPENAI_API_KEY`，以及模型渠道的环境变量回退值 `DEEPSEEK_API_KEY`、`SHULIUYUN_*_API_KEY`。

注意：`MOBILE_CHINA_RELAY_KEY` 必须是 64 位小写十六进制，并且国内中转一侧要同时换成同一个值，否则国内版 iOS 官方模型会不可用。

## 退出码

| 码 | 含义 |
|---|---|
| 0 | 成功（或演练完成） |
| 2 | 参数错误（包括把新值写在了命令行上） |
| 3 | 变量名不允许，或不存在且没有 `--allow-new` |
| 4 | 新值无效：空、多行、首尾空白、格式不对、与当前值相同 |
| 5 | bindings.json 读不到或格式无效 |
| 6 | 新值没通过检查，**已自动回滚**，服务正常 |
| 7 | 已恢复原文件，但服务仍不健康，需要立即人工处理 |

## 手动回滚

每次轮换都会留下 `bindings.json.bak-<时间>`。成功后确认一切正常再删掉它（里面是旧密钥）。需要手动回滚时，在服务器上：

```bash
sudo install -m 600 -o <属主> -g <属组> bindings.json.bak-<时间> bindings.json
```

然后执行与 `ROTATE_RESTART_CMD` 相同的重启命令并检查健康状态。

## 测试

离线测试用临时目录模拟服务器，用本地命令模拟重启、健康检查和 ssh/scp，不连接任何服务器：

```bash
node --test scripts/rotate-binding/rotate-binding.test.mjs
```
