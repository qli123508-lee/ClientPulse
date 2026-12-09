# -*- coding: utf-8 -*-
"""选哪个"今天"做回测？

回测日 T 需要同时满足三件事：
  1. T 之后有 ≥90 天可观察窗口（否则测不了"后来流失没有"）
  2. T 时刻在册账户够多（否则队列是空的）
  3. T 之后真实流失事件够多（否则 precision 的分母撑不起来）
"""
import csv
import io
import os
from collections import Counter
from datetime import date, timedelta

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DATA = os.path.join(REPO, "results")


def load(name):
    txt = open(os.path.join(DATA, name), encoding="utf-8-sig").read()
    return list(csv.DictReader(io.StringIO(txt)))


profile = load("02流失客户画像.csv")
health = load("01.业务健康度.csv")

churn_dates = [date.fromisoformat(r["流失日期"]) for r in profile]
by_month = Counter(f"{d.year}-{d.month:02d}" for d in churn_dates)

print("流失事件按月分布（64 个账户）")
mx = max(by_month.values())
for m in sorted(by_month):
    n = by_month[m]
    print(f"  {m}  {'█' * n}{'·' * (mx - n)}  {n}")

print("\n月初付费账户数")
for r in health:
    print(f"  {r['2023年月份'][:7]}  {r['月初付费账户数']:>3} 个")

print("\n候选回测日（T+90 必须落在 2023 年内）")
accounts_at = {r["2023年月份"][5:7]: int(float(r["月初付费账户数"]))
               for r in health if float(r["月初付费账户数"] or 0) > 0}

for label, T in [("3/31", date(2023, 3, 31)),
                 ("6/30", date(2023, 6, 30)),
                 ("9/30", date(2023, 9, 30))]:
    end = T + timedelta(days=90)
    fut = [d for d in churn_dates if T < d <= end]
    # T 时刻在册：用当月月初数近似
    n = accounts_at.get(f"{T.month:02d}", 0)
    rate = len(fut) / n * 100 if n else 0
    # 有 ≥60 天历史、能算出基线间隔的账户比例（用注册日期近似）
    print(f"  {label:<6} 在册 {n:>3} 个 | 后 90 天流失 {len(fut):>2} 次 | "
          f"基准率 {rate:>4.1f}% | 窗口至 {end}")

print("\n所有 64 个账户的存续天数分布")
tenure = [int(float(r["注册至流失天数"])) for r in profile]
for lo, hi in [(0, 30), (30, 60), (60, 90), (90, 365), (365, 9999)]:
    n = sum(1 for t in tenure if lo <= t < hi)
    print(f"  {lo:>3}-{hi if hi < 9999 else '+':<4} 天: {n:>2} 个")