# -*- coding: utf-8 -*-
"""回测失效时先问：是规则错了，还是数据本身就没什么信号？"""
import csv
import io
import os
import statistics
from collections import Counter, defaultdict

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PANEL = os.path.join(REPO, "results", "voc-agent-panel.csv")


def num(v, d=0):
    try:
        return float(str(v).strip())
    except (ValueError, AttributeError):
        return d


rows = list(csv.DictReader(io.StringIO(open(PANEL, encoding="utf-8-sig").read())))
churn = [r for r in rows if int(num(r["是否90天内流失"])) == 1]
kept = [r for r in rows if int(num(r["是否90天内流失"])) == 0]

print(f"总行数 {len(rows)} ｜ 流失 {len(churn)} ｜ 留存 {len(kept)}\n")

for col in ["近30天工单数", "沉默天数", "近180天活跃天数", "存续天数"]:
    a = [num(r[col]) for r in churn]
    b = [num(r[col]) for r in kept]
    print(f"{col:<12} 流失组 均值 {statistics.mean(a):>7.1f} 中位 {statistics.median(a):>6.1f}"
          f" ｜ 留存组 均值 {statistics.mean(b):>7.1f} 中位 {statistics.median(b):>6.1f}")

print("\n工单数分布")
print("  流失组", dict(Counter(int(num(r['近30天工单数'])) for r in churn)))
print("  留存组", dict(Counter(int(num(r['近30天工单数'])) for r in kept)))

print("\n沉默天数分箱")
bins = [(0, 7), (7, 21), (21, 45), (45, 999)]
for lo, hi in bins:
    a = sum(1 for r in churn if lo <= num(r["沉默天数"]) < hi)
    b = sum(1 for r in kept if lo <= num(r["沉默天数"]) < hi)
    print(f"  {lo:>2}-{hi if hi < 999 else '+':<3} 天: 流失 {a:>2}/{len(churn)} "
          f"({a/len(churn)*100:>4.1f}%) ｜ 留存 {b:>3}/{len(kept)} ({b/len(kept)*100:>4.1f}%)")

print("\n各桶命中率")
def flags(r):
    t = int(num(r["近30天工单数"]))
    up = int(num(r["有升级"]))
    sat = num(r["最低满意度"], -1)
    sil = num(r["沉默天数"])
    hist = num(r["近180天活跃天数"])
    ten = num(r["存续天数"])
    A = t >= 1 and (up == 1 or (sat != -1 and sat <= 2) or t >= 2)
    base = 180.0 / hist if hist > 0 else None
    B = (ten >= 21) and (sil >= max(21, 2 * base) if base else sil >= 21)
    C = int(num(r["已关闭自动续费"])) == 1
    return A, B, C

stats = defaultdict(lambda: [0, 0])
for grp, arr in [("流失", churn), ("留存", kept)]:
    for r in arr:
        A, B, C = flags(r)
        for name, val in [("A", A), ("B", B), ("C", C)]:
            stats[(name, grp)][0] += int(val)
            stats[(name, grp)][1] += 1

print(f"  {'桶':<4}{'流失组命中':>12}{'留存组命中':>12}   差值")
for name in ["A", "B", "C"]:
    ch, n1 = stats[(name, "流失")]
    kh, n2 = stats[(name, "留存")]
    print(f"  {name:<4}{ch:>4}/{n1:<7}{kh:>4}/{n2:<7}   "
          f"{(ch/n1 - kh/n2)*100:>+6.1f} 个百分点")

print("\n结论提示")
print("  如果 A/B/C 的差值都在 ±5 个百分点内 → 信号与流失基本无关，规则再调也没用")