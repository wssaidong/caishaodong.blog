---
title: '从 Kong 网关出发：如何发展 Kong 的插件与生态（LLM 网关时代的路线图）'
description: '结合两篇 LLM 网关与 Agent 路由一线文章，盘点 Kong Plugin Hub 的 143 个插件事实，给出 Kong 插件与生态的四层发展路线、插件开发选型矩阵与三条落地路径'
pubDate: 2026-12-14
tags: [kong, api-gateway, ai-gateway, llm, plugin, ecosystem, kongctl, mcp]
---

> 两篇一线文章给出了一张清晰的路线图：**LLM 网关正在从「流量入口」变成「智能体治理层」**。而通用网关在这条路上的位置，恰好由两篇原文自己回答了——"Nginx / APISIX / Kong：通用网关，适合做第一层入口；**但是原生不懂 LLM KV、token、模型路由，需要写大量自定义插件**"。
>
> 这句话既是 Kong 的短板清单，也是它的机会清单。本文做三件事：把两篇原文的能力主张压缩成一张能力地图；用官方数据盘点 Kong 现在已经补上了哪些；然后从**插件与生态**的视角，给出 Kong 该往哪走、怎么走、谁该做什么。

---

## 一、两篇原文的能力地图

### 1.1 文章一：LLM 服务网关的四大核心能力

原文把 LLM 网关拆成四块，每块都对应"通用网关默认没有、必须额外做"的东西：

| 能力 | 核心主张 | 通用网关的缺口 |
|:--|:--|:--|
| **架构分层** | 网关不参与 token 计算，只做转发、调度、管控；只关心请求、QPS、权限、路由策略、隔离 | 需要独立部署（网关是 CPU 服务，不能占 GPU）|
| **负载均衡** | LLM 是长流 + 显存有状态服务，必须**感知 GPU 利用率 / KV Cache 水位 / 批队列长度**，而不是只看连接数 | 传统轮询会把请求送进 KV 已堆满的节点，直接 OOM |
| **多模型路由** | model 参数路由（OpenAI 标准）> Header 业务标签 > Prompt 语义路由（**不要在网关里跑大模型分类**）> 权重灰度 | 通用网关只认 path/host/header，认不了 body 里的 `model` 字段 |
| **限流熔断降级** | 按 **token**（不是 QPS）、按并发、按模型池、按 RPM 多维限流；熔断摘除故障节点；降级回小模型 | 传统限流只有 QPS/RPM，长输出请求能把成本打穿 |

原文给的模块拆解很值得直接抄成插件清单：协议适配层（SSE 流式转发）、鉴权权限层、路由规则引擎、负载均衡模块、限流配额模块、观测模块、队列模块（可选，且是双刃剑）。

### 1.2 文章二：Agent Harness 里的 Model Router

第二篇把"路由"从网关的一个功能提升为一个独立治理层，六大技术体系：

| 子系统 | 要解决的问题 |
|:--|:--|
| **路由大脑** | 任务特征表征 → 决策。三条路线：规则路由（基线，可审计）、语义路由（主流，轻量分类/嵌入模型）、强化学习路由（前沿）|
| **模型能力画像库** | 每个候选模型能干什么不能干什么；且必须**动态更新**（接入 Trace 采集真实指标），静态画像会随版本迭代失效 |
| **多维约束引擎** | 成本、SLA 时延、安全合规、后端负载四类约束下的组合优化 |
| **降级 / 熔断 / 重试** | 优雅降级到备选模型；差异化重试（高危任务禁止自动重试，走 HITL）；结果投票路由（高价值任务多模型投票）|
| **上下文继承与子任务拆分** | 同一 Agent 会话的子任务可分给不同模型；跨模型要做提示模板转换层 |
| **轨迹埋点与反馈闭环** | 每次路由决策打 trace_id，反馈样本回流训练路由模型 |

原文还给了**八个核心挑战**，其中三个直接命中网关实现：任务复杂度与文本长度**弱相关**（短问题可能需要强推理）；能力画像**动态漂移**；安全/成本/时延**三角冲突**没有全局最优解。

### 1.3 两篇文章的交集，就是 Kong 生态的机会

```mermaid
flowchart TB
    subgraph W["两篇原文共同要求的能力"]
        A1["多维限流<br/>token 与并发"]
        A2["模型感知的负载均衡<br/>感知 KV 与 GPU 水位"]
        A3["多模型路由<br/>model 字段与灰度分流"]
        A4["Prompt 级安全<br/>护栏与脱敏"]
        A5["路由决策可解释<br/>trace 与审计"]
        A6["降级与熔断<br/>故障切换到备选模型"]
    end
    subgraph K["Kong 现在的落点"]
        K1["AI Rate Limiting Advanced<br/>与 Metering 及计费"]
        K2["AI Proxy Advanced 的 balancer<br/>仍缺 GPU 与 KV 感知"]
        K3["AI Model 实体<br/>与 AI Model Provider"]
        K4["AI Prompt Guard<br/>与语义护栏插件"]
        K5["OpenTelemetry 与 Prometheus<br/>加 AI 专属指标"]
        K6["Load balancing 故障切换<br/>与上游健康探测"]
    end
    A1 --> K1
    A2 --> K2
    A3 --> K3
    A4 --> K4
    A5 --> K5
    A6 --> K6
```

左边是原文要的，右边是 Kong 的落点。**中间那条"仍缺 GPU 与 KV 感知"的连线是本文的关键判断**：它既是 Kong 插件生态最值得发力的缝隙，也是自研与第三方都能做的方向。

---

## 二、Kong 事实盘点（官方数据）

### 2.1 版本与节奏

| 项 | 事实 |
|:--|:--|
| 最新主版本 | **Kong Gateway 3.16**（首次发布 2026-09-15），当前补丁 3.16.0.4（2026-11-30）|
| LTS 线 | 3.14 LTS、**3.10 LTS**（3.10.0.0 首发 2025-03-27）|
| 支持矩阵 | 3.16 / 3.15 / 3.14 LTS / 3.13 / 3.10 LTS |
| 迭代信号 | 3.10.0.10 起**每次补丁都在动 AI 插件**：AI Semantic Cache 连续修 4 个缓存隔离类 CVE（不缓存已认证响应、缓存键纳入 Host 与 consumer、修复 mutation 串缓存）|

### 2.2 Plugin Hub：143 个插件的真实分布

这是官方 Plugin Hub（`developer.konghq.com/plugins`）的完整清单统计，按去重后的插件条目计：

| 分类 | 数量 | 备注 |
|:--|--:|:--|
| Traffic Control | **27** | 限流、缓存、Kafka/Solace 消费、Mocking、OAS 校验等 |
| **3rd Party Plugins** | **28** | 生态供给的主要来源 |
| **AI** | **23** | A2A / MCP Proxy、Prompt Guard、Semantic Cache、RAG Injector 等 |
| Authentication | 18 | 含 OIDC、SAML、JWT Signer、Vault Auth 等 |
| Transformations | 16 | Request/Response Transformer、jq、DeGraphQL、gRPC-Web 等 |
| Security | 9 | Bot Detection、OPA、JSON/XML Threat Protection 等 |
| Logging | 8 | File/HTTP/Kafka/TCP/UDP/Syslog 等 |
| Analytics & Monitoring | 7 | Prometheus、OpenTelemetry、Datadog、Zipkin、StatsD |
| Serverless | 5 | AWS Lambda、Azure Functions、OpenWhisk、Pre/Post Function |
| Monetization | 2 | Metering & Billing、Entitlement Enforcement |
| **合计** | **143** | 官方（Kong Inc.）115 + 第三方 28 |

**结论一：AI 是 Kong 现在最激进的方向。** 23 个 AI 插件覆盖了从代理到治理的完整链路：

- **代理层**：AI Proxy（单目标）、AI Proxy Advanced（多目标 + 负载均衡 + 语义均衡）、AI RAG Injector（向量化库自动注入）、AI MCP Proxy（REST API 转 MCP 工具）、AI A2A Proxy（A2A 协议流量）
- **治理层**：AI Prompt Guard（关键词白/黑名单）、AI Semantic Prompt Guard / AI Semantic Response Guard（语义级护栏）、AI PII Sanitizer（脱敏）、AI Custom Guardrail（接第三方护栏服务）、AI AWS Guardrails / AI Azure Content Safety / AI GCP Model Armor（复用云厂商安全服务）、AI LLM as Judge（模型互评）
- **成本层**：AI Prompt Compressor（压缩 prompt 省 token）、AI Semantic Cache（语义缓存）、AI Rate Limiting Advanced（token 级限流）、Model Cost Management（按缓存/上下文窗口/服务层级算真实成本）

**结论二：生态分工已经成型。** 28 个第三方插件里，安全厂商占了大头：Harness（AI Security / WAAP）、CrowdStrike Falcon AIDR（Request / Response / MCP 三个插件）、Akamai API Security、Imperva、Wallarm、Salt Security、Skyflow De-identify、Straiker、Noma Runtime Protection、Prisma AIRS API Intercept、TrendAI、DataDome、Inigo、Impart、VeriKnox；商业化侧有 Moesif、Amberflo；基础设施侧有 AWS Request Signing、Kong Spec Expose、Kong Splunk Log 等。

### 2.3 AI Gateway 2.x：从"插件"到"实体"

这是过去一年 Kong 架构层面最大的变化，也是做插件规划时必须知道的前提——**它改变了插件的生存空间**：

| V1（Kong Gateway 模型）| V2（AI Gateway 2.x 原生实体）| 变化要点 |
|:--|:--|:--|
| AI Proxy Advanced 挂在 Service/Route | **AI Model** | 一个虚拟模型一条记录，多 target |
| `config.targets[].model.provider` 内联凭据 | **AI Model Provider** | 供应商凭据声明一次，多模型引用 |
| `route_type` | `capabilities[]` + `formats.type` | 能力与格式解耦 |
| `model.options[].input_cost/output_cost` | Model cost management | 成本模型对齐厂商计费口径 |
| AI MCP Proxy 的 `mode` | **AI MCP Server**（新增 `upstream-server` 类型）| MCP Server 变成一等公民 |
| AI A2A Proxy | **AI Agent** | A2A 一等支持，含 URL 重写与 A2A 分析 |
| Plugins | **Policies**（`type` 对应 plugin，`config` 不变）| 策略可挂载到多种实体上 |
| Consumers / Consumer Groups | **AI Consumer / AI Consumer Group** | 面向 AI 的消费方与配额组 |

同时补上了**控制面与工具链**：Konnect 托管、**kongctl**（声明式 + 命令式管理）、**decK**（自托管）、**Kong Konnect MCP**（让 Agent 直接操作 Konnect）、Kong Identity（Principals / Directories / API Keys）。

协议侧也已经占位：MCP（模型上下文协议）、A2A（Agent 间协议）、以及直接代理 **Claude Code / Codex CLI / Qwen Code CLI** 这类 AI 命令行工具的流量。

---

## 三、Kong 插件与生态的四层发展路线

这是本文的核心判断。四层不是时间序，而是**分工序**：每一层回答"这件事该由谁做"。

```mermaid
flowchart LR
    L4["L4 平台层<br/>实体模型与声明式管理<br/>Konnect 与 kongctl 与 decK"]
    L3["L3 生态层<br/>第三方插件承接长尾<br/>安全厂商与商业化厂商"]
    L2["L2 决策层<br/>request-callout 与 CEL<br/>把路由大脑外部化"]
    L1["L1 原生层<br/>Lua 与 PDK 深度集成<br/>token 限流与语义缓存与护栏"]
    L4 --> L3
    L4 --> L2
    L4 --> L1
    L3 --> L2
    L2 --> L1
```

### L1 原生层：只有和网关内核强耦合的能力才值得原生做

判断标准很简单：**这件事是否必须读写请求体、连接池、缓存或路由决策**。

| 能力 | Kong 落点 | 为什么必须原生 |
|:--|:--|:--|
| token 级限流与配额 | AI Rate Limiting Advanced + Metering & Billing | 要在响应流里数 token 并按主体扣配额，必须贴着流处理 |
| 语义缓存 | AI Semantic Cache | 要读 prompt 做向量检索、命中后**不走上游**，必须改写响应链路 |
| prompt 脱敏与护栏 | AI PII Sanitizer / Prompt Guard / 语义护栏 | 要改写请求体，且必须保证"改完再转发"不漏 |
| 上游健康与故障切换 | Load balancing / 上游健康探测 / Service Protection | 熔断摘除要控制真实上游连接 |
| 成本核算 | Model Cost Management + Entitlement Enforcement | 需要按缓存命中、上下文窗口、服务层级算钱 |

这一层的开发方式有四种，**成本差一个数量级**，选错就是浪费：

| 方式 | 技术栈 | 何时选 | 代价 |
|:--|:--|:--|:--|
| **Lua 插件 + PDK** | LuaJIT / OpenResty | 要读写请求体、流式改写、访问 Kong 内部状态 | 与网关同进程，性能最好，但受 Lua 生态与代码审查约束 |
| **External Plugin（Go / Python）** | pluginserver + PDK | 算法复杂、要用 ML 库或云 SDK | 进程外调用有 IPC 开销，但工程体验好、生态自由 |
| **Pre/Post Function** | 内联 Lua | 一次性胶水逻辑、临时实验 | 不可版本化、不可测试，**别拿它写生产逻辑** |
| **CEL expressions** | 声明式表达式 | 决策规则要从"代码"变成"配置" | 不写代码即可按请求动态计算插件参数 |

**CEL 这一条值得单独说。** 官方在 AI Gateway 2.3 起支持在策略的 `expressions` 对象里放 CEL 表达式，与静态 `config` 并列：

- `config.limit` = 10（静态兜底）、`expressions.limit` = `principal.metadata.rate_limit`
- **每个请求求值一次**，表达式成功则覆盖该字段，**失败则静默回落到静态值**
- 效果：一份 Rate Limiting Advanced 策略，就能按已认证 Principal 的元数据给每个调用方不同的限额与计数键

这正好把原文"多维约束引擎"里最烦人的部分（成本/SLA/安全约束随主体变化）从代码降级成了配置。**但要注意那个"静默回落"**——表达式写错不会报错，只会悄悄用兜底值，审计上必须盯住。

### L2 决策层：把"路由大脑"外部化，而不是硬塞进网关

原文的模型路由，从规则到语义到强化学习，复杂度会一路上升；而网关是**每个请求都要经过的同步路径**。原文自己也警告："**不要在网关里跑大模型做分类**，会把网关变成瓶颈。"

Kong 侧现成的两个抓手正好对应：

| 抓手 | 机制 | 承载什么 |
|:--|:--|:--|
| **request-callout**（Enterprise）| 在转发上游前插入任意 API 调用 | 把自研 Router 服务接进来：网关问"这个请求该给谁"，Router 回一个决策 |
| **CEL expressions** | 策略字段按请求动态求值 | 把轻量规则留在网关内：header 标签路由、模型名正则、优先级兜底 |

于是有了本文最推荐的一种架构——**两层分工**：

```mermaid
flowchart TB
    C["客户端与 Agent"] --> GW["Kong Gateway 数据面"]
    GW --> L["L1 原生策略<br/>认证与 token 限流与护栏与成本"]
    L --> RC["request-callout<br/>决策调用"]
    RC --> R["Router 服务<br/>规则与语义与画像库"]
    R -->|"返回目标模型与降级意图"| GW
    GW --> P["推理集群<br/>多模型与多副本"]
    GW --> OBS["OpenTelemetry 与 Prometheus<br/>路由决策埋点"]
    RC -.->|"trace_id 与决策理由"| OBS
```

三条设计原则：

1. **网关不决策，只执行**。Router 挂了要有降级路径——CEL 或静态规则兜底，绝不能因为一个决策服务不可用就全站 500。
2. **决策必须留痕**。原文强调每次路由决策都要打 trace_id（原始任务、路由理由、选中模型、是否降级、成功失败），这正是可观测层该接的接口。
3. **降级方向要显式**。原文的"优雅降级"（强模型超时自动降级到小模型 + 更多工具检索）在网关侧可以表达为：Router 返回的决策里带上"允许的降级目标列表"，而不是网关自己去猜。

### L3 生态层：第三方插件该接什么、Kong 该让出什么

Kong 的 Plugin Hub 已经给出了答案的形状——**28 个第三方插件全部集中在厂商快速迭代的长尾领域**：AI 安全（检测、护栏、脱敏、审计）、API 安全（Akamai、Imperva、Salt、Wallarm、TrendAI、DataDome、Inigo）、商业化计量（Moesif、Amberflo）、以及"补 Kong 官方白标"的实用插件（Kong Spec Expose、Kong Splunk Log、Kong Upstream JWT、Kong Service Virtualization）。

这说明生态分工的规律是：

| 特征 | 归属 | 理由 |
|:--|:--|:--|
| 需要厂商自己的模型 / 规则库 / 云的 SDK，且迭代频繁 | **第三方** | 厂商迭代速度远超网关发版节奏（CVE 修复都是天级）|
| 与 Kong 内部状态、路由、连接、流强耦合 | **Kong 原生** | 第三方插件做不到同等深度 |
| 纯声明式规则 | **配置**（CEL / 路由规则） | 不该变成代码，更不该变成插件 |
| 需要长期商业化与计费 | **第三方 + Metering** | Kong 提供计量底座，厂商提供定价策略 |

Hub 上还引入了**信任分级**（Third Party / Premium Partner / Trusted Content / Enterprise only / AI License Required），这本身就是生态治理的雏形。**对做插件的人的现实提示**：目标市场越来越集中在"AI 安全"与"计量商业化"两条线上——这两类恰好是原文里最痛的安全与成本问题的直接对应物。

### L4 平台层：实体模型决定了插件的"生存方式"

AI Gateway 2.x 把 plugin 抽象成 Policy，把配置对象变成实体，这对写插件的人影响是根本性的：

- **Policy 的 `type` 对应一个 plugin、`config` 保持不变** → 插件本身仍然可用，但**它能挂在哪些实体上**变了
- **AI Model 取代了"Service + Route + AI Proxy Advanced"的组合** → 插件作者不用再关心传统路由模型，但必须适配 `capabilities` / `formats` / `targets` 这套新词汇
- **kongctl 与 decK 是等价声明面** → 插件的配置 schema 必须**声明式可描述**，否则声明式工具链就用不了
- **Kong Konnect MCP 让 Agent 直接操作控制面** → 插件的 schema 会成为 Agent 操作的 API 契约，命名与语义清晰度直接影响 Agent 能不能用对

**结论：插件的价值不再只是"拦截器"，而是"AI Agent 可操作的治理能力单元"。** 一个 schema 混乱的插件，在 MCP 时代会直接被 Agent 调错。

---

## 四、给三类人的落地路径

### 4.1 已有 Kong 团队：用三个原生插件搭出 LLM 网关 MVP

不需要写代码，按这个顺序接：

| 步骤 | 配置 | 落地的东西 |
|:--|:--|:--|
| 1 | AI Model + AI Model Provider | 统一 OpenAI / Anthropic / Bedrock / Gemini 凭据，模型池与故障切换 |
| 2 | AI Rate Limiting Advanced | token 与并发双维限流，按 AI Consumer Group 分配额 |
| 3 | AI Prompt Guard + AI PII Sanitizer | 入口侧护栏与脱敏 |
| 4 | AI Semantic Cache | 重复/近似 prompt 不打上游，直接省成本 |
| 5 | Model Cost Management | 按缓存命中与上下文窗口算真实成本，设预算与告警 |

**先不要自己写模型路由。** 原文说得明白：路由模型本身要推理、要 token、要时延——"为了节省主模型成本引入 Router，但 Router 本身又增加开销"。先用 `model` 字段路由 + 权重灰度（AI Model 的 targets 天然支持多目标与 balancer），等真的遇到复杂场景再上 L2。

### 4.2 已有 Router 服务：怎么挂进 Kong

1. Router 服务暴露 `POST /decide`，入参是脱敏后的请求特征（模型名、header 标签、预算档位、任务类型），出参是目标模型 / 目标池 / 降级意图
2. 用 **request-callout** 在转发前调用它，设超时（几十毫秒级）与失败策略
3. 失败时回落到静态路由规则（CEL 或传统路由），**保证不因决策服务抖动而全站失败**
4. Router 的决策理由与结果写入 trace，走 OpenTelemetry 出网
5. 用 AI Proxy Advanced 的 balancer + fallback 承接"Router 说要降级"的场景

### 4.3 想做插件生态：五条硬准则

从 L3/L4 的规律倒推，第三方插件要活下来、活得久，需要满足：

1. **schema 必须声明式可描述** —— 能被 decK / kongctl / Konnect 完整表达，否则声明式工具链直接跳过你
2. **不绑控制面实现** —— 尽量不依赖 CP 内部结构，否则每次 Kong 升级都可能断
3. **自带可观测性** —— 打标准指标与日志，别让用户自己拼
4. **明确 license 与依赖边界** —— Hub 上的信任分级就是这个信号的放大器
5. **迭代节奏独立于网关发版** —— 厂商型插件必须能热更，而不是等 Kong 的 LTS 节奏

---

## 五、风险与避坑

把两篇原文的避坑清单与 Kong 侧的真实情况合并：

| 坑 | 原文怎么说 | 在 Kong 上具体是什么 |
|:--|:--|:--|
| **只用 QPS 限流** | "很容易被长文本请求打穿" | 必须用 AI Rate Limiting Advanced 做 token 限流；QPS 限流只是入门档 |
| **负载均衡不感知 GPU/KV** | "流量分配看着均匀，实际部分节点显存爆满" | **Kong 目前也没有原生解**：AI Proxy Advanced 的 balancer 是标准的按目标数/权重/一致性哈希思路，感知不到 KV 水位。要么靠推理侧做分布式前缀缓存，要么自己写 Go external plugin 拉指标 |
| **网关跑重逻辑** | "网关是 CPU 服务，独立部署" | 别在 Lua 插件里塞模型推理；决策外置（L2） |
| **队列无限长** | "用户等待几十秒最后超时，资源白白消耗" | C 端对话宁可直接 429，也别无界排队 |
| **路由规则混乱** | "model 命名不统一，监控对账一团糟" | AI Model 实体正好用来收口命名；但要注意 AI Proxy Advanced 与 AI Model 两套并存期的迁移 |
| **CEL 静默回落** | —— | 表达式求值失败不报错，静默用静态 `config` 兜底。**限额类策略要监控实际生效值**，否则你以为按主体限流了，实际是全局静态值 |
| **许可成本** | —— | AI 类插件大量标注 **AI License Required**，与普通插件的许可边界不同，评估总成本时别漏 |
| **第三方插件信任** | —— | Hub 有 Third Party / Premium Partner / Trusted Content 分级，但**第三方插件仍然在数据面进程里**，权限边界要靠自己收敛 |
| **V1 → V2 迁移** | —— | AI Proxy / AI Proxy Advanced 在 2.x 里被 AI Model 实体取代，新做的东西别再往 V1 模型上堆 |
| **Router 自身被攻击** | "攻击者构造特殊任务诱导 Router 错误路由到防护弱的模型" | 路由决策服务必须和护栏一样受保护，否则它就是横向攻击入口 |

---

## 六、结论：Kong 的插件与生态，应该怎么长

把两篇原文的短中长期主线，和 Kong 的四层结构对齐：

| 阶段 | 原文主线 | 对应 Kong 的动作 |
|:--|:--|:--|
| **短期** | 可审计的规则 + 轻量语义分类路由，配齐降级熔断 | 用 **AI Model 实体 + CEL 表达式** 把规则路由做成配置；用 **request-callout** 预留决策外接点；先把 token 限流、语义缓存、护栏三件套配齐 |
| **中期** | 接入全链路 Trace，构建**动态模型画像**，用离线评估持续优化 | 补齐**模型画像与决策埋点**（这是 Kong 生态目前最明显的空白）；第三方插件生态承接画像与评估工具 |
| **长期** | 强化学习自适应路由，Router 本身成为可优化的智能组件 | 让**决策层（L2）成为可插拔生态位**——Router 可以是 Kong 官方能力、可以是第三方服务、也可以是企业自研，而网关只负责执行与审计 |

一句话总结：

> **Kong 不需要把 Router 做成自己的插件，而应该把 Router 做成自己生态里的一个"一等插槽"。**
>
> 原生层（L1）守住 token、护栏、缓存、成本这些必须贴着流处理的能力；决策层（L2）用 request-callout 与 CEL 把路由决策外部化并可配置化；生态层（L3）让厂商去卷 AI 安全与计量商业化；平台层（L4）用实体模型与声明式工具链，让这四层都能被 Agent 直接操作。
>
> 两篇文章反复强调的那个核心目标——"在安全约束下，让每一段 Agent 子任务，以最低成本、满足 SLA 的方式匹配刚好够用的模型能力"——对 Kong 而言不是要自己去实现一个最优路由器，而是**把"匹配"这件事变成一个任何人都能写、任何人都能接的标准接口**。这才是 API 网关的老本行：定义边界，让生态在边界里生长。

---

## 参考

- Kong Plugin Hub（143 个插件全量清单）：`developer.konghq.com/plugins`
- Kong AI Gateway 总览与 AI Policies：`developer.konghq.com/ai-gateway/`
- AI Gateway 2.x 实体模型与 V1/V2 映射：`developer.konghq.com/ai-gateway/ai-gateway-v2-concepts/`
- CEL 动态策略配置（含表达式失败回落静态值的说明）：`developer.konghq.com/ai-gateway/configure-dynamic-plugin-config-with-cel/`
- Kong Gateway 版本支持策略与 changelog：`developer.konghq.com/gateway/version-support-policy/`、`developer.konghq.com/gateway/changelog/`
- 本文两篇中文原文：①《LLM 服务网关：负载均衡、多模型路由、限流熔断与架构分层》②《Agent Harness 治理层：模型路由与调度的技术体系、挑战与发展主线》
