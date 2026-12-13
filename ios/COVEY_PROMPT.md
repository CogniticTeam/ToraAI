# Covey 移动端系统提示词

基础来源为桌面仓库的 `packages/core/src/model.js` 中 `SYSTEM_PROMPT`、`packages/core/src/agent.js` 的纯聊天分支，以及 `packages/core/src/prompt.js` 的 `renderAgentRole`。

移动端保留 Covey 的固定身份（Covey 是应用名称）、使用用户语言、输出直接有用、必要时分解问题、只询问关键缺失信息、如实说明验证情况，以及公共搜索的隐私和引用原则。桌面默认角色本身没有额外的自定义人格内容。

移除了桌面/终端执行智能体、项目/仓库约定、Git 状态、工作目录、读取/写入/修改文件、Bash、Skills、任务编排、自动化和 ReAct 动作协议等说明。手机端没有因此获得设备文件操作能力，也不读取或注入开发仓库的 AGENTS.md 等文件。

回复格式固定为「首段 + 正文」：第一段用一到三句纯文字直接给出主要答案或要点（不带标题、列表、表格或代码），空一行后再写详细内容；答案很短时只写首段。灵动岛展开时只显示这一段（`ReplyLiveActivityController.preview`）。

实际实现为 `Covey/Services/CoveyPrompt.swift`，固定内容不提供应用内编辑入口：

| 模型通道 | 注入位置 |
| --- | --- |
| 官方 DeepSeek、自定义 Chat Completions | 请求最前面的一条 `system` 消息 |
| ChatGPT 账户 Responses | `instructions` 字段 |
| Apple 本机与 PCC 聊天 | `LanguageModelSession` 的 `instructions` |

系统提示只在构造请求时注入，不作为普通聊天消息写入历史；每轮和重试只添加一次。媒体附件、联网签名、日期元信息及现有安全检查仍按原协议处理。回复优先使用用户消息的语言，界面语言仅在没有明确回复语言时作为回退。

联网能力随本次真实开关声明：开启时按需要核查时效性信息并引用来源，关闭时不声称已经联网。提示词不会新增任何客户端工具定义、权限或账号能力。个人凭证、账号信息和项目目录不会拼入此提示词。

验证包括实际序列化请求、官方/自定义通道的唯一系统前缀、ChatGPT instructions 字段、桌面操作词剔除及历史/重试回归。官方 DeepSeek 真实请求返回 HTTP 200，并以 Covey 自报身份。Apple 分支已通过 SDK 编译，未将模拟器 fixture 结果描述为真实 Apple 模型推理。
