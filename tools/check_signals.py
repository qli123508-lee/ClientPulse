# -*- coding: utf-8 -*-
"""这 11 个信号到底靠不靠谱？—— 给每个对比做区间估计和显著性检验。

样本只有 64 对，很多"看起来差一倍"的指标其实在统计上站不住。
这个脚本的作用是：在把信号写进规则之前，先知道哪些是噪音。
"""
import csv
import io
import math
import os

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DATA = os.path.join(REPO, "results")


def load(name):
    txt = open(os.path.join(DATA, name), encoding="utf-8-sig").read()
    return list(csv.DictReader(io.StringIO(txt)))


def fnum(v, d=0.0):
    try:
        return float(str(v).strip())
    except (ValueError, AttributeError):
        return d


def wilson(k, n, z=1.96):
    if n == 0:
        return 0.0, 0.0
    p = k / n
    d = 1 + z * z / n
    c = p + z * z / (2 * n)
    half = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n))
    return (c - half) / d * 100, (c + half) / d * 100


def ztest(k1, n1, k2, n2):
    if not n1 or not n2:
        return 0.0, 1.0
    p1, p2 = k1 / n1, k2 / n2
    p = (k1 + k2) / (n1 + n2)
    se = math.sqrt(p * (1 - p) * (1 / n1 + 1 / n2))
    if se == 0:
        return 0.0, 1.0
    z = (p1 - p2) / se
    pv = math.erfc(abs(z) / math.sqrt(2))
    return z, pv


def verdict(p):
    if p < 0.01:
        return "稳"
    if p < 0.05:
        return "勉强"
    if p < 0.15:
        return "存疑"
    return "噪音"


rows = []
cmp64 = {r["分组"]: r for r in load("03重复工单对比.csv")}
c, k = cmp64["流失组"], cmp64["对照组（同阶段留存）"]
N = int(fnum(c["样本总数"]))
for col in ["工单触发率%", "重复工单客户占比(>=2单)%",
            "最近订阅关闭自动续费占比%", "SLA工单升级率%"]:
    p1, p2 = fnum(c[col]), fnum(k[col])
    rows.append((col, p1, p2, N, N))

act = {r["分组"]: r for r in load("03行为活跃度.csv")}
ca = act["流失组"]
ka = next(v for kk, v in act.items() if kk != "流失组")
n53 = int(fnum(ca["样本数"]))
p1, p2 = fnum(ca["沉默超21天占比"]), fnum(ka["沉默超21天占比"])
rows.append(("沉默超21天占比", p1, p2, n53, n53))

fq = {r["分组"]: r for r in load("03功能使用频率.csv")}
cf = fq["流失组"]
kf = next(v for kk, v in fq.items() if kk != "流失组")
n43 = int(fnum(cf["可比较样本数"]))
p1, p2 = fnum(cf["整体活跃退化占比%"]), fnum(kf["整体活跃退化占比%"])
rows.append(("活跃退化占比", p1, p2, n43, n43))

print(f"{'信号':<22}{'流失组':>10}{'对照组':>10}{'差值':>8}{'z':>7}{'p':>8}  结论")
print("-" * 78)
for name, p1, p2, n1, n2 in rows:
    k1, k2 = round(p1 / 100 * n1), round(p2 / 100 * n2)
    z, pv = ztest(k1, n1, k2, n2)
    lo1, hi1 = wilson(k1, n1)
    print(f"{name:<22}{p1:>7.1f}%({k1:>2}){p2:>7.1f}%({k2:>2})"
          f"{p1-p2:>+7.1f}{z:>7.2f}{pv:>8.3f}  {verdict(pv)}")
    print(f"{'':22}流失组 95% 区间 [{lo1:.1f}%, {hi1:.1f}%]")

print("\n基准：64 个流失账户中，55% 在流失前从未提过任何工单")
print(f"人均累计工单 {fnum(c['人均累计工单数']):.2f} 单 / 平均存续 111 天"
      f" ≈ {fnum(c['人均累计工单数'])/3.7:.2f} 单每月")
print(f"平均活跃天占比 {fnum(ca['平均活跃天占比']):.2f}% → 每月约活跃 "
      f"{fnum(ca['平均活跃天占比'])/100*30:.1f} 天"
      f"，即平均使用间隔约 {30/(fnum(ca['平均活跃天占比'])/100*30):.1f} 天")