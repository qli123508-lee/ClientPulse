# -*- coding: utf-8 -*-
"""回测 v2：把预测窗口从 90 天拆成 30/60/90，看信号到底能提前多久。

假设：项目一测出的差异，是贴着流失日期量的（"最后 30 天"）。
      如果信号只在临近流失时才出现，那么窗口越短、区分度应该越强。
      这个假设如果成立，说明这些信号是"短期症状"，不是"长期前兆"——
      产品的时间轴设计就得整个改。
"""
import csv
import io
import os
import sys
from datetime import date, timedelta

HERE = os.path.dirname(os.path.abspath(__file__))
PANEL = os.path.join(os.path.dirname(HERE), "results", "voc-agent-panel.csv")


def num(v, d=0.0):
    try:
        return float(str(v).strip())
    except (ValueError, AttributeError):
        return d


def load():
    if not os.path.exists(PANEL):
        sys.exit(f"找不到 {PANEL}")
    return list(csv.DictReader(io.StringIO(open(PANEL, encoding="utf-8-sig").read())))


def signals(r):
    """返回各信号的 on/off，全部只看 T 之前的数据。"""
    t = int(num(r["近30天工单数"]))
    up = int(num(r["有升级"]))
    sat = num(r["最低满意度"], -1)
    sil = num(r["沉默天数"])
    hist = num(r["近180天活跃天数"])
    ten = num(r["存续天数"])

    A = t >= 1 and (up == 1 or (sat != -1 and sat <= 2) or t >= 2)
    B_abs = ten >= 21 and sil >= 21                       # 绝对阈值（项目一用的）
    C = int(num(r["已关闭自动续费"])) == 1
    return {"A 服务": A, "B 沉默(≥21天)": B_abs,
            "A 或 B": A or B_abs, "C 关闭续费": C}


def label(r, horizon):
    """T 之后 horizon 天内是否流失（用 流失日期 反推）。"""
    d = str(r.get("流失日期") or "").strip()
    if not d or d.upper() == "NULL":
        return 0
    T = date.fromisoformat(str(r["回测日"]))
    try:
        cd = date.fromisoformat(d[:10])
    except ValueError:
        return 0
    return 1 if T < cd <= T + timedelta(days=horizon) else 0


rows = load()
days = sorted({str(r["回测日"]) for r in rows})
print(f"数据：{len(rows)} 行 ｜ 回测日 {', '.join(days)}\n")

for horizon in (14, 21, 30, 60, 90):
    print("=" * 78)
    print(f"预测窗口 {horizon} 天")
    print("=" * 78)
    print(f"{'信号':<16}{'命中数':>7}{'命中组流失率':>13}{'未命中组流失率':>15}"
          f"{'提升':>8}{'覆盖率':>9}")
    print("-" * 78)

    agg = {}
    for day in days:
        sub = [r for r in rows if str(r["回测日"]) == day]
        for r in sub:
            r["_y"] = label(r, horizon)
        total_pos = sum(r["_y"] for r in sub)
        for r in sub:
            for name, on in signals(r).items():
                a = agg.setdefault(name, [0, 0, 0, 0])
                if on:
                    a[0] += 1
                    a[1] += r["_y"]
                else:
                    a[2] += 1
                    a[3] += r["_y"]
        base = total_pos / len(sub) if sub else 0

    for name, (n_on, hit_on, n_off, hit_off) in agg.items():
        r_on = hit_on / n_on if n_on else 0
        r_off = hit_off / n_off if n_off else 0
        lift = (r_on / r_off) if r_off else 0
        cover = (hit_on / (hit_on + hit_off)) if (hit_on + hit_off) else 0
        flag = "  ← 有效" if lift >= 1.5 and n_on >= 10 else ""
        print(f"{name:<16}{n_on:>7}{r_on*100:>12.1f}%{r_off*100:>14.1f}%"
              f"{lift:>7.2f}×{cover*100:>8.0f}%{flag}")
    print()

print("读法：")
print("  · 提升 = 命中组流失率 ÷ 未命中组流失率；1.0 表示这个信号完全没用")
print("  · 覆盖率 = 该信号抓到了多少比例的流失客户（召回）")
print("  · 如果 30 天窗口的提升明显高于 90 天 → 信号是短期症状，不是长期前兆")