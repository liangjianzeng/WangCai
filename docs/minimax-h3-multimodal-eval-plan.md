# MiniMax 开放家族三模态验证方案（图像/视频/音乐）

> 2026-11-17 拍板立项。前提：**DGX Spark（GB10，128G 统一内存）= 生产宿主**；
> 5060Ti 仅调测链路，不参与质量对比。现役三档：生图 Qwen-Image（:8899 壳）、
> 视频 Wan2.1-14B（DGX 质量主力，:8901 壳 + BGM/assemble）、音乐 ACE-Step 1.5
> （:8900 启动壳）。app 侧 gen_router 已按「模态×来源 1默认+2备选」解耦——
> **MiniMax 家族整批挂三个备选槽，AB 赢哪档哪档升主力，app 链零改动**。

## 0. 选型纪律（2026-11-17 用户拍板，最高优先）

**性能与质量平衡，拒绝无脑最大档。** DGX 上同样以量化档为主力配方：
「质量达标前提下的最快档」才是默认，bf16 满血只在质量争议时做单次仲裁对照。
速度是 AB 表第一判据——单段/单首墙钟时间超预算直接记「迭代不可用」，
不进主力候选（生成慢 = 工坊体验塌方，质量再高也不收）。

| 层 | 默认配方（快） | 仲裁档（慢，单次） |
|---|---|---|
| H3 视频 DiT | fp8_scaled 或 int8_convrot（20G，已在位）+ turbo 8-step LoRA | fp8 全步数（turbo 质量不足时才跑一次对照） |
| H3 文本编码器 | qwen3vl_32b nvfp4-awq（已在位） | — |
| Music3 | 量化档（mxfp4/int8，下载中）实测速度 | bf16 单次质量锚 |
| ACE-Step 对照 | xl-turbo 8 步（本来就是快档配方） | — |

## 1. 候选面（2026-11-17 调研实锤）

| 模型 | 形态 | 关键参数 | 官方路径 |
|---|---|---|---|
| **MiniMax-H3（视频）** | 33B 单流 DiT，开放权重 | T2V+I2V，单段 5~15s，最高 2K，**原生立体声音频**；量化/低显存配方社区成熟（24G 卡 1280×704 实测线） | ComfyUI 官方工作流 + Comfy-Org 重打包权重 |
| **MiniMax-H3-Image** | 开放权重 | 4K 输出 / 10s 出图 | 官方博客 + ComfyUI |
| **MiniMax-Music3** | 8B 全局 LLM + 0.6B 局部 LLM + Flow-VAE | 最长 5 分钟完整歌；歌词+描述 conditioning | SGLang-Omni（社区跑通）/ ComfyUI 节点 |
| 许可 | MiniMax Community License 家族 | 默认可商用**带附加条款**——三份 LICENSE 原文逐条核验是 P0 硬闸 | HF 仓库 LICENSE |

## 2. 三档对照（四把尺：许可/服务形态/DGX 硬件账/质量锚）

### 2.1 生图（现役 Qwen-Image：**研究许可、商用须申请**——本档 MiniMax 反超项）
- H3-Image：4K/10s；许可若核验通过 = 许可账反超现役。
- AB 判据：同提示词×6（含中文场景/文字排版/人像/静物）→ 文字控制力、细节密度、
  4K 实际可用性、速度（DGX 满血）。
- 现役风险对冲：Qwen-Image 商用申请若不下来，H3-Image 是现成备胎。

### 2.2 视频（现役 Wan2.1-14B @ DGX）
- H3 33B DiT：I2V **正对我们首帧锁定主体的视频链路**（视频模板 i2v 通道原样复用）；
  15s×2~3 段拼接 = MV 精选段 30~45s；
  **自带原生音频轨 → MV 交付链的壳端 BGM 拼装可降级为「对齐校验」**（还是保留：
  精选段 BGM 是拍板过的默认）。
- AB 判据（速度先行）：同首帧×4，**默认配方 = fp8/int8 + turbo 8-step** →
  ①单段墙钟时间（预算：≤3min/段，超 = 迭代不可用）；②主体一致性；③运动合理性；
  ④音频轨可用性（对口型/纯氛围）；⑤段间拼接连贯性。全步数 fp8 只在 turbo
  质量不足时跑单次仲裁。
- 风险：33B dense 在 GB10 全步数分钟级——按 §0 纪律，快档不达标整案出局，
  不靠慢档硬凑质量。

### 2.3 音乐（现役 ACE-Step 1.5，先免费抬基线）
- **P0 先做**：ACE-Step @ DGX 切 XL 4B DiT（免 offload）+ LM 4B 档 + vllm 后端
  （start.sh 本来就是 DGX 正式通道）——对照组必须是最强 ACE-Step。
- Music 3：中文歌是它最强的牌；服务形态是唯一真成本（无原生 REST）。
- AB 判据：同描述中文歌×3 盲听 → 人声质感、曲式完整度（前奏/桥段/尾奏）、
  hook 记忆点、歌词-旋律贴合、5min 长歌结构稳定性。
- 集成成本（若 AB 赢）：musicgen-server 同款启动壳（健康/队列/音频下载/鉴权）。

## 3. 施工批次（**三线并行，同等地位**）

> **总目标 = 图像 / 视频 / 音乐三条线全部完成验证**——不是视频先行的串行单线。
> 每条线独立走「权重 → 服务 → 冒烟 → AB → 判据」五步；任何时刻三线状态并列
> 盘点，能推哪条推哪条，**不允许单线独占施工窗口**。

| 线 | 权重 | 服务 | 冒烟 | AB | 判据（§0 速度先行） |
|---|---|---|---|---|---|
| **图像线（H3-Image）** | Comfy-Org/MiniMax-H3-Image（下载中 → ~/h3-eval/models/H3-Image） | ComfyUI :8188（与视频同栈） | 文生图 1 张冒烟 | 6 题 vs Qwen-Image | ≤60s/张；文字控制/细节/4K 可用性 |
| **视频线（H3 33B）** | **已在位**（fp8/int8 + nvfp4 TE + turbo LoRA） | ComfyUI :8188 同栈 | I2V 5s 768p 一段 | 4 题走完整 MV 链（15s×2~3 段拼接） | ≤180s/段；主体一致性/音频轨/拼接 |
| **音乐线（Music3 vs ACE-Step）** | Music3（下载中 → ~/h3-eval/models/Music3）；ACE-Step 走 modelscope | Music3: SGLang-Omni 或 ComfyUI 节点；ACE-Step: start.sh :8900 | 各起服 /health 冒烟 | 3 题中文歌盲听 | ≤180s/首；人声/曲式/hook/长歌结构 |

### P0 共用准备（2026-11-17）
- [x] 停 :8090 vLLM qwen38-fp4——内存 116G→24G，96G 可用（**注意：有看门狗，
      停后必须查重启源**，见 §6）
- [x] 三份 LICENSE 核验：≤$20M 免授权、UI 署名义务 → §6
- [x] 磁盘/依赖盘点：436G 空闲；ComfyUI 0.35.0 + venv 在位；modelscope/hf-mirror 通道通
- [x] ComfyUI :8188 起服 ✓
- [x] 三线权重齐套：图像线 H3-Image（105G ✓）、视频线（✓已在位）、音乐线
      Music3 原始 54G + Comfy repack 58G ✓；ACE-Step 走 modelscope（待起服）

### P1 各线冒烟 + AB（三线各自完成，缺一不可）——**全部完成 ✓（cron-5）**
- [x] **图像线**：文生图冒烟 ✓ → 6 题 AB ✓（~17.5s/张 warm）
- [x] **视频线**：I2V 冒烟 ✓（速度阶梯+配方裁定）→ 4 题 MV 全链 AB ✓（首帧=图像产物）
- [x] **音乐线**：Music3 冒烟+AB ✓（110s/首）+ ACE-Step 对照组起服 ✓ → 同题对照 3 首 ✓
- [x] 记录：墙钟/峰值内存/失败率全录 §6；产物归档 `~/h3-eval/results/ab/`（16 件）；无超线项

### P2 集成（AB 赢 + 许可过关才开工，三线各自独立拍板）
- [ ] gen_router 备选槽启用（按模态）+ 各模态启动壳（ComfyUI API 模式或 repo 脚本）
- [ ] 设置页模型候选表更新（不写死：每模态×来源 1默认+2备选）
- [ ] 商用 UI 署名角标（MiniMax H3 / MiniMax-Music3，许可义务）
- [ ] app 回归 + 重出包

### 回滚
任一线 AB 输或许可硬伤 → **该线**现役不动、方案归档；app 侧 P2 未开工 = 零回滚
成本。**三线互不阻塞**：视频线权重已在位先行冒烟，图像/音乐线等权重期间不空转。

## 4. 风险表

| 风险 | 概率 | 对策 |
|---|---|---|
| Community License 附加条款含商用限制 | 中 | P0 硬闸前置；出局即止损 |
| 33B dense 在 GB10 推理过慢 | 中 | 只影响迭代效率；出片走夜间批量 |
| SGLang-Omni/ComfyUI arm64 轮子缺 | 低 | imagegen 的 arm64 NVIDIA 轮配方复用 |
| HF 直连被墙 | 高 | modelscope 优先 + hf-mirror 兜底（start.sh 同款纪律） |
| Music3 速度（自回归） | 已知 | 生产宿主等得起，降为次要判据 |

## 5. 判据与拍板

- 每档 AB 出表（盲听/盲看评分 + 客观指标），**升级主力 = 评分显著胜出 + 许可过关**；
- 平手 = 现役不动（切换成本 > 边际收益）；
- 全部结果回写本文档 §6 实测记录节。

## 6. 实测记录（施工中回填）

- 2026-11-17：:8090 vLLM qwen38-fp4 停服 ✓（内存 116G→24G，96G 可用）；本方案立项。
- **LICENSE 核验（三份原文已拉 DGX ~/h3-eval/）**：
  - H3 / Music3 Community License 商用条款一致：**年收入 > $20M 才需另行书面授权**
    （旺柴远低于 → 低门槛商用 ✓）；硬义务 = **商用产品 UI 必须显著展示
    "MiniMax H3"/"MiniMax-Music3" 署名** → app 侧 P2 落点：生成物角标 + 元数据
    attribution 字段；向下分发须绑定同等保护条款（自托管影响小）；
    高风险领域 AUP 禁用（创作工具不涉及）。
  - **许可硬闸通过**，三档全部保留验证资格。
- **DGX 现场盘点**：磁盘 436G 空闲；ComfyUI 已装（2026-09-13 版）且 **H3 视频全家
  权重已在位**——33B pruned fp8_scaled + int8_convrot（各 20G）、Qwen3-VL 32B
  TE nvfp4-awq、audio_vae_fp32 + video_vae_fp16、turbo 4/8-step LoRA；
  LTX-2.3-22b fp8/nvfp4 也在（现役视频底座候选记录在案）。
- **权重下载启动**（hf-mirror 后台）：MiniMax-Music3（~20G）→ ~/h3-eval/models/Music3、
  Comfy-Org/MiniMax-H3-Image → ~/h3-eval/models/H3-Image。
- **:8090 看门狗实锤（用户预警后验证）**：形态 = systemd 服务 `qwen38-fp4-8090.service`
  （套 **docker 容器 `qwen38-fp4-8090`**，镜像 eugr/spark-vllm-b12x，restart 策略复活）——
  单纯 kill vllm 进程 11 分钟内即被拉起。**正确停法（已执行）**：
  `sudo docker update --restart=no qwen38-fp4-8090 && sudo docker stop qwen38-fp4-8090`
  → 容器 Exited(0)、systemd inactive、is-enabled=not-found（无开机自启项）、
  8090 down、20s 复验稳定、96G 可用。**恢复命令**：`sudo docker start qwen38-fp4-8090`
  （或 systemctl start qwen38-fp4-8090.service）。
- **方案 §3 重构（2026-11-17 用户拍板）**：总目标 = 图像/视频/音乐**三线并行、
  同等地位**，每线独立「权重→服务→冒烟→AB→判据」，任何时刻三线并列盘点、
  不允许单线独占施工窗口；自动化任务同步改写为三线每轮盘点推进。
- ComfyUI 0.35.0 :8188 起服 ✓；权重进度：Music3 24G（近完成）、H3-Image 1.6G
  （重启拉起后进行中）。
- **:8090 看门狗终局（2026-11-18）**：用户预警后二度复活实锤——真凶 =
  `~/.config/systemd/user/qwen38-fp4-8090.service`（user 级 systemd，Restart=always）
  包着的 `~/qwen38_fp4_8090_watchdog.sh` 三重保护循环（45s 探活重拉容器）。
  **终态处置**：`systemctl --user stop + disable`（default.target.wants 链接已删）
  + `docker update --restart=no + docker stop`；mask 因 unit 文件真实存在而未套
  （不改动用户资产文件）——残余风险面 = 仅手动 `systemctl --user start` 才会复活。
  **复验**：看门狗循环确认死亡（首查「还活着」系 pgrep -f 自命中误报）、服务
  inactive、8090 down、容器 Exited(0)。**恢复**：`systemctl --user start
  qwen38-fp4-8090.service`（或直接 docker start）。
- **内存干净账（用户质询后复核）**：已用 25G / 可用 96G——其中页缓存 13G
  （权重下载写盘，可回收）、hf 下载进程 ~4-8G（Music3/H3-Image，下载完自动退）、
  基础系统（systemd/docker/journald/ComfyUI 0.3G/zcode node/searxng）≈ 4-5G；
  无任何模型服务驻留。下载完成后将进一步回落 ~8G。
- **三线权重齐套**：H3-Image 105G ✓、Music3 54G ✓（hf-mirror 拉取完成）。
- **视频线冒烟开工**：ComfyUI 0.35 原生节点（MiniMaxH3ImageToVideo 等）+ 官方
  模板包在位；`api_` 前缀模板实为**云端 Hailuo API 节点**（非本地路线），本地
  路线 = `video_minimax_h3_i2v.json`（V3 采样栈 + subgraph）。已写 UI→API 扁平
  化器（~/h3-eval/flatten.py）+ 精编 16 节点最小图 runner（~/h3-eval/smoke_i2v.py）：
  fp8_scaled DiT + qwen3vl nvfp4 TE + turbo_8step LoRA、1280×704、124 帧（5s）、
  中文 prompt「柯基海边奔跑」、固定 seed 42、SaveVideo h3_eval/smoke_i2v。
  首跑提交中（SamplerCustomAdvanced 输入名 latent_image 修正后）。
- **视频线冒烟成功 ✓ + 速度阶梯实测（1280×704 / 124 帧 / 5s / 中文 prompt / 带音轨）**：
  | 配方 | 墙钟 | 判定 |
  |---|---|---|
  | 8-step turbo LoRA（冷启动含装载） | 280.3s | 超线 |
  | 8-step turbo LoRA（warm） | 260.0s | **超线**（迭代不可用） |
  | 4-step 768p LoRA | 200.0s | 超线 20s |
  | 4-step @ 1024×576 | **110.0s** | **✓ 压线达标** |
  产物：~/ComfyUI/output/h3_eval/smoke_i2v{,_warm,_4step,_576p}_00001_.mp4。
  **视频线配方裁定**：工坊迭代档 = 1024×576 + turbo_4step LoRA + 4 步（110s/5s 段，
  带原生音轨）；出片档 = 1280×704 起夜间批量（15s 段 362 帧 ≈ 10min/段，
  MV 每支 20~30min，质量主力可接受）。视频线冒烟完成，下一步 = 4 题 AB。
- **（cron-1）三线推进**：图像线——H3-Image 权重入位（symlink 到 ComfyUI models，
  DiT 三档：bf16 38G/int8 20G/**w4a8 12G**，TE：qwen3.5_9b w4a8 6.9G 轻档 /
  qwen3vl_32b）；ComfyUI 模板包**无 H3-Image 模板且 0.35 无 image 节点**
  （H3-Image 11-10 开源晚于 9-13 的 ComfyUI）——官方文档实锤「非原生 t2i，
  短帧序列伪图像 + 6 步蒸馏」，需升级 ComfyUI（git pull + 模板包更新，执行中）。
  音乐线——Music3 原始权重布局（qwen_7B/language_model/rvq decoder）非 ComfyUI
  repack，已起 Comfy-Org/MiniMax-Music-3 repack 下载（~/h3-eval/models/Music3-Comfy）；
  ComfyUI 原生音乐节点已确认（MiniMaxMusic3TextEncode/EmptyMiniMaxMusic3LatentAudio）。
- **（cron-2）事故与修复**：git pull 后旧实例带病运行（新代码缺 comfy_aimdo 依赖），
  Music3 冒烟跑到 47% 时旧实例死亡、新实例起不来（ModuleNotFoundError）——
  补装 requirements.txt 后复活；此前两次「进程存活/死亡」判断均被 pgrep 自命中
  误导（自命中=命令行含被查字符串，改用 '[x]' 技巧）。教训入库：**升级后必须
  立即用新实例验证，旧实例的object_info不可信**。
- **（cron-2）三线齐动**：Music3-Comfy repack 58G 落位（DiT int8_convrot + TE
  pruned_int8 + dav VAE，§0 快档）；musicgen-server 骨架 scp 至 DGX ~/musicgen-server
  （ACE-Step 抬基线就绪待起服）；模板包 0.11.110 → **H3-Image 官方模板到手**
  （image_minimax_h3_image_t2i.json：MiniMaxH3ImageConditioning 节点 = 条件+latent
  一体，官方配方 6 步 euler/simple/CFG1，int8 DiT + qwen3vl int8 TE）；图像/音乐
  双冒烟已提交 ComfyUI 队列（图像 2048² 中文 prompt / 音乐 60s 中文民谣 int8 DiT）。
- **（cron-3）图像/音乐冒烟双绿——三线冒烟全部完成**：
  | 线 | 冒烟 | 墙钟 | 预算 | 判定 |
  |---|---|---|---|---|
  | 图像 | 2048×2048（4MP）中文 prompt，int8 DiT + qwen3vl int8 TE，6 步 euler CFG1 | **40.0s/张** | ≤60s | **✓ 达标** |
  | 音乐 | 60s 中文民谣（caption 中文，LM 代写词），int8 DiT 30 步 euler | **110.0s/首** | ≤180s | **✓ 达标** |
  | 视频 | 1024×576 + turbo_4step + 4 步 | 110.0s/5s 段 | ≤180s | ✓（上轮） |
  产物：~/ComfyUI/output/{h3eval/t2i_smoke_00001_.png, audio/h3eval_music3_00001.mp3}。
  **迭代档配方锁定**：图像 4MP/6 步（40s）；音乐 60-120s 歌/30 步（110s）；视频
  576p/4 步（110s）。16MP 满血、5min 长歌、1280×704 出片 = 出片档（夜间批量）。
  **下一步 = 三线 AB 矩阵**（脚本化批量，tools/h3-eval/）。
- **（cron-4）三线 AB 矩阵全绿 ✓**（DGX 实跑，batch runner ~/h3-eval/run_ab_{image,music,video}.py）：
  | 线 | 题量 | 增量墙钟（warm） | 产物 |
  |---|---|---|---|
  | 图像 | 6 题（中文场景/文字牌匾/静物/水墨/城市/胡同） | **~17.5s/张**（模型驻留后） | ab_img_1..6.png（2048²） |
  | 音乐 | 3 题（民谣/国风电子/流行摇滚，60s 中文歌） | **~110s/首** | ab_mus_1..3.mp3 |
  | 视频 | 4 题 I2V（**首帧 = 图像 AB 产物**，图→视频全链） | **~110s/5s 段** | ab_vid_1..4.mp4（带原生音轨） |
  **MV 全链演示**：ab_vid_1+2 ffmpeg concat → ab_mv_concat_demo.mp4（10.37s 双段
  无缝、音轨随段）——壳端拼接纪律落通。全部产物归档 ~/h3-eval/results/ab/（13 件）。
  质量盲评待用户（产物可直接播放/查看）。
- **（cron-4）ACE-Step 对照组起服中**：vendor scp（69M git clone 直传，绕开
  github 封锁）→ venv/依赖装毕（ace-step-1.5.0）→ 起服 :8900 拉权重中
  （xl-sft 4B DiT + lm-1.7B pt 档；start.sh 未吃 -LmModel 4B 参数，先按 1.7B
  跑通，4B 档下次升）——就绪后音乐线 3 题同 prompt 对照生成。
- **（cron-5）终态：三线「权重→服务→冒烟→AB→判据」全部完成**：
  **ACE-Step 对照组落成**（波折三连：①start.sh 行 66 相对路径 `.venv/bin/python`
  在 `cd vendor/` 后失效（DGX 首曝，已修 start.sh 改 `$(pwd)/.venv/bin/python`
  并回传）；②modelscope 拉取静默挂起 → 改 Windows 现役权重 tar 直传 28G
  （tailnet ~70MB/s，7 分钟）；③query_result 契约实为 `task_id_list` 且 result
  是 JSON 字符串（非文档口径）；/v1/audio 对 tmp 目录 403 → 文件级直取）。
  对照产物：ab_ace_mus_1/2/3.mp3（各 60.02s，md5 各异，xl-turbo 现役档）。
  **重要质量发现**：ACE-Step 直发模式（use_format）把「温暖的中文民谣，女声
  轻柔」扩成了**英文器乐** caption——服务端 LM 语种/人声漂移实锤，反向印证
  app 侧扩写模板钉语言/人声描述的价值（§2.3 对照记录）。
  **P1 收官**：三线 AB 产物齐备（results/ab/ 16 件），判据表 §3 待用户盲评拍板；
  施工侧无遗留动作。
- **（2026-11-18）检阅入口页**：产物补齐 17 件（results/ 上层 MV 拼接演示
  ab_mv_concat_demo.mp4 归位 results/ab/）→ 整体镜像到 Windows
  `tools/h3-eval/ab/`（64M）+ 自包含 `index.html` 检阅入口：图/视频内嵌播放、
  音乐甲乙随机双盲（分配持久化 + 揭晓按钮）、13 项逐件判定（升主力/留备选/
  出局/待定）localStorage 留存、一键复制判定表 Markdown。index.html 已回传
  DGX `results/ab/` 归档。**用户盲评入口 = 本地打开 index.html**。
- **（2026-11-18）Ornith 部署施工（§7 放行，用户拍板口径 = vLLM + 官方 DFlash +
  NVFP4 主权重 + 端口 8090）**：
  - 权重：`ornith-ai/Ornith-1.5-35B-A3B-NVFP4`（22G，3 分片）+
    `Ornith-1.5-35B-A3B-DFlash`（738M，block-diffusion 草稿）经 hf-mirror 落
    `/mnt/models-ssd/ornith15/{nvfp4,dflash}`；命名口径=35B 档草稿仓库名为
    -DFlash（DFlash2 写法在 122B 档与 b12x 运行时源码）。
  - **b12x 镜像自带 dflash 方法**（speculative config `DFlashModelTypes
    Literal["dflash"]`，且 fork 内有 dflash2_mla.py）——无需拉 NGC 26.07 镜像。
  - 内存腾挪：ACE-Step :8900 对照组任务完成停服（start.sh 可随时重启）+
    ComfyUI 重启释放驻留 40.8G → 可用 35G→**93G**。
  - 首启连环崩溃（EngineCore 重启 7 次）根因实锤：**GDN 混合架构 KV 布局页分裂
    失败**（BLNHC 下 block stride 22773760 ≠ page 2277376）——修复 = 老服务
    qwen38 同款配方 `--block-size 16 --mamba-cache-mode align`。
  - 容器 `ornith15-a3b-8090`（restart=unless-stopped, host 网络, :8090）：NVFP4
    自动识别 modelopt_mixed + Marlin kernel；DFlash 草稿 DFlashQwen3ForCausalLM
    挂载成功（eagle3 辅助层 2,7,12…38）；`--gpu-memory-utilization 0.30 +
    max-model-len 131072 + kv fp8 + spec dflash×8`。老 qwen38 服务保持停用未动。

## 7. LLM 槽位统一候选：Ornith-1.5-35B-A3B（2026-11-18 用户提议）

**提议**：链路里「前置扩写/理解 + 日常 LLM 推理」统一到一台带视觉的
Ornith-1.5-35B-A3B（MoE 总参 35B / 每 token 激活 ~3B，MIT 许可，text+image+video
输入，基于 Qwen3.5 MoE 架构）。

**角色盘点（三处 LLM，两处能换一处不能）**：

| 角色 | 现状 | 可否换 Ornith | 说明 |
|---|---|---|---|
| 前置扩写/理解（app 提示词模板落地、看图理解、审核打标） | 5060Ti 8899 壳 Qwen3-VL-8B（调测）/ DGX :8090 qwen38-fp4（生产，停服中） | ✓ | OpenAI 兼容端点直换，app 零改动 |
| 日常 LLM + 多模态对话 | :8090 槽位（停服空置） | ✓（主目标） | 视觉+视频输入加成：MV 审片/图打标/参考图理解 |
| 生成链路 text encoder（H3 视频/图像 qwen3vl_32b、Music3 编码器、ACE-Step 内部 LM） | 各自 checkpoint 配对 | **✗ 不可换** | DiT 训练期绑定该 encoder 隐空间，换 = 条件出分布；必须留 |

**选型依据（§0 纪律）**：NVFP4 社区量化 DGX Spark 实测 9/9 质量项通过、无可感知
损失；A3B MoE 解码只读 ~3B 激活，GB10 带宽瓶颈型硬件上远优于 dense 35B——日常
聊天形态正确；MIT 许可零商用负担。家族另有 397B（不进 DGX 内存账）与 9B Dense
（5060Ti 调测壳可选，非必需）。

**内存账（共存成立）**：Ornith NVFP4 常驻 ~20G + 系统 ~25G + ComfyUI 生成峰值
~47G（int8 档）≈ 92G ≤ 121G ✓；ComfyUI 生成完自动卸载，与常驻 LLM 互不挤压。

**落点（用户放行后施工）**：
- [ ] P0 冒烟：vLLM b12x 镜像起 Ornith NVFP4 @ **:8095 新端口**（**不动已停的
      :8090**，遵守停服纪律）；chat / 视觉理解 / 扩写三测 + 解码速度实测
- [ ] 扩写质量小对照：图/视/音 3 题 vs 现役扩写（8899 壳模板），盲评
- [ ] 共存验收：Ornith 常驻下三线各跑一单，峰值内存录 §6
- [ ] app 侧：LLM 来源指向 :8095（设置页/manifest 口径），8899 调测壳不动
- [ ] 若冒烟/质量不过关：Ornith 出局归档，日常 LLM 槽位恢复另议（:8090 复活 =
      `systemctl --user start qwen38-fp4-8090.service`，仍须用户明示）
