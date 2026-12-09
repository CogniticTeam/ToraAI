# App 语言与输入区

应用提供英语（美国、英国）、简体中文和繁体中文（中国香港、中国台湾）。从“设置 → 语言”进入 iOS 的 App 设置选择语言。系统偏好列表中没有支持的语言时回退到美式英语。

界面文本、运行时错误、无障碍标签及相机/麦克风权限说明使用静态本地资源，不在使用时调用翻译服务。聊天正文、会话标题、用户起的模型名称和提供方诊断保留原文。系统键盘、相机及 Siri 的系统界面继续由 iOS 的语言偏好控制。

输入区文字与按住说话区域最小高度由 44 pt 提高为 52 pt，中文提示为“输入文字或按住说话”。其他语言使用等义短提示，单行缩放以适应小屏幕。切换语言不重建聊天根视图，也不清空草稿。

月份、时间和插值数字使用界面语言。验证码将 Unicode 十进制数字规范为接口要求的 ASCII 六位数字。

`L10n` 使用带位置编号的参数，保留用户输入原文并阻止把参数内容再次当作格式指令。支持语言与资源路径定义在 `Services/AppLanguage.swift`；`Resources/*.lproj/Localizable.strings` 和 `InfoPlist.strings` 为实际随 App 发布的翻译表。

## 维护

Google 登录资源包在签名前同步裁剪到中文和英语。更新 GoogleSignIn SDK 时，按实际资源路径同步更新 ios/scripts/google-signin-localizations.xcfilelist。

- `localization-manifest.json` 记录静态源文案、上下文和特意不本地化的协议/系统提示文本。
- `python3 ios/scripts/check-localizations.py` 检查 5 套翻译的完整性、格式参数、权限文本及 Swift 调用的键。SwiftSyntax 来自现有 Xcode 工具链，无额外解析器依赖。
- `python3 ios/scripts/translate-localizations.py --locale en-GB` 优先复用桌面译文，再补齐该语言缺失的移动端条目。仅用于开发时生成静态资源，需要已有 DeepSeek 凭证；App 运行时不使用此脚本。
- `thinking.off` 区分“关闭思考”状态与“关闭窗口”操作，避免把 Off 翻译为 Close。

验证截图使用隔离账号及网络/录音 fixture；完整矩阵实测 5 项语言入口。源文案新增后，必须更新清单、翻译表并运行检查，不能依赖中文硬编码作为其他语言的正常回退。
