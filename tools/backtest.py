# -*- coding: utf-8 -*-
"""回测：三个证据桶到底能不能把"90 天内会流失的账户"筛出来？

输入：results/voc-agent-panel.csv（由 sql/02_export_backtest_panel_v2.sql 导出）
输出：每个回测日的 覆盖率 / 命中率 / 提升倍数，以及阈值敏感性。

核心指标用 "lift"（命中率 ÷ 基准率）而不是 accuracy：
当前面板整体基准流失率为 15.3%（38/248，两个回测日分别为 13.0% 和 16.9%），
一个"什么都不报"的策略准确率就有约 85%，accuracy 区分不出规则好坏。
"""
import csv
import io
import os
import sys
from collections import defaultdict

HERE = os.path.dirname(os.path.abspath(__file__))
PANEL = os.path.join(os.path.dirname(HERE), "results", "voc-agent-panel.csv")


# ----------------------------------------------------------------- 读数据

def load_panel(path):
    if not os.path.exists(path):
        sys.exit(f"找不到 {path}\n"
                 f"先跑 sql/02_export_backtest_panel_v2.sql，把结果导出成这个文件。")
    txt = open(path, encoding="utf-8-sig").read()
    rows = list(csv.DictReader(io.StringIO(txt)))
    if not rows:
        sys.exit("panel.csv 是空的")
    if "回测日" not in rows[0]:
        sys.exit(f"列名不对，期望包含『回测日』，实际是：{list(rows[0])}")
    return rows


def num(v, default=None):
    if v is None:
        return default
    s = str(v).strip()
    if s == "" or s.upper() == "NULL":
        return default
    try:
        return float(s)
    except ValueError:
        return default


# ----------------------------------------------------------------- 规则

class Cfg:
    """所有阈值集中在这里，方便扫参数。"""
    b_mult = 2.0        # 沉默 ≥ N 倍基线间隔
    b_floor = 21        # 沉默绝对下限（天）
    a_min_tickets = 1   # A 桶最低工单数
    a_low_sat = 2       # 满意度 ≤ 这个值算差评


def buckets(r, cfg):
    """返回 (A, B, C) 三个布尔值 + 排序用的严重度。"""
    tickets = int(num(r["近30天工单数"], 0))
    upgrade = int(num(r["有升级"], 0))
    sat = num(r["最低满意度"])
    silence = int(num(r["沉默天数"], 0))
    hist = int(num(r["近180天活跃天数"], 0))
    tenure = int(num(r["存续天数"], 0))
    no_renew = int(num(r["已关闭自动续费"], 0))

    a = tickets >= cfg.a_min_tickets and (
        upgrade == 1 or (sat is not None and sat <= cfg.a_low_sat) or tickets >= 2
    )

    # 观察窗口太短的账户不判沉默：21 天是最短可信观察期
    if tenure < 21:
        b = False
        ratio = None
    elif hist > 0:
        # 基线分母 = 实际可观察天数，不是固定的 180：
        # 注册 30 天的账户没有 180 天历史，用 180 会把基线间隔高估 6 倍
        obs = min(180, tenure)
        baseline = obs / hist
        b = silence >= max(cfg.b_floor, cfg.b_mult * baseline)
        ratio = silence / baseline
    else:
        b = silence >= cfg.b_floor
        ratio = None

    c = no_renew == 1  # 回测已证明该信号方向不稳（提升 0.49×），只展示不参与分档
    return {"A": a, "B": b, "C": c, "ratio": ratio, "silence": silence,
            "tickets": tickets, "hist": hist}


def tier(bs):
    a, b = bs["A"], bs["B"]
    if a and b:
        return "红"
    if a or b:
        return "黄"
    if bs["silence"] >= 14 or bs["tickets"] >= 1:
        return "蓝"
    return "白"


def severity(bs):
    key = int(bs["A"]) + int(bs["B"]) + int(bs["C"])
    return (key, bs["ratio"] or 0, bs["tickets"])


# ----------------------------------------------------------------- 评估

def evaluate(rows, cfg):
    out = []
    for r in rows:
        bs = buckets(r, cfg)
        out.append((r, bs, tier(bs), int(num(r["是否90天内流失"], 0))))
    return out


def report(day, scored, cfg):
    n = len(scored)
    pos = sum(lbl for _, _, _, lbl in scored)
    base = pos / n if n else 0

    print(f"\n{'='*66}")
    print(f"回测日 {day}   ｜  在册 {n} 个账户 ｜ 90 天内流失 {pos} 个 ｜ 基准率 {base*100:.1f}%")
    print(f"{'='*66}")

    for label in ["红", "黄"]:
        grp = [(r, bs, lbl) for r, bs, t, lbl in scored if t == label]
        if not grp:
            print(f"  {label}档: 0 个")
            continue
        hit = sum(lbl for _, _, lbl in grp)
        prec = hit / len(grp)
        print(f"  {label}档: {len(grp):>3} 个 → 其中 {hit:>2} 个真的流失"
              f"  ｜ 命中率 {prec*100:>5.1f}% ｜ 是基准的 {prec/base:>4.1f} 倍"
              if base else "")

    red = [(r, bs, lbl) for r, bs, t, lbl in scored if t == "红"]
    if red and pos:
        hit = sum(lbl for _, _, lbl in red)
        print(f"\n  红档召回：{hit}/{pos} = {hit/pos*100:.1f}% 的流失客户被提前 90 天标记")

    # 如果 CSM 每天只能看 8 个：取最严重的 8 个
    top = sorted(scored, key=lambda x: severity(x[1]), reverse=True)[:8]
    if top:
        hit = sum(lbl for _, _, _, lbl in top)
        print(f"  只看前 8 个：命中 {hit}/8 = {hit/8*100:.0f}%"
              f" ｜ 是基准的 {hit/8/base:.1f} 倍" if base else "")

    return {"n": n, "pos": pos, "base": base,
            "red": len(red), "red_hit": sum(l for _, _, l in red)}


def sweep(by_day):
    print(f"\n{'='*66}")
    print("阈值敏感性：沉默倍数取多少，红档命中率怎么变")
    print(f"{'='*66}")
    print(f"{'倍数':<6}{'回测日':<12}{'红档人数':>8}{'命中':>6}{'命中率':>8}{'倍数(vs基准)':>14}")
    for mult in [1.5, 2.0, 2.5, 3.0]:
        cfg = Cfg()
        cfg.b_mult = mult
        for day, rows in by_day.items():
            scored = evaluate(rows, cfg)
            red = [(r, bs, lbl) for r, bs, t, lbl in scored if t == "红"]
            n, pos = len(scored), sum(l for _, _, _, l in scored)
            base = pos / n if n else 0
            hit = sum(l for _, _, l in red)
            prec = hit / len(red) if red else 0
            print(f"{mult:<6}{day:<12}{len(red):>8}{hit:>6}{prec*100:>7.1f}%"
                  f"{(prec/base if base else 0):>13.1f}×")


def main():
    rows = load_panel(PANEL)
    by_day = defaultdict(list)
    for r in rows:
        by_day[str(r["回测日"])].append(r)

    cfg = Cfg()
    print(f"规则：A=近30天有单且(升级/差评/≥2单) ｜ "
          f"B=沉默≥max({cfg.b_floor}, {cfg.b_mult}×基线间隔) ｜ C=关闭自动续费")
    print("分档：红=A+B 或 C+任一 ｜ 黄=任一 ｜ 蓝=弱信号")

    for day in sorted(by_day):
        report(day, evaluate(by_day[day], cfg), cfg)

    sweep(by_day)


if __name__ == "__main__":
    main()