# ADR-003 · 智能体平台：三层 Agent · 人格 · 技能 · DSH 嵌入决策

> 状态：**已决策（2026-11-20）**
> 背景：剧场业务流（剧本解析/扩写/分镜/抱怨翻译/运营辅助）大量需要 LLM+Agent 辅助；要求支持①智能体助手能力嵌入 ②人格定义 ③技能建立与积累。
> 问题原话：「Agent 能力是否可以直接使用已部署的 DeepSeek Harness（DSH）去嵌入实现？」
> 前提（承前）：剧场 = 全新独立项目，全云端，WangCai 仅为接入渠道（[ADR-002](theater-client-web-adr.md)）；算力后端已决（[ADR-001](theater-infer-backend-adr.md)）。
> 关联：[theater-ux-design.md](theater-ux-design.md) §3.1（AI 制片组——本文把该隐喻落成工程事实）

---

## 0. 结论

1. **剧场自建服务端 Agent 平台，作为多租户核心**。判据：agent loop 本身不是护城河（成熟库几百行），**工具面（theater API 的 MCP 化）+ 人格 + 技能 + 治理才是**——这四样必须自家持有；
2. **DSH 三层嵌入判定**：

| 用法 | 判定 | 说明 |
|---|---|---|
| ① LLM 模型通道 | **✓ 立即采用** | 剧场模型网关的 LLM 主力走 DSH 已验证的 DeepSeek 通道；复用「通道与调参经验」，不复用循环代码 |
| ② 直接当 SaaS 核心 runtime | **✗（当前形态）** | DSH 是单用户桌面 harness，其四支柱恰为多租户服务端反模式（§5.2）；但**架构语义全盘采纳为自建 blueprint**（§5.3） |
| ③ 当外部智能体客户端 | **✓ 推荐，第一天做** | 剧场把工具面以 **theater-mcp** 暴露，DSH（已支持 MCP 类工具面）作为「制片主任的外挂操作台」接入；同时是 P3 外部智能体生态的首个验证（业界先例：可灵向外部 Agent 开放 MCP/CLI 调度出片） |

3. **平台纪律（凌驾于一切 agent 能力之上）**：**workflow-first，agent-assisted**——八阶段流水线是确定性 DAG 骨架，agent 只承担语言与判断（解析/改写/翻译/推荐），**昂贵动作（生成视频/批量任务/删除资产）必须过必答门**，agent 无权自主点火；
4. **成本哲学一句话**：LLM 是全链路最便宜的一层，视频是最贵的一层——**让便宜层做厚**（一切思考、翻译、调参、重试决策交给 LLM），保护昂贵层（少拍废片）。

---

## 1. 三层智能体

| 层 | 谁 | 运行位置 | 自由度 |
|---|---|---|---|
| **L1 剧组流水线智能体** | 编剧/选角导演/美术指导/分镜师/音乐监制/摄制组/制片主任（七位，内置 persona 包） | 编排器 DAG 内的 LLM 步骤 | 最低：单步函数式调用（输入→结构化输出→机检），无循环、无自选工具 |
| **L2 对话副驾驶（Copilot）** | 用户唯一可见的「制片组助手」，创作驾驶对话流的驱动者 | 服务端 agent runtime（loop + tool-use） | 中：可读写剧场 API（经工具白名单），昂贵动作走必答门 |
| **L3 自定义助手** | 用户/工作室自建的具名助手（人格+技能绑定），团队内共享 | 同 L2 runtime，带租户配置 | 受 persona 行为策略约束；P3 起可上架市场 |

**为什么 L1 不给自由**：生产管线的可靠性靠 DAG 确定性（断点续跑/成本核算/审计都挂在上面）；把「编剧」做成自由 agent 等于把生产事故率外包给模型。L1 的「拟人」是 persona 渲染层的事，不是 runtime 形态的事。

---

## 2. 人格定义系统（Persona）

Persona = 可版本化的声明式包：

```jsonc
persona {
  "id": "p_screenwriter_suspense", "name": "阿编（悬疑向编剧）",
  "identity": "十二年悬疑短剧编剧，写过 3 部破亿播放漫剧",   // 拟人层（文案）
  "tone": "直接、苛刻、先说问题", "forbidden": ["不承诺播放量", "不改台词本已锁定内容"],
  "style_prefs": { "beat": "三幕压两幕", "vocabulary_blacklist": ["卧槽式惊叹"] },
  "system_prompt_ref": "versions/...",
  "behavior_policy": {                      // 行为层（治理，非文案）
    "tool_whitelist": ["script.*", "shotlist.read", "shotlist.write", "skill.suggest"],
    "expensive_gates": "inherit",           // 昂贵动作一律继承必答门，persona 不可豁免
    "max_cost_per_run": "¥0.5"
  },
  "memory_scopes": ["series:lore", "studio:prefs", "user:notes"],
  "version": 3, "status": "published"
}
```

- 七位剧组组员 = 内置 persona 包（ux-design §3.1 的隐喻在此实体化）；
- 用户可新建 persona（「悬疑向编剧阿编」「毒舌审片监制」），**persona × skill 组合**构成 L3 自定义助手；
- persona 变更即新版本，AgentRun 记录 persona 快照（可审计「当时是谁在干活」）。

---

## 3. 技能系统（建立与积累）

**Skill = 声明式包，数据不是代码**（与 ComfyUI workflow 同纪律：永不执行任意上传内容）：

```jsonc
skill {
  "id": "sk_shotlist_suspense_v2", "name": "悬疑镜头表节拍器",
  "trigger_desc": "当场次 mood 含[悬疑]且要求分镜时",
  "template_ref": "prompt 模板（通道化：scene/motion/camera）",
  "tool_chain": ["llm.complete", "shotlist.validate"],
  "validators": ["shotlist schema", "时长合计∈[0.9,1.1]×集时长", "出场角色引用完整"],
  "examples": [ /* 输入→已批准输出 对 */ ],
  "stats": { "adoption_rate": 0.71, "runs": 1240 }
}
```

**积累三通道**（用户越用，系统越懂）：

| 通道 | 机制 | 沉淀物 |
|---|---|---|
| ① 模板资产化 | 每次扩写/解析被用户「采用」或「改后采用」，diff 自动进技能候选池（改前/改后/场景标签三元组） | 技能候选 + few-shot 案例库（按工作室/系列隔离） |
| ② 采纳反馈学习 | 必答卡的通过率/改稿距离统计 → 偏好画像（景别偏好、节奏快慢、词汇黑名单、配色倾向） | PreferenceProfile，注入所有 persona 的 prompt 组装 |
| ③ 宏沉淀 | 检测到重复的手工操作序列（如「每场转场后插空镜+改冷色调」≥3 次）→ 主动提议「存为一键配方」 | Studio 级技能（Recipe），时间线/批量动作复用 |

**生命周期**：候选（私有）→ 发布（工作室共享，需管理员）→ 平台市场（P3，分成，对齐 mode-plan §1.5 模板市场）。
**质量治理**：每技能挂固定评测集 + 在线采纳率，采纳率跌破阈值自动降权/下架——技能库不靠人工策展，靠数据新陈代谢。

---

## 4. 运行时与治理（AgentOps）

| 件 | 设计 |
|---|---|
| LLM 网关 | 多供应商路由（DeepSeek 主力，§0-②）+ 缓存 + 租户配额 + BYOK 兼容 |
| **工具注册表（theater-mcp）** | 剧场全部业务 API 的工具化暴露（MCP 形态）：`project.* series.* episode.* scene.* shotlist.* shot.regenerate take.pick asset.read timeline.* cost.query script.breakdown skill.suggest`……权限矩阵与剧场 RBAC 挂钩（编剧角色改不了预算）；**这既是 L2 runtime 的工具面，也是 DSH/外部智能体的接入面——同一套资产** |
| 记忆分层 | 会话上下文 / 系列 Lore / 工作室偏好画像 / 技能案例库——按租户硬隔离，用户输入按数据处理（防 prompt 注入） |
| 护栏 | 三层上限（单 run turn 数 / token 预算 / 现金预算）+ 循环检测 + 昂贵动作门（继承必答点地图，persona 不可豁免）+ prompt/产出双审（复用内容安全流水线） |
| 观测与计费 | **日志即真相（服务端形态）**：AgentRun 事件流 append-only 表（SQLite 只做索引）+ trace 视图；计费 meter 新增 `llm_token`，成本穿透到镜头/技能/persona |
| 评测 | 固定评测集（剧本解析结构正确率/分镜质量盲评/扩写采纳率）随模型版本回归；**北极星 = 采纳率**（agent 产出被用户直接采用的比例） |

---

## 5. DSH 嵌入评估（本次决策）

### 5.1 DSH 现状（事实）
单用户桌面智能体 harness（源码 `E:\deepseek-harness-src`，本环境不可达源码，以下据其对外语义）：`~/.dsh` 单一数据家、JSONL 事件日志为会话唯一真相（SQLite 仅作索引）、`SessionHeader.cwd` 绑定工作区、composer 接管式审批、项目级技能目录（`.dsh/skills`）、上下文压缩检查点、轨迹视图、Cordis/Node 插件体系、已部署可用。

### 5.2 为什么不能「直接嵌入」当多租户核心
其四大支柱在服务端逐条反模式：单一数据家 ≠ 租户隔离；本地 JSONL 真相源 ≠ 集中账本与水平扩展；cwd 绑定 ≠ 项目树寻址；桌面 composer 审批 ≠ 服务端审批流+计费门。补齐这些等于重写——不叫嵌入，叫移植。
**安全红线**：DSH 自带的 shell/文件/代码执行类工具在服务端多租户场景**必须整体禁用**，工具面只允许 theater-mcp 白名单。

### 5.3 采纳什么
- **架构语义 blueprint 全盘采纳**（它的形态是被验证过的智能体产品骨架）：日志即真相→append-only 事件表；session-query→查询服务；ApprovalPanel→必答门审批；`.dsh/skills`→技能注册表（声明式）；compaction checkpoint→长会话压缩；trajectory→观测 trace；
- **DSH 作为首个外部智能体客户端接入**（theater-mcp 的第一个 consumer）：制片主任/重度用户在自己的 DSH 里用自然语言驱动剧场（查进度、批量重拍、成本问询）；这同时验证 P3「外部智能体生态」的开放性——**工具面自持，任何 harness 可插，我们不被任何 harness 绑定**。

### 5.4 复审窗口：DSH 转任 L2 runtime 的准入清单（六条，≥3 不满足即维持 ✗）
① 无头服务端入口（SDK/HTTP，去桌面/TTY 依赖）② 多会话租户隔离（跨 session 不共享数据家）③ 工具注册表可插拔（可禁自带工具、注入 theater-mcp）④ 审批钩子可挂我们的昂贵动作门 ⑤ 会话级 trace 导出（接计费与审计）⑥ 资源上限可配（turn/token/费用）。
DSH 官方若提供 headless/服务化形态，按此清单复审。

---

## 6. 数据模型增量

```sql
persona(id, tenant_id, name, spec jsonb, system_prompt_ref, version, status)
skill(id, tenant_id|null, name, trigger_desc, template_ref, validators jsonb,
      examples jsonb[], scope private|studio|market, adoption_rate, runs, status)
agent_def(id, persona_id, skill_ids[], tool_whitelist[], run_mode step|loop)
agent_run(id, tenant_id, agent_def_id, persona_snapshot jsonb, trigger,
      tokens, cost, adoption state, started_at)          -- 事件流另存 append-only event_log
preference_profile(tenant_id, series_id|null, prefs jsonb, updated_at)
billing_event.meter += 'llm_token'
```

## 7. 分期

| 阶段 | 智能体平台动作 |
|---|---|
| **P0** | LLM 网关（DeepSeek 通道）+ L1 七步结构化调用（解析/扩写/台词，含机检）+ persona 文案层；**theater-mcp 工具面随业务 API 同期定义**（不后补）；护栏三层上限 |
| **P1** | L2 Copilot 上线（loop + tool-use 于 theater-mcp）+ 审批门接入 + 采纳率统计 + 技能候选池（通道①）+ PreferenceProfile（通道②） |
| **P2** | L3 自定义 persona/skill 编辑器 + 工作室技能共享 + 宏沉淀（通道③）+ 评测 CI；DSH 作为外部客户端接入试点 |
| **P3** | 技能市场分成；开放 API 含 MCP 端点（外部智能体生态）；DSH-as-runtime 按 §5.4 复审 |

## 8. 决策记录

| # | 决策 | 状态 |
|---|---|---|
| D1 | 智能体平台自建服务端核心；工具面（theater-mcp）自持且第一天定义 | 定 |
| D2 | DSH：LLM 通道复用 ✓；核心 runtime ✗（架构语义作 blueprint）；外部客户端 ✓ 试点 | 定（§5.4 复审窗口） |
| D3 | workflow-first 纪律：agent 不自主执行昂贵动作，必答门不可被 persona 豁免 | 定 |
| D4 | 技能 = 声明式数据，永不执行任意上传；采纳率驱动新陈代谢 | 定 |
