# Apple 智能接入

## 显示与执行条件

本轮沿用独立原生聊天、真实 Covey 登录与按身份隔离的本机历史。没有机型白名单，也不将系统版本足够新当作功能已可用。

| 功能 | 条件 | 不满足时 |
|---|---|---|
| Apple 本机模型、自动标题、摘要、待办、润色 | `SystemLanguageModel.default.availability == .available` 且 `supportsLocale()` | 隐藏模型和操作菜单；执行前再次检测，不自动改用云端 |
| 系统写作工具 | `UIWritingToolsCoordinator.isWritingToolsAvailable` | 输入框关闭 Writing Tools，其他编辑功能照常使用 |
| 智能历史检索 | 本机模型可用，且系统提供当前语言的句子嵌入模型 | 隐藏开关，保留原有关键词搜索 |
| Image Playground 配图 | SwiftUI 环境 `supportsImagePlayground` | 隐藏生成配图操作；状态失效时关闭生成界面 |
| Private Cloud Compute | iOS 27+、开发者授权配置、PCC `isAvailable` 和语言检查通过 | 隐藏云端模型 |
| App 内 Siri 提示与快捷指令入口 | 已登录且本机模型可用 | 隐藏 App 内入口 |

App 启动、回到前台及前台每15秒刷新状态；每次推理仍有独立检查。Apple 选项失效时停止相关生成，旧会话保留原模型标识，不自动切换付费服务商。

## 功能位置

- “全部模型”按条件出现“Apple 本机模型”和“Apple 私有云模型”，以 Apple 标签标识；不改变官方 DeepSeek Flash 的目录规则。
- 输入区星光菜单提供草稿润色、对话摘要、提取待办、智能命名及生成配图。不存在可用能力时，整个菜单不出现。
- 回答下方可单独整理该回答；润色结果必须明确选择“替换草稿”才应用，期间已改变的输入不会被覆盖。
- 首次回答完成后，仅在标题仍是初始标题且记录未被更新时自动命名。更新使用数据库事务核对标题与 revision，过期结果不能覆盖用户改名或恢复已删除记录。
- 历史搜索框的星光开关在本机按标题与摘要的语义检索。使用 NaturalLanguage 系统句子嵌入；不把聊天内容写入系统公共 Spotlight 索引，也不向其他服务发送搜索词。
- Image Playground 返回的真实图片缩放编码后保存在当前身份的受保护目录。聊天存储图片引用，重新打开后可展示；删除对话或清理历史时删除其图片。图片不会自动上传给当前文字模型。
- “设置 → Apple 智能”仅在有可用能力时显示，对应系统写作工具、配图和 Siri 的使用说明。

## Siri 与快捷指令的系统限制

已注册新建对话、打开当前身份的对话、接收文字为草稿三项 App Intent，使用前台执行和设备认证。接收草稿不自动发送或计费。会话实体带身份作用域，未验证登录时查询不返回历史。

App Shortcuts 是 iOS 静态元数据，不支持按运行时硬件状态动态删除系统“快捷指令”中已注册或被用户保存的动作。因此 App 内隐藏入口；系统动作执行时另行检测 Apple 智能及登录，失败直接拒绝。不能将 App 内隐藏等同于系统全局删除。

## PCC 授权

PCC 不仅取决于手机是否支持 Apple 智能，还要求 Apple 为开发者授予 `com.apple.developer.private-cloud-compute` 管理权限、对应描述文件和分发条件。

仓库没有冒用这一权限。取得真实授权并配好签名后，在授权版本的 Info.plist 中设置 `CoveyPrivateCloudComputeEnabled = true`，才允许检测和显示 PCC；仍需通过系统可用性和语言检查。未配置时不显示，也不发起 PCC 请求。

## 验证边界

- Foundation 核心测试使用可控服务覆盖能力缺失、账号与数据隔离、取消、草稿确认、旧记录解码、图片读写删除与标题竞争。
- 原生 UI 测试检查实际不支持环境中的隐藏行为，并以仅临时测试 Host 中存在的模拟服务检查正向聊天、摘要、润色确认。模拟文本不作为真实 Apple 推理的证据。
- 当前主机的真实 Foundation Models 检查返回 `deviceNotEligible`。真实端侧推理、系统写作工具、Image Playground 生成、Siri 语音触发及 PCC 必须在有相应能力、语言、权限和资源的真机上继续验证。

参考：[Foundation Models](https://developer.apple.com/documentation/foundationmodels)、[Image Playground 可用性](https://developer.apple.com/documentation/swiftui/environmentvalues/supportsimageplayground)、[PCC 资格](https://developer.apple.com/private-cloud-compute/)、[App Shortcuts](https://developer.apple.com/documentation/appintents/app-shortcuts)。
