# ADR-002 · 端侧技术选型：Web 前端多宿主 vs Flutter 集成

> 状态：**已决策（2026-11-20）**
> 问题原话：「为更好兼容端侧实现，是否采用 Web 前端开发方式——WangCai 可通过 WebView 承载，也可脱离 WangCai 在任何 Web 容器和浏览器承载？」
> 结论：**是。Web SPA 多宿主，且必须先立「独立 SaaS 身份」再谈承载。**
> 关联：[theater-ux-design.md](theater-ux-design.md) §1（本文替代其客户端决策行的简答）· [ADR-001](theater-infer-backend-adr.md)（算力后端）

---

## 0. 结论

1. **剧场 = Web SPA（单一构建），四宿主**：桌面浏览器（生产主战场）/ 移动 H5（红果式审片）/ WangCai WebView（桌面入口）/ 未来 OEM iframe（短剧平台后台、MCN 管理系统白标）；
2. **产品身份铁律**：剧场有自己的 URL、账号体系（手机/微信 OAuth 登录）、计费；**在裸浏览器里全部功能可用，不要求任何宿主 App 存在**；
3. **WangCai 承载 = 渠道，不是依赖**：rail 🎬 入口 + WebView2 面板 + 一次性 SSO code 交换；深度联动（成片发汪柴聊天）走最小化 postMessage 事件契约，P1 再做；
4. **反命题不成立**：用 Flutter 做剧场集成前端在三个核心场景上全面劣于 Web（§1 对比表）。

---

## 1. 为什么不跟 WangCai 同栈用 Flutter

| 维度 | Web SPA | Flutter 集成前端 | 判定 |
|---|---|---|---|
| **台本/台词编辑器**（核心生产场景） | 浏览器原生 textarea/contenteditable，中文 IME、光标、粘贴格式、选词全是用户肌肉记忆 | Flutter IME 组合输入是公认短板，中文逐句精修体验打折 | **Web 决定胜**——剧场的第一输入界面就是重文本编辑 |
| 发版速度 | CDN 即时全量（卡片流/引导这种体验活要天级调） | 桌面壳跟版或热更基建；Web 构建二流 | **Web 决定胜** |
| 多端覆盖 | 一份构建：桌面/H5/嵌入全白送，审片 H5 天然存在 | Flutter Web 首包重、SEO 无、移动端 H5 体验二流；原生手机要另写 | **Web 决定胜** |
| 协作分发 | URL 即协作（导演发链接给制片审片，对方免安装） | 要求对方装同一 App | **Web 决定胜**（B 端多角色审阅是刚需） |
| OEM/平台嵌入 | URL/iframe + 主题参数，即可嵌入短剧平台后台（对齐渠道策略） | 无法嵌入异构系统 | **Web 决定胜** |
| 本地/原生能力 | 弱项 | 强项 | **平**——剧场零本地算力、零本地硬件需求，Flutter 强项无用武之地 |
| 团队既有技能 | 需 Web 栈（产品团队本就要建） | Flutter 熟练 | Flutter 微胜，但剧场是新产品线，Web 是必建能力 |
| 与 WangCai 设计一致性 | 对齐设计 token 即可 | 同栈天然一致 | Flutter 微胜，非决定项 |

**一句话**：剧场是零本地算力的云产品，Flutter 的原生优势全部落空，而它的两个命门场景（中文台本编辑、链接协作审片）恰是 Web 的主场。

---

## 2. 多宿主架构

```
Theater Web SPA（一套构建，CDN + hash 资源 + no-cache index）
 ├─ 宿主① 桌面浏览器            生产主战场（八阶段工作台）
 ├─ 宿主② 手机 H5（微信内/浏览器） 红果式滑动审片、批复、通知
 ├─ 宿主③ WangCai WebView2      桌面入口（rail 🎬）+ SSO + 主题跟随 + 发聊天
 └─ 宿主④ OEM iframe（P2）      短剧平台后台/MCN 系统白标
公共底座：双通道登录（自有 OAuth ｜ 宿主 code 交换）· feature detection ·
        postMessage 桥（可选，永不硬依赖）· 响应式断点 · 触屏手势
```

## 3. 承载契约（WangCai ↔ 剧场，v1 最小集）

| # | 项 | 规格 |
|---|---|---|
| 1 | 入口 | rail「🎬 剧场」→ 全屏 WebView 面板（**WebView2**，WangCai 系 Windows 桌面，Chromium 内核成熟） |
| 2 | 唤起 | `https://<theater>/?embed=wangcai&code=<一次性>`；code 由 WangCai 后端向剧场后端申领（服务端签名），TTL 60s、单次、绑定汪柴账号 |
| 3 | SSO | Web 端以 code 换 session（JWT/cookie）；**未登录汪柴也能打开 → 落到剧场自有登录**（承载态≠强制绑定态） |
| 4 | postMessage 事件（v1 只实现三条） | `theater:ready{version}` · `theater:export{assetId,url,title}`（宿主下载到本地并走 `publishGeneratedAssetToChat` 纪律发聊天——**P1**）· `host:theme{dark/light}`；协议版本号管理，宿主不认识的 event 忽略 |
| 5 | 会话卫生 | WebView 用隔离 user-data 目录；index.html no-cache；WangCai 登出→尽力吊销剧场会话（短 TTL 兜底） |
| 6 | 降级 | WebView 组件异常 → 「在浏览器中打开」按钮直达 URL，功能降级不阻塞 |

## 4. 可移植性红线（保证「脱离任何容器」成立）

1. **宿主零依赖**：检测 `window.__THEATER_HOST__` / postMessage 可用性只做体验增强（主题/发聊天），任何功能路径不得要求桥存在——裸浏览器过全量回归；
2. **桥协议统一 postMessage**，不做宿主注入式 JS bridge（WebView2 虽支持注入，禁用之，保 OEM/H5 同构）；
3. 审片上滑/下滑手势纯浏览器事件实现（Pointer Events），不依赖宿主；
4. 下载 = 标准浏览器下载（WebView2 默认支持，无需定制）；上传 = 标准 file input + 对象存储直传。

## 5. 技术栈建议（轻决策，随实现复审）

React + Vite（营销/SEO 页可上 Next）；TanStack Query（任务轮询/SSE 状态）；轻量原子状态（zustand）；Tailwind + 设计 token（对齐 WangCai 视觉）；故事板拖拽 dnd-kit；时间线自研轻量三轨（视频/音频/字幕，只做「AI 产物的组装」不做通用剪辑）；播放器原生 `<video>`（mp4 竖屏，不引重型播放器）；错误监控 Sentry + feature flags（体验活天级调参的基建前提）。

## 6. 分期

| 阶段 | 端侧动作 |
|---|---|
| **P0** | Web SPA 全功能（桌面响应式 + H5 审片手势）+ 自有登录；**WangCai 侧同步**：rail 入口 + WebView2 面板 + code 申领（~3–5 天量级）+ 「浏览器打开」降级 |
| **P1** | postMessage v1 补齐：`theater:export`→发汪柴聊天、`host:theme`；嵌入态账号绑定引导；PWA（离线壳可选） |
| **P2** | OEM iframe 契约（签名 + 白标主题 + 免登）——对齐平台合作渠道（v2.0 §1.5） |

## 7. 风险与对冲

| 风险 | 对冲 |
|---|---|
| `webview_windows`（社区包）成熟度 | 内核是 WebView2（微软维护）问题有限；备选 flutter_inappwebview 桌面线；最坏降级 = 系统浏览器直达（已入契约 §3.6） |
| 双账号体系割裂 | 承载态 code 换 session 统一身份；未绑定给「绑定账号」引导，不强制造依赖 |
| 会话漂移（宿主登出/权限变更） | 短 TTL + 吊销尽力而为 + 敏感操作二次确认 |
| 故事板网格/多视频预览 Web 性能 | 虚拟列表 + 缩略图先行、点开才载高清 + 预加载策略 |
| 团队 Web 栈空缺 | 剧场是新产品线本就要建；与 WangCai 共享设计 token 而非代码 |

## 8. 决策记录

| # | 决策 | 状态 |
|---|---|---|
| D1 | 剧场前端 = Web SPA 多宿主，不与 WangCai 同栈 | 定 |
| D2 | 剧场 = 独立 SaaS 身份（自有 URL/登录/计费），宿主承载是渠道 | 定 |
| D3 | 承载契约 v1 = deep link + 一次性 code SSO + postMessage 三事件 | 定（随 P1 复审） |
| D4 | 手机原生 App 暂缓，H5 审片验证需求后再立项 | 定（随 P2 复审） |
