# 推送通知（APNs）

iOS 通过 Apple 推送服务接收服务端通知，目前用于两类场景：

- **定时推送**：节日 Pro 开始时，以及结束前 24 小时，各推送一次。
- **管理员消息**：发给 App 的站内消息可以同时推送到 iPhone。

## 组成

| 位置 | 作用 |
|---|---|
| `ios/Covey/PushNotifications.swift` | 请求通知权限、获取设备令牌、处理通知点击；“设置 → 通知”页面 |
| `ios/Configuration/Covey.entitlements` | `aps-environment`（开发版为 development，Archive 后 Xcode 会按描述文件改成 production） |
| `packages/auth-worker/src/push-notifications.js` | 保存与清除令牌、选择接收人、定时推送、清理失效令牌 |
| `packages/auth-worker/self-host/apns.mjs` | 在 Node 宿主里用 HTTP/2 和 .p8 密钥发送到 APNs；Worker 通过 `APNS` 服务绑定调用 |

### 设备令牌

- 令牌存在 `mobile_devices.token`，推送环境存在 `push_environment`。
- App 登录后通过 `POST /mobile/devices` 上传 `token` 和 `pushEnvironment`；用户关闭通知后，App 会上传空令牌，服务端随即清除。
- 同一个令牌只属于一个账号：在同一台手机上换账号登录时，旧账号对应的令牌会被清除。
- 退出登录（`POST /auth/logout`）时，服务端会清除这台设备的令牌。
- APNs 返回 410，或返回 `BadDeviceToken` / `DeviceTokenNotForTopic` 时，服务端会自动删除对应令牌。

### 定时推送

`scheduled_pushes` 表里预置了两条推送：

| 编号 | 时间 | 接收人 | 点击后 |
|---|---|---|---|
| `holiday-2026-pro-start` | 2026-12-25 00:00（纽约时间） | 正在使用节日 Pro 的用户 | 打开 App |
| `holiday-2026-pro-ending` | 2026-12-31 00:00（纽约时间） | 正在使用节日 Pro 的用户 | 打开订阅页 |

- Max、Ultra 等高于 Pro 的付费用户不受这次活动影响，所以收不到这两条推送。
- 推送正文不直接发送文字，而是发送本地化 key（`title-loc-key` / `loc-key`），由 App 的 `Localizable.strings` 按手机语言显示对应译文。
- Node 宿主每 5 分钟触发一次 Worker 的 `scheduled` 处理。
- 每条推送只会被认领一次，不会重复发送。
- 服务长时间停机时不补发：开始推送超过 12 小时、结束提醒超过结束前 6 小时，就不再发送。
- 没有配置 APNs 时，推送不会被认领；配置好之后，如果还没过有效期，会正常补发。

### 管理员消息推送

在 `POST /admin/messages` 的请求里加上 `"push": true` 即可，只适用于 `platform: "app"`。

- 没有配置 APNs 时，消息照常发送，返回结果里会带 `push.configured: false`。

## 上线步骤

1. **创建推送密钥。** 在 Apple Developer → Keys 创建一个开启 “Apple Push Notifications service (APNs)” 的密钥，下载 `.p8` 文件，记下 Key ID。这一步需要账号持有人自己登录操作。
2. **配置服务器。** 把 `.p8` 文件放到服务器上一个只有服务进程能读的位置，然后在服务进程的环境变量里设置：
   ```bash
   TORA_APNS_KEY_FILE=/path/to/AuthKey_XXXXXXXXXX.p8
   TORA_APNS_KEY_ID=XXXXXXXXXX
   ```
   - Team ID（`WR54859WSF`）和推送主题（`com.cogniticteam.tora`）已经写在 `serve.mjs` 里。
   - 不设置这两个变量时，服务照常运行，只是不发推送，启动日志里会有一条警告。
3. **重新部署。** 部署 auth-worker 和 `self-host` 目录，再重启服务。
4. **App 端。** Xcode 自动签名会在 Archive 时给 App ID 加上 Push Notifications 能力，不需要手动在开发者后台开启。

## 测试

```bash
node --test packages/auth-worker/test/push-notifications.test.mjs
```

真机调试时：

- 从 Xcode 安装的开发版走 sandbox 环境。
- TestFlight 和 App Store 版走 production 环境。
- App 会从描述文件里读出当前环境，随设备令牌一起上传。
