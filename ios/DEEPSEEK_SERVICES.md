# DeepSeek 聊天能力

模型选择器位于输入框左下角，思考模式与强度分别作为列表行，与每条模型共用 `ModelSelectionRow`，统一图标、字号、间距与分隔线，并随列表一起滚动；强度菜单与设置中的外观选择器共用原生菜单组件。联网搜索紧邻模型按钮右侧。原生 `deepseek-flash` 官方渠道及直连 `api.deepseek.com` 的自定义 Flash 模型支持这些扩展；其它模型继续使用各自协议。

侧栏无对话记录时居中显示“暂无对话”、Covey 副标题和“开启新对话”按钮；主聊天区保持欢迎界面。深色模式的思考开关使用绿色，思考强度为铺满可用宽度的长条控件，与设置中的“外观”共用原生下拉选择组件。回车提交消息；空草稿为语音入口，有文本或附件时切换为发送。文字与按住说话使用相同的单行布局高度，已发送附件靠右对齐。

## 请求与响应

- 思考开关使用 `thinking.type`，关闭时不发送强度。开关、强度和搜索状态按会话保存。
- 搜索声明 `deepseek_web_search` 与 `deepseek_read_url`，由 DeepSeek 服务端执行。接收引用并显示可打开的来源链接，保存完整 `server_tool_calls`，后续对话原样回传阅读签名。客户端不执行服务端工具事件。
- 原生 DeepSeek 聊天请求开启 `safety_check.level = high`。以 `content_filter` 结束时清空已经发布的正文、思考和引用，持久化拒答文案；不为该回答提供朗读入口。
- 每条用户消息保存发送当时的 `latest_reminder`，包括日期、星期、平台 App、设备首选语言。所在地为空，不请求定位权限，不发送账号邮箱或 Covey 账号 ID。
- 首轮请求开启原生标题返回，从 `delta.title` 读取，无需额外标题请求。标题经过长度校验；用户手动命名优先。旧数据缺少新字段时正常恢复。

协议依据：[思考模式](https://api-docs.deepseek.com/zh-cn/guides/thinking_mode/)、[搜索 API](https://api-docs.deepseek.com/zh-cn/guides/search/)、[联网工具](https://api-docs.deepseek.com/zh-cn/guides/web_tools/)、[内容安全](https://api-docs.deepseek.com/zh-cn/guides/safety/)、[元信息](https://api-docs.deepseek.com/zh-cn/guides/latest_reminder/)、[标题](https://api-docs.deepseek.com/zh-cn/guides/conversation_title/)。

## 语音

原生麦克风保留 16 kHz、16 位单声道 WAV，最长 28 秒。松手后上传文件并发送转写内容，上滑取消。移动端改用 DeepSeek ASR，不再提交 GLM 的 model 字段。

完成的回答提供“朗读回答／停止朗读”。DeepSeek TTS 合成 WAV 后由 AVAudioPlayer 播放，默认 stella，开启 Markdown 过滤；切换对话、身份、录音或进入后台时取消旧朗读。每次最多 10000 个 Unicode 标量、64 KiB JSON，音频接收最多 32 MiB；错误或不完整响应不作为成功播放。

| App 直连服务 | DeepSeek 地址 |
| --- | --- |
| 聊天、搜索、网页阅读、安全审核、元信息及标题 | `https://api.deepseek.com/chat/completions` |
| 语音识别 | `https://api.deepseek.com/v1/tools/asr` |
| 语音合成 | `https://api.deepseek.com/v1/tools/tts` |

App 首次使用时通过 Covey 的 `GET /tochat/deepseek/direct` 获取官方模型渠道的实际 API Key（包括管理后台配置的加密渠道密钥），此接口不处理录音或聊天内容。按本次明确确认的产品策略，完整共享 Key 下发到已登录、未停用的账号设备；这允许持有 Key 的用户提取并在 App 外使用官方额度。接口不设置请求预算，不扣除 Covey Credits 或试用次数；上游仍可能返回其自身限额或服务错误。

响应禁止缓存；Key 仅留在当前身份的内存中，不写入源码、UserDefaults、聊天数据库或 Keychain。退出或切换身份取消待完成的凭证请求并清空内存；同一会话复用凭证，避免每个音频请求重复获取。服务凭证失效清除缓存，用户重试时重新获取；DeepSeek 的 401 不会使 Covey 登录失效。凭证接口的 Covey 401 仍触发正常退出。ASR/TTS 固定 DeepSeek 地址且拒绝重定向，Covey 登录令牌不发送给 DeepSeek。

旧 `/tochat/audio/*` 和桌面 ASR 保留兼容，新 App 不使用它们。语音协议：[ASR](https://api-docs.deepseek.com/zh-cn/guides/asr/)、[TTS](https://api-docs.deepseek.com/zh-cn/guides/tts/)。

## 验证边界

核心测试覆盖真实协议编码、开关持久化、联网签名回传、元信息、流式拒答撤回、手动标题竞争、凭证错误隔离和 TTS 二进制响应。Worker 测试覆盖凭证接口的登录/停用门槛、真实官方渠道取密钥、禁止缓存及无使用限流；兼容网关原有协议和鉴权回归继续保留。原生 UI 使用隔离 HTTP、录音和静音合成音频。

2026-11-14 验证：250 项核心测试、47 项服务端测试、手机 5 项及展开布局 3 项原生交互检查通过，生产工程模拟器构建成功。另使用现有官方 DeepSeek Key 直接请求真实接口，TTS 返回有效 WAV，ASR 成功识别该合成音频；联网聊天返回正文、服务端工具、引用和会话标题，均为 HTTP 200。凭证接口已部署至 `tora-auth`，版本 `18c92385-72f5-464c-ac54-0f29bb4d4457`，回滚点 `a6732828-d362-4208-bed6-58133b3d4566`；线上健康检查 200，未登录领取凭证返回 401。

上述服务实测未使用物理麦克风，仍需真机验证收音与震感；模拟器不能替代 Duo 真机验收。

按住说话或长按文字输入框录音，松手转写发送，上滑取消，滑回恢复发送。原生音量计以 40 ms 更新，细圆柱波纹幅度由真实麦克风 dB 值映射、平滑处理，两端渐隐，静音时为短柱；减少动态效果时直接更新柱高，保留音量反馈。开始、结束及取消各一次轻震动，录音会话显式允许录音期间的系统触觉。仅按住说话模式显示输入区分隔线；文字输入隐藏分隔线。整行组件统一下移。

展开或收起思考过程会暂停自动跟随底部，并保持上方阅读锚点；重新发送、主动回底或用户滚动到底部后恢复跟随。回底按钮为滚动视图的独立同级浮层，使用液态玻璃；点击先结束原生滚动惯性，再滚动到最后一条消息。聊天区顶部以透明渐变衔接导航区；输入框外侧实色底板移除，保留内部玻璃输入框。历史按钮向右 6 pt，两个顶部按钮共同向下 6 pt，同时保持原生状态区避让。
