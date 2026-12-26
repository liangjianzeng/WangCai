"""Emit the frozen PPL comparison corpus (self-authored, public-safe).

Usage: python tools/gen_corpus.py <out.txt> [KB=60]

Purpose: a frozen text for llama-perplexity so arms (native/ovcpu/static/…) can be
compared on an identical corpus (§16.3-3). This is a COMPARISON INSTRUMENT, not a
quality benchmark - domain mix is ours on purpose (no scraped copyrighted text).
Deterministic: fixed seed + frozen sentence pools; byte-identical reruns.
v2 (2026-12-26): default 60KB. llama-perplexity gates at tokens >= 2*ctx (observed
"need at least 8192 tokens with a context of 4096"); v1 at 35KB tokenized to 7,823
and could not pass. Same seed, longer run of the same stream => v1 is a prefix of v2.
No gate number was ever taken on v1 (all early ppl rows are INVALID-marked), so the
bump is a pre-gate revision, not a mid-experiment change.
"""
import os, sys, random

VERSION = "corpus-v2-20261226"

POOLS = {
    "tech": [
        "推理引擎的调度器把稠密层交给加速卡，把派发密集的专家层留在通用核上，两条腿各自喂饱各自的带宽。",
        "编译缓存复用了上一次的图结构，这次启动只花了两秒半，而不是那令人绝望的十分钟。",
        "静态图要求所有形状在编译期已知，动态检索因此必须被拆成固定宽度的行桶才能过门。",
        "量化档位的选择是搜索出来的：主干用高比特保精度，专家用低比特换空间，误差预算逐层分配。",
        "显存与主存之间每一次整层搬运都会计入成本，调度器的价值在于让搬运次数少于计算次数。",
        "内核融合把三个逐元素算子压成一次读写，省下的不是算力而是那条永远不够宽的内存总线。",
        "长上下文的代价按 token 线性累加，缓存每多留一秒，其他进程就多等一秒。",
        "驱动版本与运行时版本的组合必须登记指纹，否则上周的好数字这周就成了悬案。",
        "火焰图显示一半时间耗在数据搬运上，优化重心于是从计算核转向了拷贝路径。",
        "回归套件每天在同一台参考机上重跑，机器指纹变了就先亮黄灯再谈数字。",
        "算子覆盖矩阵里每个空格都是排期，逐格点亮的那张表就是项目的真实进度条。",
        "投机解码把草稿与验证解耦，接受率的曲线比单步速度更能决定端到端的体感。",
    ],
    "finance": [
        "央行公告措辞从微调转向中性，债券市场的曲线当天就从平坦走成了陡峭。",
        "基金季报披露了仓位漂移，规模靠前的几只产品把仓位从中盘成长挪向了红利资产。",
        "汇率的短期波动被远期升水部分对冲，出口企业的结汇节奏因此放缓了一档。",
        "行业库存周期走到被动去库的尾段，龙头公司的毛利率环比抬升了零点八个点。",
        "大宗的贴水结构提醒交易者，现货端的紧张比期货价格更接近真实供需。",
        "理财净值化之后，回撤的体感被放大，销售端把持有期的话术从三个月改成了六个可赎回日。",
        "股权融资窗口打开的月份，定增折价率同步收窄，机构参与的门槛随之上移。",
        "保险资金的久期缺口决定了它对手里那笔长久期利率债的加仓节奏。",
    ],
    "life": [
        "早市的摊主把带泥的胡萝卜码成小山，围裙口袋里总揣着一把给零头的硬币。",
        "周末的图书馆儿童区像一锅慢火粥，嗡嗡的童声里偶尔咕嘟起一阵大笑。",
        "她把阳台的三角梅修剪成拱形，剪刀在掌心磨出的茧子比花季来得更早。",
        "夜班司机的保温杯里永远是第三种茶，从二十一度喝到九度，刚好一个冬天。",
        "社区食堂的菜单贴在玻璃门后，字条下面压着的辣椒罐比招牌菜更受欢迎。",
        "父亲学会用导航之后，绕路看江的任务就变成了每周固定的三十分钟顺路。",
        "旧书摊老板按斤收书按本卖，中间那道差价是他三十年练出来的眼力。",
        "菜市场的秤准不准，要看摊主敢不敢把秤举到顾客眼前。",
    ],
    "sport": [
        "下半场教练把阵型压扁，边后卫前提半个身位，对手的传中线路被掐了两条。",
        "马拉松的后半程拼的是补给的纪律，补给站之间那两千米的失速才是真正的分水岭。",
        "篮球的挡拆教学从脚步开始，手递手的默契是练出来的不是喊出来的。",
        "泳池的水线在下午四点起了风浪，教练让队员改练闭气转身的节奏感。",
        "乒乓球的旋转博弈藏在触球瞬间，慢镜头下手腕的抖动只有两厘米。",
        "越野赛的装备清单上，袜子和鞋垫的优先级排在背包前面，这是用水泡换的教训。",
        "冬训的课表把有氧底子铺满六周，开春的成绩单才有得写。",
    ],
    "news": [
        "气象台把预警从黄色升到橙色，城管部门的排水作业在雨带抵达前完成了第三轮巡检。",
        "地铁新线开通首周，早高峰的换乘通道用了十二分钟走完过去二十分钟的路。",
        "教育部门的征求意见稿把课间时长写进了督导清单，附页里还配了场地改造的示意图。",
        "文物修复团队的年报列出一千二百件器物的病害图谱，缺口的修复师名额仍然挂着。",
        "医保谈判的入场名单公布，创新药的定价逻辑从成本加成转向了疗效价值的对账。",
        "高新区的算力券申领通道单日破千，窗口备注写着请附合同与开机率证明。",
        "铁路部门在节假日加开了夜间动卧，候补队列的兑现率回到了九成。",
    ],
}

def main():
    out = sys.argv[1]
    target_kb = int(sys.argv[2]) if len(sys.argv) > 2 else 60
    rng = random.Random(20261226)
    blocks = []
    title = f"参照侧比较语料 {VERSION}（自撰冻结文本，仅作 PPL 比较量具）\n"
    total = len(title.encode("utf-8"))
    while total < target_kb * 1024:
        dom = rng.choice(list(POOLS))
        para = "".join(rng.sample(POOLS[dom], k=min(6, len(POOLS[dom]))))
        blocks.append(para)
        total += len(para.encode("utf-8")) + 2
    os.makedirs(os.path.dirname(out), exist_ok=True)
    with open(out, "w", encoding="utf-8", newline="\n") as f:
        f.write(title + "\n" + "\n\n".join(blocks) + "\n")
    print(out, total)

if __name__ == "__main__":
    main()
