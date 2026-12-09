# -*- coding: utf-8 -*-
"""排除"数据本身没有模式"的可能：先用最基本的先验看流失率差异。"""
import csv
import io
import os
from collections import defaultdict
from datetime import date, timedelta

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PANEL = os.path.join(REPO, "results", "voc-agent-panel.csv")
rows = list(csv.DictReader(io.StringIO(open(PANEL, encoding="utf-8-sig").read())))


def num(v, d=0.0):
    try:
        return float(str(v).strip())
    except (ValueError, AttributeError):
        return d


def lab(r, h=90):
    d = str(r.get("流失日期") or "").strip()
    if not d or d.upper() == "NULL":
        return 0
    T = date.fromisoformat(str(r["回测日"])[:10])
    try:
        cd = date.fromisoformat(d[:10])
    except ValueError:
        return 0
    return 1 if T < cd <= T + timedelta(days=h) else 0


def line(grp, label):
    if not grp:
        return f"  {label:<16} ——"
    hit = sum(lab(r) for r in grp)
    return (f"  {label:<16} {len(grp):>3} 个 → 流失 {hit:>2} "
            f"({hit/len(grp)*100:>4.1f}%)")


for col in ["存续阶段", "套餐", "是否付费客户", "行业"]:
    print(f"--- {col} ---")
    g = defaultdict(list)
    for r in rows:
        g[r[col]].append(r)
    for k, v in sorted(g.items(), key=lambda x: -len(x[1])):
        if len(v) >= 5:
            print(line(v, str(k)))
    print()

print("--- 按存续天数分箱 ---")
for lo, hi in [(0, 30), (30, 60), (60, 90), (90, 180), (180, 999)]:
    v = [r for r in rows if lo <= num(r["存续天数"]) < hi]
    if v:
        print(line(v, f"{lo}-{hi if hi < 999 else '+'} 天"))

print()
print(line(rows, "总计"))