---
title: 'Orca 插件开发实战：从 orca-plugin.json 到上架插件市场'
description: 'Orca 的插件不是"改个主题"那么简单：它有 data / declarative / sandboxed-ui / trusted-worker 四级执行档案，16 类贡献点、40+ 个 Host API 方法、事件与钩子。本文给出清单规范、Panel/Worker 代码、catalog 分发机制、开发调试命令链，以及权限模型里最容易被忽视的风险点。'
pubDate: 2026-12-22
tags: [orca, plugin, orca-plugin, agent-ide, extension, catalog, sandboxed-ui, trusted-worker]
---

> Orca 是一个"跑 agent 的 IDE"——每个任务一个 git worktree、一个 agent 终端、一个浏览器标签页。既然它要承载 agent、终端、浏览器、面板、主题、编辑器，那么"怎么给它加功能"就是绕不开的问题。
>
> 这篇文章基于 **Orca 官方仓库的规范文档**（`docs/reference/plugin-manifest.md`、`plugin-authoring.md`、`plugin-host-api.md`）与 **orca.dev 的插件市场真实数据**，把插件体系完整拆一遍：清单怎么写、插件能贡献什么、能调用哪些宿主 API、怎么调试、怎么分发、以及**权限模型里那几个真正要小心的点**。

---

## 一、先建立直觉：Orca 插件 = "带权限分级的扩展点"

很多 IDE 的插件是"一段能跑任意代码的 JS"。Orca 不是——它把插件按**需要的权限从低到高**分成四档，你必须自己声明落在哪一档，用户在安装时会看到并批准：

```mermaid
graph TB
    L1["data · 数据型<br/>主题 / 图标 / 语法高亮 / 翻译<br/>不执行任何插件代码 · 一键安装"]
    L2["declarative · 声明型<br/>命令 / 快捷键 / VM 配方<br/>执行 Orca 内置动作 · 启用前需审阅"]
    L3["sandboxed-ui · 沙箱 UI<br/>侧边栏面板 / 自定义编辑器<br/>独立 frame · 只能通过 window.orca 通信"]
    L4["trusted-worker · 可信 Worker<br/>main 入口 · 独立 Node 进程<br/>可调用全部宿主方法 · 逐个安装时人工批准"]
    L1 --> L2 --> L3 --> L4
```

这四档不是 marketing 词，是清单里**必填的 `execution` 字段**，而且**超出档位的能力会被 validate 直接拒绝**。换句话说：

> 你不能写一个 `data` 插件却在里面偷偷跑 Node 代码——`execution` 声明了什么，就只能贡献什么。

官方文档给出的选择原则很直接：**选"能覆盖你贡献内容的最低档位"**，因为它决定了用户被要求批准什么。

| 执行档案 | 典型贡献 | 用户看到的提示 | 风险 |
|:--|:--|:--|:--|
| `data` | themes / terminalThemes / iconThemes / syntaxes / languagePacks / fonts | 一键安装 | 无（不执行插件代码）|
| `declarative` | commands / keybindings / vmRecipes / newFiles | 启用前审阅它触发的动作与按键 | 低（只能跑 Orca 既有动作）|
| `sandboxed-ui` | panels / customEditors | 审阅面板能用到哪些 Orca 能力 | 中（隔离 frame 内）|
| `trusted-worker` | `main` + events / hooks / 无 action 的命令 | **明确告知："Worker 会在你的电脑上运行 Node.js 代码，拥有完全访问权限"** | 高 |

---

## 二、插件能贡献什么：16 类贡献点

清单里的 `contributes` 对象就是能力清单，每类都有**数量上限**（防止单个插件把 IDE 撑爆）：

| 贡献点 | 作用 | 上限 | 最低执行档案 |
|:--|:--|--:|:--|
| `panels` | 右侧边栏面板 | 64 | sandboxed-ui |
| `customEditors` | 自定义编辑器（打开特定文件类型）| 16 | sandboxed-ui |
| `commands` | 命令面板条目 | 256 | declarative |
| `keybindings` | 快捷键绑定 | 256 | declarative |
| `vmRecipes` | 云 VM / 工作区环境配方 | 64 | declarative |
| `newFiles` | "新建文件"模板 | 16 | declarative |
| `events` | 订阅宿主事件（≤5）| 5 | trusted-worker |
| `hooks` | 在 Orca 动作前后插入逻辑（≤8）| 8 | trusted-worker |
| `statusBarItems` | 状态栏条目 | 8 | trusted-worker |
| `settings` | 插件自己的配置项（`settings.get`）| 64 | — |
| `mcpServers` | 给 agent 提供 MCP 服务 | 16 | — |
| `themes` / `terminalThemes` / `iconThemes` / `fonts` | 外观 | 64 / 64 / 32 / 8 | data |
| `syntaxes` | 语法高亮 | 16 | data |
| `languagePacks` | 界面翻译 | 16 | data |
| `agentHarnesses` / `skills` / `taskSources` / `connections` / `sidebarCards` | **保留字段，格式未定，当前必须为空** | — | — |

最后一行值得注意：**agent harness、skills、task source 这些"看起来迟早会开放"的位置，官方现在明确要求为空**。别写进你的插件里，validate 会报错。

---

## 三、开发流程：从空目录到可安装的插件

### 3.1 五步命令链

```bash
# 1) 生成骨架（官方提供多个模板）
orca plugin create ./plugins/dusk --template theme --name "Dusk"

# 2) 校验清单与内容
orca plugin validate ./plugins/dusk

# 3) 看解析结果（id / execution / contributes 展开后的样子）
orca plugin inspect ./plugins/dusk

# 4) 本地热重载开发（详见第 6 节）
orca plugin dev watch .

# 5) 生成一个"钉死的"发布条目（读的是 git HEAD，必须先 commit）
git add plugins/dusk && git commit -m "Add the Dusk theme"
orca plugin release-entry ./plugins/dusk
```

`release-entry` 会打印一段 JSON，里面带 **完整 commit SHA** 和 **contentHash**——Orca 安装前会用它校验插件目录里的文件有没有被篡改。这不是形式主义：插件是通过 Git URL 拉取的，中间人改一行代码是现实威胁。

> Linux 上 CLI 名字是 `orca-ide`（`orca-ide plugin create ...`）。

### 3.2 清单：`orca-plugin.json`（manifest format 2）

插件就是一个目录（实践上就是它自己的 Git 仓库），根目录放 `orca-plugin.json`：

```json
{
  "$schema": "https://raw.githubusercontent.com/stablyai/orca/main/docs/schemas/plugins/orca-plugin.v2.schema.json",
  "manifestVersion": "2",
  "execution": "sandboxed-ui",
  "id": "fleet-monitor",
  "name": "Fleet Monitor",
  "version": "0.3.0",
  "description": "本机与所有配对远程服务器的 CPU / 内存实时监控。",
  "author": { "name": "mswdev", "url": "https://github.com/mswdev" },
  "repository": "https://github.com/mswdev/orca-fleet-monitor",
  "license": "MIT",
  "icon": "assets/icon.png",
  "cover": { "path": "images/cover.png", "alt": "Fleet Monitor 面板截图" },
  "screenshots": [ { "path": "images/shot-1.png", "alt": "主面板" } ],
  "engines": { "orca": ">=1.4.246" },
  "pluginApi": "1",
  "main": "dist/worker.mjs",
  "capabilities": [
    { "id": "workspace.read", "description": "读取工作区列表以展示监控目标" }
  ],
  "contributes": {
    "panels": [
      {
        "id": "fleet",
        "title": "Fleet Monitor",
        "icon": { "path": "M4 4h16v16H4z", "mode": "stroke" },
        "entry": "dist/panel.html",
        "ui": "html",
        "whenHidden": "keep"
      }
    ],
    "commands": [
      { "id": "fleet.refresh", "title": "Fleet Monitor: 立即刷新", "action": "fleet.refresh" }
    ],
    "statusBarItems": [
      { "id": "fleet.cpu", "command": "fleet.refresh", "alignment": "right" }
    ]
  }
}
```

几个**容易踩**的字段：

| 字段 | 坑 |
|:--|:--|
| `publisher` | **已废弃**，别写。Orca 按仓库 owner 自动推导（像 Go module path）：`github.com/acme/x` → `acme.x`。要留它必须 `engines.orca >= 1.4.246`，且值必须等于仓库 owner |
| `id` | kebab-case；`constructor` / `prototype` 是保留名；**以 `orca-` 开头只允许官方目录安装**；`stablyai`/`official`/`anthropic`/`openai`/`github` 等 owner 保留 |
| `engines.orca` | 要设成你用到的所有字段里**最新的 `Since` 值**。format 2 至少要 `>=1.4.245`；若用到 `.ts`/`.tsx` 转译、`ui: components`、`settings` 等新字段，还要抬到 `>=1.4.246` |
| `main` | 独立 Node 进程入口（`.js`/`.mjs`，或 `.ts`/`.mts` 由 Orca 转译）。**它同时是 `trusted-worker`、`events`、`hooks` 以及"无 action 的命令"的必需字段** |
| `icon` | 至少 128×128、方形、≤256KB；object 形式是内联 SVG path（≤4096 字符，必须以 `M` 开头，只能一个 `<path>`），**不支持 .svg 文件** |
| `cover` | 建议 1600×1000（16:10），≥800×500，≤1MB；`cover.alt` **必填**（读屏用）|
| `screenshots` | 最多 6 张，合计 ≤8MB |

### 3.3 Panel：两种画 UI 的方式

`sandboxed-ui` 档的插件通过 `window.orca` 与宿主通信——**这是唯一被支持的方式**，底下的消息协议随时会变。

**方式 A：`ui: "html"`** —— 你的页面在一个隔离 frame 里跑：

```html
<!-- dist/panel.html -->
<div id="root">加载中…</div>
<script type="module" src="./panel.js"></script>
<script type="module">
  // frame shell 在任何插件代码运行前就冻结了 window.orca
  console.log('宿主 API 版本', orca.api);   // { major: 1, minor: 2 }

  // 同步判断"当前这个 Orca 有没有提供这个方法"
  if (orca.host.has('workspace.readContext')) {
    const ctrl = new AbortController()
    try {
      const ctx = await orca.host.call('workspace.readContext', {}, { signal: ctrl.signal })
      render(ctx)
    } catch (err) {
      // err.code / err.message / err.retryable / err.retryAfterMs
      // 不认识的 code 一律当 action_failed 处理
    }
  }

  // 订阅主题变化
  const sub = orca.on('theme', ({ colorScheme }) => applyTheme(colorScheme))
  // 面板卸载时 sub.dispose()

  async function save() {
    // 这两个调用必须由用户点击/按键触发，否则拒绝并返回 not_permitted
    const { status } = await orca.files.saveAs({
      suggestedName: 'chart.png', mimeType: 'image/png', data: pngBuffer
    })
    // status: 'saved' | 'cancelled'；插件永远拿不到路径
    // 可执行文件/脚本/安装包类型（.exe/.js/.sh/.app/.iso…）会被直接拒绝
  }
</script>
```

**方式 B：`ui: "components"`** —— 你返回一个组件树，**Orca 用自己的控件渲染**。好处是自动获得 Orca 原生外观、可访问性和主题跟随，坏处是只能用 Orca 支持的控件：

```tsx
// entry: dist/panel.tsx（Orca 加载时现场转译，无需构建步骤）
export default function Panel({ state, dispatch }) {
  return (
    <Stack>
      <Button label="刷新" onPress={() => dispatch({ type: 'refresh' })} />
      <Table rows={state.rows} columns={['name', 'cpu', 'mem']} onSort={...} />
    </Stack>
  )
}
```

> `ui: "components"` 需要 `engines.orca >= 1.4.246`（同一批 `.ts/.tsx` 转译能力）。
> `whenHidden`（需 `>=1.4.291`）控制面板被切走时是 `close`（销毁页面）还是 `keep`（保留）。**要跨面板存活的状态必须放 storage 或 worker 里**——HTML 面板的页面在隐藏时会被关掉。

### 3.4 Worker：能真正干活的扩展

`trusted-worker` 的 `main` 是**独立 Node 进程**，可以调用它 `capabilities` 允许的全部宿主方法：

```js
// dist/worker.mjs
export default {
  async activate(ctx) {
    ctx.on('agent.tool.after', async ({ agent, tool, input, output }) => {
      // 记录 agent 每次工具调用，用于做统计面板 / 审计 / 成本核算
      await ctx.storage.set(`tool:${agent}:${tool}`, { at: Date.now(), input, output })
      ctx.statusBar.update([{ id: 'fleet.cpu', text: `tools:${tool}` }])
    })
  }
}
```

这就是市场里 **Fleet Monitor**（7.3k 安装）、**Multi-Repo Review**、**Model Config Switch for Claude Code**、**DB Studio** 这类插件的底层：**它们需要跨请求存活、需要读工作区状态、需要写状态栏**，只有 worker 能做到。

### 3.5 Host API：插件能对 Orca 做什么（40+ 方法）

按用途归类（方法名取自 `docs/reference/plugin-host-api.md`）：

| 能力域 | 方法 |
|:--|:--|
| **工作区 / 项目** | `workspace.readContext` `workspace.list` `workspace.open` `workspace.rename` `workspace.create` `project.list` `project.setHidden` |
| **终端** | `terminal.create` `terminal.read` `terminal.list` `terminal.focus` `terminal.close` `terminal.sendText` |
| **Agent** | `agent.launch` `agent.resume` `agent.listSessions` `agents.list` |
| **编辑器** | `editor.open` `editor.readTypography` |
| **文件 / 外部** | `files.saveAs` `shell.openExternal` |
| **存储 / 密钥** | `storage.get` `storage.set` `storage.delete` `storage.keys` · `secrets.get` `secrets.set` `secrets.delete` `secrets.protection` |
| **设置** | `settings.get` `settings.set` |
| **外观** | `appearance.read` `appearance.apply` |
| **UI / 状态** | `notifications.show` `statusBar.update` `commands.run` `events.subscribe` `plugin.request` |
| **自动化** | `automation.list` `automation.create` `automation.update` `automation.delete` |

两个语义要特别注意：

- **`storage` 与 `secrets` 是分开的**。前者是插件自己的键值存储，后者走密钥保护通道（还有 `secrets.protection` 专门管保护级别）。**别把 token 塞 storage**。
- **参数是严格的**：传一个当前 Orca 不认识的字段，会被 `invalid_params` 拒绝。所以新版本 API 要先用 `orca.host.has('...')` 或比较 `orca.api.minor` 再调。

### 3.6 Events 与 Hooks：在 agent 干活时插一脚

Hooks 是最能体现"插件能做多大事情"的一类：

| Hook | 时机 | 能拿到 |
|:--|:--|:--|
| `agent.prompt.before` | prompt 送给 agent 之前 | `agent` `terminalId` `prompt` `inputKind` |
| `agent.tool.before` / `agent.tool.after` | agent 每次工具调用前后 | `tool` `input` `callId` `output` |
| `agent.launch.before` | agent 启动前 | `agent` `workspaceId` |
| `workspace.create.before` / `.after` | 建 worktree 前后 | `kind` `projectId` `branch` `base` |
| `editor.save.before` | 保存文件前 | `path` `languageId` `text` |
| `terminal.send` | 往终端发文本前 | `terminalId` `text` |

**这意味着插件可以做"策略网关"**：在 `agent.tool.before` 里检查参数、在 `agent.prompt.before` 里改写 prompt、在 `editor.save.before` 里做格式化/审计。这不是文档宣传，是规范里白纸黑字的 hook 列表——但它属于 `trusted-worker` 档，用户批准前你不会有这些权限。

`events`（≤5）是订阅式：`workspace.created` `workspace.removed` `workspace.changed` `agent.status.changed` `editor.typography.changed` 等。

---

## 四、发布与分发：catalog 机制

### 4.1 两种发布形态

| 形态 | 清单位置 | 用途 |
|:--|:--|:--|
| **单插件仓库** | `orca-plugin.json` 在**仓库根目录** | 公开插件、个人插件 |
| **Catalog 仓库** | 根目录放 `orca-catalog.json` + `plugins/` 目录 | 团队/企业分发，一个仓库管多个插件 |

### 4.2 catalog 文件长这样

```json
{
  "$schema": "https://raw.githubusercontent.com/stablyai/orca/main/docs/schemas/plugins/orca-catalog.v2.schema.json",
  "catalogVersion": 2,
  "name": "Acme Plugins",
  "owner": "acme",
  "plugins": [
    {
      "id": "acme.dusk",
      "source": {
        "kind": "git",
        "url": "https://github.com/acme/orca-plugins.git",
        "ref": "main",
        "path": "plugins/dusk"
      },
      "description": "A dark app theme with violet accents.",
      "categories": ["themes"],
      "releases": [
        {
          "version": "0.1.0",
          "commit": "9b496af612708954f05bfcae7b9d3e65f3eb9906",
          "contentHash": "3971aefce7cc4be19bb0c0ba5b488d64d54e9914e8029881cdd7d82dc425e04e",
          "execution": "data",
          "minimumOrca": "1.4.246",
          "name": "Dusk",
          "contributes": [ { "kind": "themes", "name": "Dusk" } ]
        }
      ]
    }
  ]
}
```

几个规则：

- **`id` = `<小写 owner>.<清单 id>`**（如 `acme.dusk`）。`publisher` 不写进清单，由 catalog 条目的 `id` 决定。
- **多版本要按"新到旧"排列**，Orca 取第一个兼容版本。**把旧版本留着**，这样你抬 `minimumOrca` 之后老客户端还能装到能跑的版本。
- 校验：`orca plugin validate ./orca-catalog.json`。

### 4.3 上架社区目录：三步，没有表单没有排队

```bash
git tag v0.1.0 && git push origin v0.1.0
gh repo edit --add-topic orca-plugin
```

顺序是：**提交并打 tag → 加 GitHub topic `orca-plugin`**。社区目录（`stablyai/orca-community-plugins`）是**自动生成**的，通常一小时内收录。想自己控制节奏就用自己的 catalog。

团队内部则用 **Settings → Plugins → ⋯ → Catalog sources…**，填 Git clone URL + ref（分支 `main` 跟随更新，或钉一个 commit 保持快照）。**私有仓库要保证 Orca 所在机器（以及目标远程服务器）有读权限**——能浏览目录但读不了插件仓库的人，会在安装时才失败。

### 4.4 安装与开发

- **从 Git**：`Add plugin → From a Git URL…`，可以贴 release/tag URL、`#v0.1.0`、40 位 commit SHA；只贴仓库 URL 则取最新版本 tag，没有 tag 就回落到默认分支。
- **从本地目录**：`Add plugin → From a folder…` 指向含 `orca-plugin.json` 的目录。
- **开发文件夹**：`⋯ → Development folders…` 加载你的工作副本，改完刷新即生效。**测发布版之前记得先把这个开发目录移除**，否则你测的是本地副本不是市场里的那份。

---

## 五、安全模型：三个真正要小心的点

### 5.1 权限是逐插件批准的，但没有全局开关

`trusted-worker` 档的插件**在你批准之前一行代码都不会跑**。官方明确写：*"There is no global switch for these full-access plugins: each one runs only after the user approves it on install. An enterprise policy to block full-access plugins may come later."*（企业级封禁策略"以后可能会有"，现在还没有。）

### 5.2 自动更新 = 已批准的权限可以被新代码继承

文档原话：*"Enabled catalog plugins can receive new code with the access you've already approved."*（已启用的 catalog 插件可以拿到**你已经批准过的那些权限**去运行新代码。）

也就是说：**你批准过一个 worker 插件，它后续自动更新拉到的新代码，仍然带着那份完全访问权限**。如果你在意这条，去 Plugins 页 `⋯ → Update plugins automatically` 关掉它，然后手动审阅更新。

### 5.3 权限审阅清单（官方给的，按类型分）

| 插件类型 | 该看什么 |
|:--|:--|
| 主题 / 图标 / 语法 / 翻译 | 它们只提供数据，**不运行任何插件代码** |
| 命令 / 快捷键 | 审阅它们触发的动作，以及绑定的按键 |
| 沙箱面板 / 编辑器 | 审阅内嵌界面能用到的 Orca 能力 |
| **Worker** | **以 Node.js 代码在你的电脑上运行，拥有完全访问权限**——只在你信任发布者和源码时才批准 |

安装时 Orca 会弹权限提示；后续版本如果**新增**了权限，UI 会变成 "Review update"，**当前版本会一直运行直到你批准**。

---

## 六、开发者体验：这套工具链是给 coding agent 设计的

这是 Orca 插件体系最被低估的部分——它不是"给人点点看"的调试工具，而是**让 agent 自己写、自己验、自己看**：

```bash
# 热重载：写 TS 类型 + 加载为开发插件 + 持续输出日志
orca plugin dev watch .
# 输出示例：
#   ↻ reloaded
#   [frame] panel.tsx:42 render failed
#   status: errored

# 静态检查：跑你的组件面板，报告每个面板画了什么、抛了什么，带 file:line:col
orca plugin check

# 截图：把面板按 Orca 实际渲染的样子存成 PNG（窗口隐藏时也能截）
orca plugin shot <plugin-key> --theme dark --width 420
# → .orca/shots/<plugin-key>-fleet.png

# 用测试动词驱动 components 面板，再截图（最多 20 个动作）
orca plugin shot <plugin-key> --act '[{"type":{"label":"New task"},"text":"Ship","submit":true}]'

# agent 友好的机器可读输出
orca plugin dev watch . --json
# 每行一个 JSON：type = loaded / log / reloaded / status / approval / check /
#                shot / shot_skipped / warning / disconnected / unloaded
```

几个设计细节非常克制：

- **批准永远不会被自动完成**。首次加载需要批准时，终端里会打印"将被授予什么"并问 `Approve and load? [y/N]`；任何其他回答（包括 `--json`、管道输出）都会**以退出码 3 失败**并打印一条让你重新执行的 `--approve <fingerprint>` 命令。
- **新增权限需要重新批准**，此时会打印 `orca plugin dev reload <dir> --approve <fingerprint>`。
- **官方还提供了 plugin authoring skill**（`orca.dev/docs/cli/skills#orca-plugin-authoring`）——你可以直接把它交给 agent，让 agent 按规范写插件。

---

## 七、市场上真实存在的插件（2026-12 抓取的真实数据）

按安装量排序的头部插件，覆盖了几乎所有贡献类型：

| 插件 | 类型 | 安装量 | 说明 |
|:--|:--|--:|:--|
| Ayu for Orca | Theme | **27k** | Ayu Light / Mirage / Dark，含代码与终端配色 |
| Excalidraw | Editor | 17.9k | 画图、改 `.excalidraw.md`、编辑 `.excalidraw.svg/.png` |
| Orca Midnight | Theme | 12.9k | 官方深色主题 |
| Material Icon Theme | Icon theme | 11.9k | 约 450 种文件类型的彩色图标 |
| Spreadsheet | Editor | 11k | 在 Orca 里编辑 xlsx/xlsm/ods，含公式、撤销，**原地保存并保留格式** |
| Orca OLED | Terminal theme | 10.1k | 纯黑终端配色 |
| Fleet Monitor | Panel | 7.3k | 本机 + **所有配对远程服务器**的 CPU / 内存实时监控 |
| Dusk & Ember | Theme | 6.8k | 紫调深色 + 暖色浅色 |
| Night Owl | Theme | 5k | Sarah Drasner 原版配色 |
| Nord / GitHub Light | Theme | 4.2k / 4k | |
| Solarized Terminal | Terminal theme | 929 | |
| Multipass VM Recipes | VM recipes | 513 | 官方出品：一次性 Multipass 工作区生命周期 |
| CodeRabbit | MCP | 19 | 通过托管 MCP 让 agent 查询 CodeRabbit 的 PR review |

近 30 天新上架的更能看到生态在往哪儿走（2026-12-22 快照）：

- **Model Config Switch for Claude Code**（Panel）——批量切换本机与多台 SSH 服务器上 Claude Code 的 Base URL / 模型 / API Key，带模板、并行切换、变更预览、自动备份与回滚
- **DB Studio**（Panel）——MySQL / PostgreSQL / SQLite 工作台
- **Multi-Repo Review**（Panel）——IDEA 风格的 Changelist + 选择性提交 + IDE 风格 diff 编辑器
- **Agent.D**（Commands）——在状态栏显示"有几个 agent 在等你"，手机/平板上直接点
- **Otto Faces**（Panel）——给 bot 配上像素脸，显示 thinking / working / waiting / done
- **G3 黑曜极光**（Panel）——动态极光背景 + 按需读取终端内容（**插件页明确标注"需要完全访问权限"**）
- **Reveal Local Copy**（Commands，macOS only）——远程服务器上复制路径，在本机 Finder 里定位

**规律很清晰**：真正被大量安装的是**低风险的 `data` 档**（主题、语法、图标），而**权限最高、价值也最高的是 `trusted-worker` 档的面板**（Fleet Monitor 7.3k、Model Config Switch、DB Studio）。中间地带的"声明型命令"（Agent.D、Reveal Local Copy）则是把 Orca 的动作重新编排成人话。

---

## 八、踩坑清单

1. **`publisher` 别写**——已废弃。写了还会被 `validate:plugin` 警告；留着只为了兼容 `engines.orca < 1.4.246` 的老客户端，且值必须等于仓库 owner。
2. **`engines.orca` 不是"你的 Orca 版本"，是"你的插件需要的最低版本"**——要取你用到的字段里最新的 `Since`。用 `.tsx` 面板就得 `>=1.4.246`，用 `whenHidden` 得 `>=1.4.291`，用 `statusBarItems`/`hooks` 得 `>=1.4.248`。
3. **`release-entry` 读的是 git HEAD**——没 commit 的改动**不会**被打进发布产物。先 commit 再生成。
4. **HTML 面板的页面在隐藏时会被销毁**——跨面板存活的状态放 `storage` 或 worker，不要放页面内存。
5. **`orca.files.saveAs` 拿不到路径**——这是设计（`status: saved` 后插件不知道文件落到哪），别试图反推。
6. **`orca.shell.openExternal` / `files.saveAs` 必须由用户手势触发**，否则返回 `not_permitted`。
7. **未知的 host 参数会被 `invalid_params` 拒绝**，不是忽略。先 `orca.host.has()` 或比 `orca.api.minor`。
8. **开发文件夹会遮蔽已安装版本**——测发布产物前先从 `Development folders…` 移除。
9. **多版本 catalog 数组要"新版本在前"**，并保留旧版本，否则抬 `minimumOrca` 时老客户端会装不上。
10. **Windows 保留名**：`icon`/`entry`/`main` 路径里出现 `..` 或 `CON` 会被直接拒绝。

---

## 九、结论

1. **Orca 的插件体系是一个"权限模型先行"的扩展系统**：四种执行档案由插件自己声明、超出即校验失败、用户按档位被要求批准不同强度的授权。这比"所有插件都是任意 JS"成熟得多。
2. **贡献点足够多，16 类**（面板、编辑器、命令、快捷键、状态栏、事件、钩子、设置、MCP、VM 配方、主题/语法/字体/翻译……），但**上限明确**——这是"防止插件把 IDE 变成垃圾场"的设计。
3. **开发体验是这套体系里最值钱的部分**：`dev watch --json` / `check` / `shot --act` 三件套，是**给 coding agent 用的**——这正好对上 Orca 自己的定位（"any CLI agent runs in Orca"）。官方甚至直接提供 plugin authoring skill。
4. **上架成本极低**：一个 tag + 一个 GitHub topic，没有表单没有人工审核，一小时内进社区目录。团队内部分发用 catalog，一个仓库管所有插件，还能钉 commit 做快照。
5. **风险点集中在 `trusted-worker`**：独立 Node 进程 + 完全访问权限 + **自动更新会继承你已批准的权限**。装插件前看清它落在哪一档，必要时关掉自动更新。

---

## 参考

- Orca 官方文档 · Install and manage plugins — https://orca.dev/docs/plugins/overview
- Orca 官方文档 · Build a plugin and catalog — https://orca.dev/docs/plugins/publish
- Orca 官方文档 · Add a custom catalog — https://orca.dev/docs/plugins/catalogs
- Orca 官方文档 · CLI reference（含 `orca plugin` 命令）— https://orca.dev/docs/cli/reference
- 规范原文 · plugin-manifest.md（清单字段全表）— https://github.com/stablyai/orca/blob/main/docs/reference/plugin-manifest.md
- 规范原文 · plugin-authoring.md（编写指南）— https://github.com/stablyai/orca/blob/main/docs/reference/plugin-authoring.md
- 规范原文 · plugin-host-api.md（宿主 API 全表）— https://github.com/stablyai/orca/blob/main/docs/reference/plugin-host-api.md
- 规范原文 · plugin-catalog.md（catalog 字段）— https://github.com/stablyai/orca/blob/main/docs/reference/plugin-catalog.md
- 官方插件仓库（一份仓库发多个插件的范例）— https://github.com/stablyai/orca-plugins
- 社区插件目录（自动生成）— https://github.com/stablyai/orca-community-plugins
- 插件市场（安装量与分类的实时数据）— https://orca.dev/plugins
