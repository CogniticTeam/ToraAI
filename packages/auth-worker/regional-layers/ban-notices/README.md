# 封禁 / 解封邮件通知层 + 英文邮件 + 验证码链接

当前线上：`/opt/tora-regional/mail-link-releases/20261208T173011Z`，drop-in `99-zzzzzzzzzz-tora-mail-link.conf`
（从 mail-en 层 `/opt/tora-regional/mail-en-releases/20261208T172035Z` 复制而来，下一层请从本层切）。

- `bundle/tora-mail-en.mjs`（本目录同名文件）：所有邮件的英文模板——验证码（注册/登录/重置密码/注销/QQ 注册）、
  欢迎邮件、访问暂停、访问恢复。不管用户什么语言，一律英文，发件人 `Covey <noreply@cogniticteam.com>`。
  风格参照 Claude 的通知邮件：居中插图 + 标题 + 一句说明 + 一个按钮；封禁/解封是信件式，落款 Cognitic's Safeguards Team。
- **验证码不再写进邮件**：邮件里是一次性链接 `{API}/email-code/<token>`（10 分钟有效）。打开后先显示
  “This sign-in is for the Covey app”，点按钮（POST）才显示验证码，可一键复制；GET 不泄露验证码（防邮件扫描器预取）。
  表 `email_code_links` 只存 token 的哈希和用 token 派生密钥 AES-GCM 加密的验证码，过期行在下次写入时清理。
  链接域名：区域 API `https://api.cogniticteam.com`，旧版 API `https://tora.ohfun.online`（bundle 开头 `setLinkOrigin`）。
- 插图 `email-art/*.png` 部署在官网 `/srv/tora-website/current/website/dist/email/`（https://cogniticteam.com/email/）。
- `bundle/tora-ban-notices.mjs`（本目录同名文件）：封禁 / 解封比对逻辑。
- `bundle/index.js` 补丁（`index.js.patch`，相对 mail-domain 层）：导入两个模块；4 处 Resend 发信改用英文模板；
  `scheduled` 按 `cron` 分流——`'ban-notices'` 只跑封禁通知，其余（5 分钟一次）只跑定时推送。
- `serve.mjs` 补丁（`serve.mjs.patch`）：新增 10 秒定时器，以 `cron: 'ban-notices'` 调用 `scheduled`，上一轮未结束则跳过。
- 旧版运行时 `/srv/tora-website/current/runtime/bundle/index.js` 原地打补丁（`legacy-index.js.patch`，同样 4 处发信），
  并放入 `tora-mail-en.mjs`。旧版不跑封禁通知。

## 行为

每 10 秒比对一次数据库：

| 变化 | 邮件 |
|---|---|
| 后台手动封禁（`users.banned=1`） | Your Covey access has been suspended |
| 自动暂停：`enforcement_cases` 为 automatic/confirmed 且 `ban_until` 未到期或 `permanent=1`（等级 1 仅限流，不算） | 同上（暂时/永久，附 UTC 结束时间） |
| 后台取消手动封禁 / 案件被撤销 / 申诉通过（`status='revoked'`） | Your Covey access has been restored |
| 暂停期限自然到期 | 不发 |

处理说明（ban reason）只有不含中日韩文字时才写进邮件，保证邮件全英文。
首次运行只记录已有封禁，不补发（线上已于 2026-12-08 17:16 UTC 完成）。发送失败下轮重试，最多 5 次；每轮最多 20 封。
记录表：`ban_notice_state`、`ban_notice_meta`、`ban_notice_log`（每封邮件的发送结果）。
按钮链接到网页版 Covey Chat（`/tochat/`），那里有复核申诉面板。

## 回滚

区域 API：删除 drop-in `99-zzzzzzzzzz-tora-mail-link.conf` 即回到 mail-en 层（邮件里直接写验证码）；
再删 `99-zzzzzzzzz-tora-mail-en.conf` 回到 ban-notice 层（中文邮件、5 分钟一次）；
再删 `99-zzzzzzzz-tora-ban-notices.conf` 则完全去掉通知。然后 `systemctl daemon-reload`，`systemctl restart tora-regional-api`
（不要 stop，否则公网 Caddy 会一起停）。

旧版运行时：回到 mail-en 版用 `/srv/tora-website/backups/mail-link-20261208T173011Z/legacy-bundle/` 里的两个文件；
回到中文版用 `/srv/tora-website/backups/mail-en-20261208T172035Z/legacy-bundle/index.js(.map)`，拷回
`/srv/tora-website/current/runtime/bundle/`，`systemctl restart tora-legacy-api`。

测试：`node --test packages/auth-worker/test/ban-notices.test.mjs`（node:sqlite 模拟 D1，mock Resend；含“所有模板无中文”检查）。
