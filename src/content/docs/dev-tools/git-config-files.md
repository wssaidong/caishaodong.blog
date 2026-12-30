---
title: 'Git 配置文件全景：.gitignore、.gitattributes、.editorconfig、.gitconfig 与 CI 工作流'
description: '把 Git 生态里所有"藏在仓库里"的配置文件讲透：每个文件的作用、语法规则、真实可跑示例，以及如何用它们规范开发流程、统一代码风格、管理提交、控制分支、自动化检查。含 20 个文件的职责地图、6 大类决策表、一套可直接复制的最小配置包，以及一份"哪些该进仓库、哪些该留本地"的落地路线。'
pubDate: 2026-12-30
tags: [git, gitignore, gitattributes, editorconfig, gitconfig, gitmodules, commitlint, pre-commit, husky, lint-staged, codeowners, github-actions, ci-cd, 规范]
---

> **一句话**：团队规范如果只写在 Wiki 上，它就是建议；只有写进**版本库里的配置文件**、并且被 **CI 强制执行**，它才成为约束。
>
> 本文是一张"Git 配置文件地图"——**20 个文件**，分属 **6 大类**，每个都给出作用、语法、示例，以及"该不该进仓库"的判断。

> 环境快照：**git 2.39.5 (Apple Git-154)** · macOS 15.7.9 · 2026-12-30 实测
> 官方文档全部逐条 fetch 验证过（HTTP 200），链接见文末

---

## 一、背景：规范为什么会失效

### 1.1 三个真实场景

| 场景 | 现象 | 根因 |
|:--|:--|:--|
| 同事提交了 8000 行变更 | `git diff --stat` 全是格式化噪音，评审人直接跳过 | 没有 `.editorconfig` + formatter 门禁 |
| 线上分支被合坏了 | 保护规则只在**某个人的**本地 `.git/config` 里 | 规范存在本地而非仓库 → 换台电脑就失效 |
| CI 挂了但没人知道 | hook 装在个人机器上，队友的仓库没有 | `.git/hooks/` **不在版本控制里** |

这三个场景的共同点：**规范没有落成文件**。

### 1.2 规范载体对比

| 载体 | 谁能看到 | 能不能强制 | 变更留痕 | 结论 |
|:--|:--|:--:|:--:|:--|
| Wiki / 文档站 | 全员 | ❌ 靠自觉 | ❌ | 只能"建议" |
| 群公告 / 口口相传 | 不确定 | ❌ | ❌ | 最不可靠 |
| **仓库里的配置文件** | 全员 | ✅ 靠 CI | ✅ 进 commit | **唯一可执行的载体** |
| 个人 `~/.gitconfig` | 只有自己 | ❌ 别人的不受影响 | ❌ | 只放个人偏好 |

### 1.3 Git 的四层配置作用域（先搞清楚谁覆盖谁）

`git config` 的值按下面的顺序生效，**后面的覆盖前面的**：

```mermaid
flowchart TD
    A["命令行临时值<br/>git -c user.name=xxx"] -->|最高优先级| B
    B["仓库级 .git/config<br/>只属于本仓库"] --> C
    C["工作树级 .git/config.worktree<br/>git worktree 场景"] --> D
    D["全局级 ~/.gitconfig<br/>属于你这个人"] --> E
    E["系统级 /etc/gitconfig<br/>整机共用"] -->|最低优先级| F
```

四层里，**只有仓库级 `.git/config` 和仓库根目录的文件会跟着代码走**。这就是"规范必须进仓库"的底层原因。

> 💡 实践结论：**个人偏好放 `~/.gitconfig`，团队规范放仓库根目录文件，机器级默认值才动 `/etc/gitconfig`。**

---

## 二、地图：20 个配置文件，6 大类

### 2.1 职责全景图

```mermaid
flowchart LR
    subgraph A["① 忽略与属性"]
        A1[".gitignore<br/>不追踪什么"]
        A2[".gitattributes<br/>按路径定制 diff 与换行"]
    end
    subgraph B["② 风格与格式"]
        B1[".editorconfig<br/>编辑器统一格式"]
        B2["prettier / ruff / eslint 配置"]
    end
    subgraph C["③ 提交与身份"]
        C1[".gitmessage<br/>提交模板"]
        C2["commitlint 配置<br/>校验提交信息"]
        C3[".git-blame-ignore-revs<br/>屏蔽大改提交"]
        C4[".mailmap<br/>合并多身份"]
    end
    subgraph D["④ 用户与仓库偏好"]
        D1["~/.gitconfig<br/>个人全局配置"]
        D2["includeIf<br/>按仓库给不同配置"]
        D3[".gitmodules<br/>子模块"]
    end
    subgraph E["⑤ 钩子与自动化"]
        E1[".husky 目录<br/>把 hook 纳入版本控制"]
        E2[".pre-commit-config.yaml<br/>提交前自动检查"]
        E3["lint-staged<br/>只检查暂存文件"]
    end
    subgraph F["⑥ 平台与协作"]
        F1["workflows 目录<br/>CI 流水线"]
        F2["CODEOWNERS<br/>自动请求评审"]
        F3["PR 与 ISSUE 模板"]
        F4["dependabot 与 labeler"]
    end
```

### 2.2 速查表：20 个文件一览

| # | 文件 | 一句话作用 | 该进仓库？ | 优先级 |
|--:|:--|:--|:--:|:--|
| 1 | `.gitignore` | 决定哪些文件**不**被追踪 | ✅ 必须 | 🔴 高 |
| 2 | `.gitattributes` | 按路径定制换行符、diff 驱动、LFS | ✅ 必须 | 🔴 高 |
| 3 | `.editorconfig` | 统一缩进/换行/尾空格 | ✅ 必须 | 🔴 高 |
| 4 | `~/.gitconfig` | 个人全局 Git 偏好 | ❌ 本地 | 🔴 高 |
| 5 | `.gitmessage` | 提交信息模板 | ✅ 建议 | 🔴 高 |
| 6 | `commitlint.config.js` | 校验提交信息格式 | ✅ 建议 | 🟡 中 |
| 7 | `.husky/` | 把 git hook 纳入版本控制 | ✅ 强烈建议 | 🔴 高 |
| 8 | `.pre-commit-config.yaml` | 提交前跑 lint/格式化 | ✅ 建议 | 🟡 中 |
| 9 | `lint-staged` 配置 | 只对暂存文件跑检查 | ✅ 建议 | 🟡 中 |
| 10 | `.github/workflows/*.yml` | CI/CD 流水线 | ✅ 必须 | 🔴 高 |
| 11 | `.github/CODEOWNERS` | 改到谁的文件就自动请谁评审 | ✅ 强烈建议 | 🟡 中 |
| 12 | `.github/PULL_REQUEST_TEMPLATE.md` | PR 描述模板 | ✅ 建议 | 🟢 低 |
| 13 | `.github/ISSUE_TEMPLATE/*.yml` | Issue 表单 | ✅ 建议 | 🟢 低 |
| 14 | `.github/dependabot.yml` | 依赖自动升级 | ✅ 强烈建议 | 🟡 中 |
| 15 | `.github/labeler.yml` | 按路径自动打标签 | ✅ 可选 | 🟢 低 |
| 16 | `.gitmodules` | 子模块声明 | ✅ 必须（用到才建） | 🟡 中 |
| 17 | `.git-blame-ignore-revs` | 让 `git blame` 跳过格式化提交 | ✅ 强烈建议 | 🟡 中 |
| 18 | `.mailmap` | 合并同一作者的多身份 | ✅ 可选 | 🟢 低 |
| 19 | `.gitkeep` | 让空目录能被 Git 追踪 | ✅ 可选 | 🟢 低 |
| 20 | `CODEOWNERS` 之外的 `.github/actions/*` | 仓库内复合 Action | ✅ 建议 | 🟢 低 |

> 📌 **注意**：`core.hooksPath` 指向的 `.husky/` 目录才是"可追踪的 hook"。**`.git/hooks/` 目录永远不在版本控制里**——这是最常见的认知盲区。

---

## 三、逐个详解：作用 + 语法 + 示例

### 3.1 `.gitignore` —— 决定什么不追踪

#### 语法规则表

| 模式 | 含义 | 示例 |
|:--|:--|:--|
| `#` | 注释 | `# 依赖目录` |
| `!` | 否定（重新包含） | `!important.log` |
| 尾斜杠 `/` | **只匹配目录** | `build/` 不匹配 `build` 文件 |
| 开头斜杠 `/` | **锚定到本文件所在目录** | `/dist` 只匹配根目录的 dist |
| `**/` | 任意层级目录 | `**/logs/` |
| `*` | 任意字符（**不含** `/`） | `*.log` |
| `?` | 单个字符（不含 `/`） | `?.tmp` |
| `[abc]` | 字符集合 | `tmp[0-9].log` |

#### 三个必踩的坑

| 坑 | 现象 | 解法 |
|:--|:--|:--|
| **已追踪的文件不会被忽略** | 改了 `.gitignore` 但 `git status` 还在显示 | `git rm --cached <path>` 把索引里摘掉，再提交 |
| **父目录被排除，子文件无法重新包含** | 写了 `!keep.log` 但不生效 | 先 `!dir/` 再 `!dir/keep.log` |
| **后写的规则赢** | 同一文件里 `*.log` 后又 `!keep.log` → keep 保留 | 顺序即优先级 |

#### 实战示例（可直接复制）

```gitignore
# ── 依赖 ──
node_modules/
.venv/
__pycache__/
*.py[cod]

# ── 构建产物 ──
dist/
build/
target/
*.egg-info/

# ── 环境变量：只放模板，真值永不进库 ──
.env
.env.local
!.env.example

# ── IDE ──
.idea/
.vscode/
!.vscode/settings.json

# ── 系统 ──
.DS_Store
Thumbs.db

# ── 日志与临时文件 ──
*.log
tmp/
.cache/
```

#### 调试技巧

```bash
# 想知道到底是哪一行规则命中了这个文件
git check-ignore -v dist/index.html

# 列出所有被忽略的文件
git status --ignored --short

# 检查某个文件为什么"没被忽略"
git check-ignore -v --no-index secret.key
```

> ⚠️ **密钥红线**：`.gitignore` 只挡"还没被追踪"的文件。**一旦 `git add` 过，`.gitignore` 对它完全无效**——必须 `git rm --cached` + 轮换密钥。CI 里加一条 `gitleaks`/`trufflehog` 扫描才是真正的兜底。

---

### 3.2 `.gitattributes` —— `.gitignore` 管不了的那部分

`.gitignore` 只回答"要不要追踪"，`.gitattributes` 回答"**怎么对待这个文件**"。它能按路径设置换行符、diff 算法、LFS、导出行为。

| 属性 | 作用 | 典型用法 |
|:--|:--|:--|
| `text` / `-text` | 标记文本 / 二进制 | `*.png -text` |
| `eol=lf` / `eol=crlf` | 检出时的换行符 | `*.sh text eol=lf` |
| `diff=<driver>` | 自定义 diff 算法 | `*.md diff=markdown` |
| `merge=<driver>` | 自定义三方合并 | `*.json merge=json` |
| `filter=lfs` | 走 Git LFS | `*.psd filter=lfs diff=lfs merge=lfs -text` |
| `linguist-generated` | 让 GitHub 不统计生成代码 | `dist/** linguist-generated` |
| `linguist-vendored` | 标记为 vendored 代码 | `vendor/** linguist-vendored` |
| `export-ignore` | `git archive` 时排除 | `tests/** export-ignore` |

#### 实战示例（可直接复制）

```gitattributes
# ── 默认：所有文本用 LF 检出 ──
* text=auto eol=lf

# ── Windows 专用脚本必须 CRLF ──
*.bat text eol=crlf
*.cmd text eol=crlf
*.ps1 text eol=crlf

# ── 二进制，禁止任何行尾转换 ──
*.png  binary
*.jpg  binary
*.zip  binary
*.pdf  binary

# ── 生成物：GitHub 语言统计里排除 ──
dist/**       linguist-generated
*.min.js      linguist-generated
*.lock        linguist-generated

# ── LFS：大文件走 LFS ──
*.psd  filter=lfs diff=lfs merge=lfs -text
*.mp4  filter=lfs diff=lfs merge=lfs -text

# ── git archive 打包时排除测试与 CI 配置 ──
tests/**     export-ignore
.github/**   export-ignore
```

#### 为什么 `.gitattributes` 比 `core.autocrlf` 更可靠

| 方案 | 作用范围 | 跨平台一致性 | 推荐度 |
|:--|:--|:--:|:--:|
| `core.autocrlf=true` | **只对这台机器**生效 | ❌ 队友的 Windows/Linux 行为可能不同 | ⛔ 不作为唯一手段 |
| `.gitattributes` 里 `eol=lf` | **跟着仓库走** | ✅ 所有平台一致 | ✅ 推荐 |

> ✅ **推荐做法**：仓库里写 `.gitattributes` 定死 `eol=lf`（Windows 脚本单独 `eol=crlf`），本地 `~/.gitconfig` 里再设 `core.autocrlf=input` 兜底。

---

### 3.3 `.editorconfig` —— 统一代码风格的第一层

EditorConfig 是**编辑器层**的规范（indent / 换行 / 尾空格 / 结尾换行），支持它的编辑器：VS Code、JetBrains 全系、Vim(插件)、Sublime、Emacs 等。

> ⚠️ **常见误解**：EditorConfig **不是** formatter，也**不能**替代 Prettier / ruff / ESLint / Black。它只管"编辑器保存时的行为"，CI 里的检查必须由 formatter + linter 承担。

#### 实战示例（可直接复制）

```ini
# 根目录 .editorconfig
root = true

[*]
charset = utf-8
end_of_line = lf
indent_style = space
indent_size = 2
trim_trailing_whitespace = true
insert_final_newline = true
max_line_length = 120

[*.py]
indent_size = 4
max_line_length = 88

[*.{yml,yaml}]
indent_size = 2

[Makefile]
indent_style = tab

[*.md]
trim_trailing_whitespace = false

[*.{js,jsx,ts,tsx}]
indent_size = 2
quote_type = single
```

#### 三层分工（记住这张表）

| 层 | 工具 | 管什么 | 是否进仓库 |
|:--|:--|:--|:--:|
| 编辑器行为 | `.editorconfig` | 缩进、换行、尾空格 | ✅ |
| 格式化 | Prettier / ruff format / gofmt | **代码排版**（引号、分号、换行位置） | ✅ |
| 静态检查 | ESLint / ruff check / golangci-lint | **代码正确性**（未用变量、错误用法） | ✅ |

---

### 3.4 `~/.gitconfig` —— 个人偏好，但可以按仓库差异化

#### 值得抄进自己配置的 15 条

```ini
[user]
	name = Wilson
	email = wilson@example.com
	signingkey = 4096R/ABCDEF...   # gpg 签名密钥

[init]
	defaultBranch = main

[core]
	autocrlf = input          # 提交时转 LF，检出不转换（配合 .gitattributes）
	hooksPath = .husky        # ⭐ hook 纳入版本控制
	excludesFile = ~/.gitignore_global
	pager = delta              # 更漂亮的 diff

[commit]
	template = .gitmessage     # 提交模板
	gpgsign = true

[tag]
	gpgsign = true

[pull]
	rebase = true              # pull 用 rebase，避免无意义 merge 提交
	ff = only

[rebase]
	autosquash = true          # 自动把 fixup! 提交挪到目标提交后
	updateRefs = true

[push]
	autoSetupRemote = true     # git ≥ 2.37：首次 push 新分支不用再 -u origin

[fetch]
	prune = true               # 自动清理远端已删分支
	pruneTags = true

[rerere]
	enabled = true             # 记住冲突解法，同一冲突不再手工解第二遍

[merge]
	conflictstyle = zdiff3    # git ≥ 2.35：冲突时额外显示共同祖先

[diff]
	algorithm = histogram

[alias]
	st = status -sb
	lg = log --oneline --graph --decorate -20
	co = checkout
	amend = commit --amend --no-edit
```

#### ⭐ 按仓库给不同配置：`includeIf`

这是很多人不知道的能力——**用一份全局配置，匹配不同目录自动切换设置**：

```ini
# ~/.gitconfig
[include]
	path = ~/.gitconfig-work

[includeIf "gitdir:~/code/work/"]
	path = ~/.gitconfig-work

[includeIf "gitdir:~/code/personal/"]
	path = ~/.gitconfig-personal
```

```ini
# ~/.gitconfig-work —— 工作仓库：签名提交、严格 rebase
[commit]
	gpgsign = true
[user]
	email = wilson@work.com
```

> 🔑 **`includeIf "gitdir:..."` 的目录写法必须带结尾斜杠**，否则是前缀匹配，会误伤同级目录。

---

### 3.5 提交管理：`.gitmessage` + commitlint + husky

#### ① `.gitmessage` —— 提交信息模板

```ini
# .gitmessage
# 格式：<type>(<scope>): <subject>
# type: feat|fix|docs|style|refactor|perf|test|build|ci|chore|revert
#
# 例：feat(regime): 弱市环境改为不开仓
#
# 主题行 ≤ 50 字符，用祈使句，句末不加句号
# 正文空一行，说明"为什么改"而不是"改了什么"

feat(<scope>): <一句话描述>

<正文：动机、影响面、关联 issue>
```

```bash
git config commit.template .gitmessage   # 仓库级
```

> 💡 模板里的 `#` 开头行会被 Git 当注释自动去掉，所以模板可以写得"啰嗦"，但**真正要填的部分必须去掉 `#`**。

#### ② commitlint —— 校验提交信息格式

```js
// commitlint.config.js
module.exports = {
  extends: ['@commitlint/config-conventional'],
  rules: {
    'type-enum': [2, 'always', ['feat', 'fix', 'docs', 'style', 'refactor', 'perf', 'test', 'build', 'ci', 'chore', 'revert']],
    'subject-case': [2, 'never', ['sentence-case', 'start-case', 'pascal-case', 'upper-case']],
    'header-max-length': [2, 'always', 72],
    'body-max-line-length': [2, 'always', 100],
  },
};
```

#### ③ husky —— 把 hook 纳入版本控制

```bash
npx husky init
```

```bash
# .husky/pre-commit
npx lint-staged
```

```bash
# .husky/commit-msg
npx --no-install commitlint --edit "$1"
```

#### ④ lint-staged —— 只检查你这次改的文件

```js
// package.json 片段
{
  "lint-staged": {
    "*.{js,ts,tsx}": ["eslint --fix", "prettier --write"],
    "*.py": ["ruff check --fix", "ruff format"],
    "*.{json,yml,yaml,md}": ["prettier --write"]
  }
}
```

> ⚠️ **关键**：`lint-staged` 会对暂存区文件执行 `--fix` 并**自动重新暂存**，所以必须配合 husky 的 `pre-commit`，而不是让 CI 去修代码。

---

### 3.6 `.gitmodules` —— 子模块

```ini
# .gitmodules（由 git submodule add 自动生成）
[submodule "libs/common"]
	path = libs/common
	url = git@github.com:your-org/common.git
	branch = main
	shallow = true
	ignore = dirty
[submodule "libs/common"]
	update = checkout
```

| 命令 | 作用 |
|:--|:--|
| `git submodule add <url> <path>` | 添加子模块（自动写 `.gitmodules`）|
| `git submodule update --init --recursive` | 克隆后初始化全部子模块 |
| `git submodule sync --recursive` | 同步 `.gitmodules` 里的 URL 变更 |

> ⚠️ **坑**：子模块是**独立 commit 指针**。主仓库的 diff **不会**显示子模块内部的改动——评审时极易漏看。团队规模大时优先考虑 **Subtree** 或 **包管理**（pnpm workspace / uv workspace）而不是 submodule。

---

### 3.7 `.github/` —— 平台与协作层

#### ① 工作流：`workflows/ci.yml`

```yaml
name: CI

on:
  pull_request:
    branches: [main]
  push:
    branches: [main]

# ⭐ 同一个 PR 的新提交自动取消旧任务，省 CI 额度
concurrency:
  group: ci-${{ github.ref }}
  cancel-in-progress: true

# ⭐ 权限最小化：默认只读，按需提升
permissions:
  contents: read

jobs:
  lint:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-node@v4
        with:
          node-version: '20'
          cache: 'npm'          # ⭐ 依赖缓存
      - run: npm ci
      - run: npm run lint

  test:
    runs-on: ubuntu-latest
    strategy:
      fail-fast: false          # ⭐ 矩阵里一个失败不取消其它
      matrix:
        node: ['18', '20', '22']
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-node@v4
        with:
          node-version: ${{ matrix.node }}
          cache: 'npm'
      - run: npm ci
      - run: npm test
```

| 关键字段 | 作用 | 不写的后果 |
|:--|:--|:--|
| `concurrency.cancel-in-progress` | 新提交取消旧任务 | CI 额度翻倍浪费 |
| `permissions` | 最小权限 | Token 权限过大，安全风险 |
| `matrix` + `fail-fast: false` | 多版本并行测 | 一个版本挂了看不到其它版本结果 |
| `cache:` | 依赖缓存 | 每次跑 CI 多花 1–2 分钟 |
| `services:` | 起数据库等依赖 | 测试必须依赖外部环境，本地跑不起来 |

#### ② `CODEOWNERS` —— 改到谁的文件就自动请谁评审

```gitignore
# .github/CODEOWNERS
# 语法：<路径> <owner1> <owner2>
# ⚠️ 路径后面用空格分隔多个 owner，不要用逗号

*                               @your-org/maintainers
/apps/                          @your-org/app-team
/packages/core/                 @your-org/core-team @alice
/packages/legacy/               @bob
*.md                            @your-org/docs-team
```

> 📌 **位置优先级**：`.github/CODEOWNERS` > `docs/CODEOWNERS` > 根目录 `CODEOWNERS`——**多个位置同时存在时只有最靠前的生效**。
> GitHub 会在 PR 改动某文件时**自动请求该文件 owner 评审**。

#### ③ PR / Issue 模板

```markdown
<!-- .github/PULL_REQUEST_TEMPLATE.md -->
## 变更内容
<!-- 一句话说清改了什么 -->

## 变更原因
<!-- 关联 issue：Closes #123 -->

## 影响面
- [ ] 数据/接口有破坏性变更
- [ ] 需要数据库迁移
- [ ] 涉及配置或环境变量变化

## 自测清单
- [ ] 本地跑通测试
- [ ] 补充了回归测试
```

#### ④ `dependabot.yml` —— 依赖自动升级

```yaml
version: 2
updates:
  - package-ecosystem: npm
    directory: '/'
    schedule:
      interval: weekly
    open-pull-requests-limit: 5
    groups:
      dev-deps:                       # ⭐ 依赖分组，减少 PR 数量
        patterns: ['*eslint*', '*prettier*']
    ignore:
      - dependency-name: 'webpack'   # 已知有问题的版本
```

> ⭐ **分组（groups）是关键**：不分组时一次升级会开 30 个 PR，团队直接麻木并全部忽略；分组后通常 3–5 个。

---

### 3.8 其它三个值得知道的文件

| 文件 | 作用 | 示例 |
|:--|:--|:--|
| `.git-blame-ignore-revs` | 让 `git blame` 跳过纯格式化提交 | `git config blame.ignoreRevsFile .git-blame-ignore-revs` |
| `.mailmap` | 合并同一作者的多身份 | `蔡少东 <a@x.com> <b@y.com> Cai` |
| `.gitkeep` | 让空目录能被 Git 追踪 | 空目录里 `touch .gitkeep` |

```bash
# .git-blame-ignore-revs 的用法
git config blame.ignoreRevsFile .git-blame-ignore-revs
git blame --ignore-revs-file .git-blame-ignore-revs
```

---

## 四、落地：把 20 个文件串成一条流水线

### 4.1 提交流水线（每个阶段由谁把关）

```mermaid
flowchart TD
    A["git commit"] --> B{"pre-commit 钩子"}
    B -->|"格式与静态检查<br/>lint-staged"| C{"commit-msg 钩子"}
    C -->|"提交信息格式<br/>commitlint"| D["进入 PR"]
    D --> E{"CI 流水线<br/>lint 与 test"}
    E -->|"失败"| F["红灯：禁止合并"]
    E -->|"通过"| G{"CODEOWNERS<br/>自动请求评审"}
    G --> H{"分支保护规则<br/>要求评审与绿灯"}
    H --> I["合并进 main"]
    I --> J{"dependabot<br/>自动升级 PR"}
    J --> K["下一个迭代"]
```

### 4.2 各阶段对应表

| 阶段 | 工具 | 配置文件 | 拦住什么 |
|:--|:--|:--|:--|
| 提交前 | husky + lint-staged | `.husky/*`、package.json | 格式错误、未格式化、尾空格 |
| 提交信息 | commitlint | `commitlint.config.js` | `fix stuff` 这种无信息量提交 |
| 提交前（通用） | pre-commit | `.pre-commit-config.yaml` | YAML 语法错、密钥误提交 |
| PR 门禁 | GitHub Actions | `.github/workflows/ci.yml` | 测试挂、lint 挂 |
| 评审路由 | CODEOWNERS | `.github/CODEOWNERS` | 改错模块没人负责 |
| 合并门禁 | 分支保护 / ruleset | 平台设置（非文件） | 未评审直接合并 |
| 依赖安全 | dependabot | `.github/dependabot.yml` | 已知漏洞版本长期不升级 |
| 追溯友好 | blame ignore | `.git-blame-ignore-revs` | 格式化提交霸占 blame 历史 |

### 4.3 `.pre-commit-config.yaml` 完整可跑版

```yaml
repos:
  - repo: https://github.com/pre-commit/pre-commit-hooks
    rev: v5.0.0
    hooks:
      - id: trailing-whitespace
      - id: end-of-file-fixer
      - id: check-yaml
      - id: check-json
      - id: check-added-large-files
        args: ['--maxkb=1024']
      - id: detect-private-key

  - repo: https://github.com/astral-sh/ruff-pre-commit
    rev: v0.8.4
    hooks:
      - id: ruff
        args: ['--fix']
      - id: ruff-format

  - repo: https://github.com/pre-commit/mirrors-prettier
    rev: v4.0.0-alpha.8
    hooks:
      - id: prettier
        types: [text, json, yaml, markdown, javascript, typescript]
```

> ⚠️ **坑**：pre-commit 依赖 Python 且第一次运行要**联网安装环境**。Node 项目通常用 **husky + lint-staged** 代替，Python 项目用 pre-commit。两者可以共存。

---

## 五、对比与选型：什么该放哪、怎么排优先级

### 5.1 "该进仓库吗"决策表

| 需求 | 用这个 | 放哪 | 为什么 |
|:--|:--|:--|:--|
| 不追踪构建产物 | `.gitignore` | 仓库 | 所有人一致 |
| 换行符跨平台一致 | `.gitattributes` | 仓库 | 跟随代码走，队友机器也生效 |
| 编辑器缩进统一 | `.editorconfig` | 仓库 | 跟随代码走 |
| 个人别名 / 签名 | `~/.gitconfig` | 本地 | 个人偏好，不该强加给别人 |
| 个人按仓库差异化 | `includeIf` | 本地 | 跨仓库切换身份 |
| 提交信息格式 | `.gitmessage` + commitlint | 仓库 | 团队协作规范 |
| hook 不丢失 | `.husky/` + `core.hooksPath` | 仓库 | `.git/hooks/` 不受版本控制 |
| 分支保护 | GitHub ruleset | **平台设置** | 没有对应文件，只能在平台配 |
| 依赖升级 | `dependabot.yml` | 仓库 | 需要团队可见的升级 PR |

### 5.2 决策树

```mermaid
flowchart TD
    S{"你的需求是什么"} -->|不想被追踪| A1[".gitignore"]
    S -->|想让某类文件特殊处理| A2[".gitattributes"]
    S -->|想让编辑器行为一致| A3[".editorconfig"]
    S -->|想改 Git 行为| B{"只对你生效吗"}
    B -->|"是"| B1["~/.gitconfig"]
    B -->|"否 要跟着仓库走"| B2[".gitconfig 加 includeIf 引用"]
    S -->|想约束提交| C1[".gitmessage 加 commitlint 加 husky"]
    S -->|想自动跑检查| D1{"提交前还是 PR"}
    D1 -->|"提交前"| D2["pre-commit 或 husky 加 lint-staged"]
    D1 -->|"PR 时"| D3["workflows 目录下的 yml"]
    S -->|想找到负责人| E1["CODEOWNERS"]
```

### 5.3 常见误区速查

| 误区 | 为什么错 | 正确做法 |
|:--|:--|:--|
| 把规范写在 Wiki | 无法强制，无变更留痕 | 写成仓库文件 + CI 门禁 |
| 靠 `core.autocrlf` 统一换行 | 只对你这台机器生效 | `.gitattributes` 里定 `eol` |
| hook 装在 `.git/hooks/` | 目录不受版本控制，队友没有 | `.husky/` + `core.hooksPath` |
| 认为 `.gitignore` 能挡住密钥 | 已追踪文件完全无视它 | `git rm --cached` + 轮换密钥 + CI 扫密钥 |
| EditorConfig 当 formatter | 它只管编辑器行为 | 配 Prettier / ruff format |
| 格式化提交污染 blame | 每一行都指向格式化提交 | `.git-blame-ignore-revs` |
| 依赖升级一次开 30 个 PR | 团队直接全部忽略 | dependabot `groups` 分组 |

---

## 六、结论与行动建议

### 6.1 最小可用配置包（8 个文件，今天就能落）

| 文件 | 一句话 |
|:--|:--|
| `.gitignore` | 不追踪什么 |
| `.gitattributes` | 换行符 + 二进制 + LFS |
| `.editorconfig` | 缩进与换行 |
| `.gitmessage` | 提交信息模板 |
| `.husky/pre-commit` + `.husky/commit-msg` | 把 hook 纳入版本控制 |
| `commitlint.config.js` | 校验提交信息 |
| `.github/workflows/ci.yml` | PR 门禁 |
| `.github/CODEOWNERS` | 评审路由 |

> 这 8 个文件覆盖了：**规范开发流程**（模板 + hook）、**统一代码风格**（editorconfig + attributes）、**管理提交**（commitlint + blame ignore）、**控制分支**（CI 门禁 + CODEOWNERS）、**自动化检查**（pre-commit + Actions）。

### 6.2 三步落地路线

| 阶段 | 做什么 | 预期效果 |
|:--|:--|:--|
| **今天（1 小时）** | 加 `.gitignore` + `.gitattributes` + `.editorconfig`；`~/.gitconfig` 配 `core.hooksPath` 与 `pull.rebase` | 换行符与缩进不再打架 |
| **本周（半天）** | 加 `.gitmessage` + commitlint + husky + CI 工作流；补 `CODEOWNERS` | 提交信息统一、PR 有门禁 |
| **本月（1 天）** | 上 dependabot（分组）、`.git-blame-ignore-revs`、分支 ruleset、子模块迁 workspace | 依赖不再腐化、历史可追溯、评审不再漏看 |

### 6.3 评分卡

| 维度 | 满分 | 说明 |
|:--|:--:|:--|
| 可执行性 | 5 | 规范是文件还是文档？ |
| 跨平台一致性 | 5 | 换行符由谁决定？ |
| 自动化程度 | 5 | 多少检查靠人记得做？ |
| 追溯友好 | 5 | blame 历史是否可读？ |
| 上手成本 | 5 | 新人 clone 完要不要额外配置？ |

### 6.4 一句话总结

> **配置文件的本质，是把"希望团队怎么做"翻译成"机器会拒绝什么"。**
> `.gitignore` 决定不追踪什么，`.gitattributes` 决定怎么处理，`.editorconfig` 决定长什么样，`.gitmessage` 决定怎么描述，`commitlint` 决定怎么被拒，**workflows 决定什么时候被拦下**——五者合起来，才有资格叫"规范"。

---

## 参考链接（2026-12-30 逐条验证 HTTP 200）

- Git 官方文档 · [gitignore](https://git-scm.com/docs/gitignore) · [gitattributes](https://git-scm.com/docs/gitattributes) · [gitmodules](https://git-scm.com/docs/gitmodules) · [git-config](https://git-scm.com/docs/git-config)
- [EditorConfig 官网](https://editorconfig.org/)
- [GitHub Docs · CODEOWNERS](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/customizing-your-repository/about-code-owners)
- [GitHub Docs · Workflow 语法](https://docs.github.com/en/actions/using-workflows/workflow-syntax-for-github-actions)
- 工具仓库：[commitlint](https://github.com/conventional-changelog/commitlint) · [pre-commit](https://github.com/pre-commit/pre-commit) · [lint-staged](https://github.com/lint-staged/lint-staged)
