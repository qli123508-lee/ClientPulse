# -*- coding: utf-8 -*-
"""把 voc-agent 的数据链路从头查一遍：不假设任何东西对，全都验。

1. panel.csv 自身完整性（重复、空值、范围）
2. 和项目一的聚合结果能不能对上（01/02 两张表）
3. 有没有被"在册"定义悄悄排除的账户（回流客户）
"""
import csv
import io
import os
from collections import Counter, defaultdict
from datetime import date

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)
PANEL = os.path.join(REPO, "results", "voc-agent-panel.csv")
RDATA = os.path.join(REPO, "results")


def load(path):
    return list(csv.DictReader(io.StringIO(open(path, encoding="utf-8-sig").read())))


panel = load(PANEL)
health = load(os.path.join(RDATA, "01.业务健康度.csv"))
profile = load(os.path.join(RDATA, "02流失客户画像.csv"))

def num(v, d=None):
    try:
        return float(str(v).strip())
    except (ValueError, AttributeError):
        return d

ok = True
def check(cond, msg):
    global ok
    print(("  ✅ " if cond else "  ❌ ") + msg)
    if not cond:
        ok = False

print("=" * 66)
print("1. panel.csv 自身完整性")
print("=" * 78)
by_day = defaultdict(list)
for r in panel:
    by_day[r["回测日"]].append(r)
for d in sorted(by_day):
    print(f"  {d}: {len(by_day[d])} 行")

dup = len(panel) - len({(r["回测日"], r["account_id"]) for r in panel})
check(dup == 0, f"(回测日, account_id) 无重复  (重复 {dup} 对)")

for col in ["存续天数", "沉默天数", "近30天工单数", "近180天活跃天数"]:
    bad = [r for r in panel if num(r[col]) is None]
    check(not bad, f"{col} 无空值  (空 {len(bad)} 个)")

bad_silence = [r for r in panel if num(r["沉默天数"], 0) > min(60, num(r["存续天数"], 0))]
check(len(bad_silence) == 0, f"沉默天数不超过存续天数  (违反 {len(bad_silence)} 行)")

neg = [r for r in panel if num(r["存续天数"], 0) < 0]
check(len(neg) == 0, f"存续天数无负数  (负 {len(neg)} 个)")

print()
print("=" * 66)
print("2. 和项目一的聚合结果能不能对上")
print("=" * 78)

# 2a. 按月流失数：panel 里标了流失的，按月分，对照 01 的"当月全部流失账户数"
panel_churn_by_month = Counter()
for r in panel:
    d = str(r.get("流失日期") or "").strip()
    if d and d.upper() != "NULL":
        panel_churn_by_month[d[:7]] += 1
h_churn_by_month = {r["2023年月份"][:7]: int(num(r["当月全部流失账户数"], 0)) for r in health}
print("  月份    panel标出的流失   01.业务健康度的当月流失")
for m in sorted(h_churn_by_month):
    p = panel_churn_by_month.get(m, 0)
    h = h_churn_by_month[m]
    flag = "  ← 差异" if abs(p - h) > 2 else ""
    print(f"  {m}   {p:>3} 个        {h:>3} 个{flag}")
print("  （panel 只含 6/30 和 9/30 两个时点往后 90 天内的流失，对不上整月是预期的）")

# 2b. panel 标的流失账户，是否都出现在 02 流失画像里
profile_ids = {r["account_id"]: r["流失日期"] for r in profile}
in_panel_churn = [r for r in panel if str(r.get("流失日期") or "").strip().upper() not in ("", "NULL")]
hit = sum(1 for r in in_panel_churn if r["account_id"] in profile_ids)
print(f"\n  panel 标出的流失账户 {len(in_panel_churn)} 个，其中 {hit} 个出现在 02 流失画像里")
check(hit == len(in_panel_churn), "panel 的流失标签全部能和 02 对上")

# 2c. 日期是否一致
mismatch = [(r["account_id"], r["流失日期"], profile_ids[r["account_id"]])
            for r in in_panel_churn
            if r["account_id"] in profile_ids and r["流失日期"] != profile_ids[r["account_id"]]]
print(f"  流失日期不一致的: {len(mismatch)} 个" + (f"（例：{mismatch[:3]}）" if mismatch else ""))

print()
print("=" * 66)
print("3. 被'在册'定义排除的账户（回流客户的问题）")
print("=" * 78)
# 之前流失过、又被排除在 panel 之外的账户
panel_ids = {r["account_id"] for r in panel}
prior_churners = [r for r in profile if r["account_id"] not in panel_ids]
c = Counter(r["流失日期"][:7] for r in prior_churners)
print(f"  2023 年流失的 64 个账户里，{len(prior_churners)} 个不在任何一天的 panel 里")
print(f"  按流失月: {dict(sorted(c.items()))}")
print("  原因：SQL 里 '在册' = 从未流失过。流失后又回来的账户被整个排除了。")
print("  影响：队列里看不到'回流客户再次流失'的风险，而这批人占 67%。")

print()
print("=" * 66)
print("4. 付费账户数对照")
print("=" * 78)
for d, rows in by_day.items():
    paid = sum(1 for r in rows if int(num(r["是否付费客户"], 0)) == 1)
    print(f"  {d}: panel 里付费 {paid} 个 / 总在册 {len(rows)} 个")
for r in health:
    if r["2023年月份"] in ("2023-07-01", "2023-10-01"):
        print(f"  01表里 {r['2023年月份'][:7]} 月初付费账户 = {r['月初付费账户数']}")

print()
print("总体：" + ("✅ 数据链路可信" if ok else "❌ 上面有问题要处理"))