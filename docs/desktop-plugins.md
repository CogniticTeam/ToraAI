# Covey Desktop 插件

从「设置 → 集成 → 添加 → 添加插件」选择本地目录或清单文件，也可以输入公开的 GitHub 仓库地址或 npm 包名。npm 安装可选官方源或中国大陆镜像源。Covey 下载软件包后只读取根目录的 `tora.plugin.json`，并校验下载完整性。

仓库根目录的 `tora.plugin.json` 可以通过仓库首页导入。文件位于子目录时，使用该文件的 GitHub 链接或 `raw.githubusercontent.com` 链接。使用指向 commit 的文件链接可以固定版本。

安装后在已安装列表点「启用」。使用「检查更新」重新获取 GitHub 或 npm 清单，或用「导入新版本」更新本地插件。Covey 会预览来源和内容，保存确认过的版本。安装和更新后的插件初始为停用状态。

## 发现和索引源

在「集成 → 发现」可以查找插件、应用和 MCP 模板。从「插件 → 索引源」添加一个公开的 HTTPS JSON 文件。选中来源后，可按分类筛选、搜索、排序并预览每个插件。索引格式如下，插件的 `id` 必须和来源清单一致。

```json
{
  "schemaVersion": 1,
  "name": "团队插件",
  "plugins": [
    {
      "id": "project-notes",
      "name": "项目笔记",
      "description": "整理交接记录",
      "category": "协作",
      "version": "1.0.0",
      "source": {
        "type": "npm",
        "spec": "@example/project-notes@1.0.0",
        "registry": "npm"
      }
    }
  ]
}
```

GitHub 来源使用 `{"type":"github","url":"https://github.com/owner/repository"}`。npm 的 `registry` 可设为 `npm` 或 `mirror`。

## MCP 和应用

「配置 MCP 服务器」支持本机 stdio 和远程 Streamable HTTP。「导入 MCP JSON」可粘贴 `mcpServers` 或 `servers` 配置，导入的服务器一律先停用。本机条目使用 `command`、`args` 和可选的 `env`，远程条目使用 `url` 和可选的 `headers`。也可以在「发现 → MCP」选择模板，检查并保存配置后启用。

在「发现 → 应用 → GitHub」可以使用个人访问令牌连接 GitHub 官方 MCP。连接成功后会在「应用」和「MCP」中显示。断开授权会从本机移除连接及已保存的令牌。自定义应用可关联现有或新建的 MCP 服务器，并与服务器共享启停状态。

## 编写清单

将下面的例子保存为 `tora.plugin.json`。

```json
{
  "schemaVersion": 1,
  "id": "project-notes",
  "name": "项目笔记",
  "version": "1.0.0",
  "description": "把当前对话整理成可交接的项目笔记。",
  "skills": [
    {
      "name": "handoff",
      "description": "按固定结构整理交接记录。",
      "markdown": "总结已经完成并验证的工作。分别列出待办和缺失的证据。"
    }
  ],
  "commands": [
    {
      "name": "recap",
      "description": "将总结提示填入输入框。",
      "body": "请为这段对话写一份交接记录，包括已完成事项和下一步。"
    }
  ]
}
```

- `author` 可省略。`id` 和各项的 `name` 使用小写字母、数字及连字符。版本采用 `主版本.次版本.修订号` 格式。
- 插件至少提供一项 `skills`、`commands` 或 `mcpServers`。技能和命令的名称带有插件 ID。在输入框键入 `/`，搜索 `project-notes:handoff` 可附加技能，选择 `project-notes:recap` 会把提示填进草稿。
- `mcpServers` 的每项包含 `name`、`command` 和 `args`。`command` 是本机已可执行的 MCP 程序，`args` 是传给程序的参数数组。MCP 使用 stdio 传输。启用时 Covey 会请求确认，服务器在工作对话中按需启动，工具调用遵循会话权限。使用 MCP 工具时请先选择工作目录。
- 插件清单、启用状态和已安装版本保存在当前设备的 Covey Desktop 配置目录。清单应只包含插件内容，凭证由相关程序管理。
