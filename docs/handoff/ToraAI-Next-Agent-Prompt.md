# ToraAI 接手提示词

```text
请接手 ToraAI，用中文沟通和命名会话。本机实际工作区是 /Users/zhenxun/Documents/ToraAI。先读 /Users/zhenxun/Documents/ToraAI/docs/handoff/ToraAI-2026-12-01.md，再核对当前分支、git status 和受影响的源码。如果你在另一台机器上，请先确认完整工作树的位置。

以我的最新任务和交接记录为准。保留现有未提交改动、未跟踪源码以及 Git 忽略的 website/ 和 output/。重大改动前做范围明确的备份。开始新功能开发前，先检查现有代码和可复用的 GitHub 仓库。

涉及官网时，已验证的源站连接入口为 ssh ubuntu@43.160.223.141，发布目录为 /srv/tora-website/current/website/dist。按交接文档核对生产环境，并使用我授权的 SSH 凭据。

AI 提示底框的删除已全部撤回，以恢复后的玻璃底框、渐变和提示背景为基线。iOS 官方插件已移除，飞书接入已取消。Google 登录是独立流程。保留订阅页和语音听写。登录页保持全屏，第三方登录无需额外强制绑定邮箱。

按我接下来的任务推进。区分源码变更、本机测试、真机安装、线上生效和第三方审批。每次完成 Tora 产品改动后构建并安装到我的 iPhone Duo，并用 xcrun devicectl 核验安装，模拟器验证用 xcrun simctl。回复时说明改了什么、实际验证了什么，以及具体还有什么待核对。
```
