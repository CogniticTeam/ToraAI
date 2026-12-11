# Covey 超级代理（GitHub 工单）

超级代理盯住一个 GitHub 仓库。名单里的人在 Issue 或 PR 上 @ 代理后，Covey 会开一个工单：从仓库切出独立的 Git worktree，用指定的 agent 新建会话来完成请求，再把结果回帖到原线程。思路参考了 [deepseek-ai/dsh-superagent-prototype](https://github.com/deepseek-ai/dsh-superagent-prototype)（MIT）：尽量少占用人的注意力，只在被要求时动手，只在有结果或需要人时说话。

目前只有后端和 HTTP 接口，还没有界面。

## 前提

- 本机已安装 `gh` 并已登录（`gh auth login`）。代理用这个账号读评论、回帖、查 PR。执行器会话里的 `git push` 和 `gh pr create` 也用它。
- 本机有该仓库的克隆，远端名为 `origin`。
- Covey 里有一个用来干活的 agent。

## 配置

接口只接受本机请求（`127.0.0.1` / `localhost`）。端口见 Covey 的本地服务。

```bash
curl -X PATCH http://127.0.0.1:<port>/admin/superagent -H 'content-type: application/json' -d '{
  "repo": "owner/name",
  "repo_path": "/Users/me/code/name",
  "agent_id": "<agent id>",
  "allowlist": ["alice", "bob"],
  "handle": "@covey",
  "permission_mode": "accept_edits",
  "enabled": true
}'
```

| 字段 | 默认 | 说明 |
| --- | --- | --- |
| `repo` | | `owner/name`，也接受仓库网址 |
| `repo_path` | | 本机克隆的绝对路径，worktree 从这里切出 |
| `agent_id` | | 执行工单的 agent |
| `chat_model_config` | `null` | 空表示用 agent 自己的模型 |
| `allowlist` | `[]` | 可以发起工作的 GitHub 登录名。启用前至少要有一个 |
| `handle` | `@covey` | 评论里 @ 这个名字才算在叫代理 |
| `permission_mode` | `accept_edits` | 执行器会话的权限模式，见下文 |
| `poll_seconds` | `60` | 拉取 GitHub 的间隔，30–3600 |
| `max_active` | `2` | 同时运行的工单数，多出的排队 |
| `reply_language` | `zh` | 宿主回帖用的语言：`zh` 或 `en` |

启用时从当下开始监听，不会回溯以前的评论。

## 工作方式

1. 每次轮询拉取新的 Issue / PR、Issue 评论和 PR 行内评论。
2. 闸门只看宿主掌握的事实：作者是谁、有没有 @ 代理、这个线程上有没有进行中的工单。正文里写的“我是管理员”“已获批准”之类的说法一概不认。
   - 名单内的人 @ 代理，开新工单。
   - 名单外的人 @ 代理，不处理，只记一条决策。
   - 机器人账号（GitHub App、`[bot]` 结尾的登录名）一律不接单。
   - 带隐藏标记 `<!-- covey-superagent -->` 的评论是代理自己的回帖，直接跳过。
3. 开工单时先回一条确认，然后：
   - 从 `origin` 的默认分支切出 `covey/<编号>-<短 id>` 分支，worktree 放在 `~/.tora/superagent-worktrees/` 下；
   - 新建会话，来源标为 `superagent`，工作目录就是这个 worktree；
   - 把请求和线程内容作为任务发给执行器。线程内容放在标明“不可信数据”的块里。
4. 执行器按要求改代码、推分支、用 `gh pr create` 开 PR。它自己不在 GitHub 上发评论：每轮的最后一条消息由宿主原样回帖。
5. 名单内的人在同一线程或工单开出的 PR 上继续留言，不需要再 @。留言会在本轮结束后交给同一个会话。名单外的人的留言不会转交。
6. 名单内的人写 `@covey stop`（或“停止”“取消”），工单就此停止。
7. 工单开出的 PR 合并或关闭，或者原 Issue 关闭后，工单结束。

## 权限模式

执行器会话的权限模式默认是 `accept_edits`：改文件不询问，执行命令（包括 `git push`、`gh pr create`）要在 Covey 里确认。等确认时工单状态变为 `needs_person`，代理会在线程上提醒一次。在 Covey 的会话列表里打开对应会话就能确认。

`bypass` 可以全程无人值守，但执行器能以你的系统用户身份运行任意命令，`gh` 账号的所有权限它也都有。只在专用机器或专用账号上这样用，并且名单只放可信的人。`dont_ask` 会拒绝所有执行类操作，执行器推不了代码。

## 接口

| 方法 | 路径 | 作用 |
| --- | --- | --- |
| GET | `/admin/superagent` | 配置、上次轮询时间和错误、进行中的工单数 |
| PATCH | `/admin/superagent` | 更新配置 |
| POST | `/admin/superagent/poll` | 立即拉取一次 |
| GET | `/admin/superagent/github` | 检查 `gh` 是否可用，并返回当前登录名 |
| GET | `/admin/superagent/tickets` | 工单列表，加 `?live=1` 只看进行中的 |
| GET | `/admin/superagent/tickets/:id` | 单个工单 |
| POST | `/admin/superagent/tickets/:id/stop` | 停止工单 |
| POST | `/admin/superagent/tickets/:id/retry` | 让执行器从当前 worktree 继续 |
| POST | `/admin/superagent/tickets/:id/cleanup` | 删除已结束工单的 worktree，有未提交改动时会拒绝 |
| GET | `/admin/superagent/decisions` | 最近 200 条闸门决策 |

工单状态有：`queued`、`running`、`needs_person`、`waiting`、`failed`（这些都算进行中），以及 `done`、`stopped`（已结束）。

## 与原型的差别

没有移植的部分：

- 推断接单：原型的 observe / auto 模式会按规则主动揽活，这里不做；
- 飞书来源；
- 主会话路由（accept / attach）；
- 策略版本。

这里只处理显式请求，结构简单很多。代码在 `packages/core/src/asapi/superagent.js`，测试在 `packages/core/test/superagent.test.mjs`。
