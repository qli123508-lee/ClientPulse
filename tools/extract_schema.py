# -*- coding: utf-8 -*-
"""从工作区的 SQL 脚本里抽出 table.column 引用，生成数据字典。

用途：预警 agent 的"可用信号清单"必须以真实字段为准，
      而不是凭印象写"用户活跃度"这种模糊说法。
"""
import json
import os
import re

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.join(os.path.dirname(HERE), "sql")      # SQL 脚本目录
OUT = os.path.join(os.path.dirname(HERE), "schema.json")

TABLES = {
    "accounts", "subscriptions", "churn_events", "feature_usage",
    "support_tickets", "satisfaction_score", "billing", "refunds",
    "analysis_feature_daily_clean_v1", "analysis_cohort_2023_v2",
}

pat = re.compile(r"\b(" + "|".join(sorted(TABLES, key=len, reverse=True)) + r")\.([A-Za-z_]\w*)")

found = {}
files = [f for f in os.listdir(ROOT) if f.endswith(".sql")]
for name in sorted(files):
    text = open(os.path.join(ROOT, name), encoding="utf-8").read()
    text = re.sub(r"/\*.*?\*/", " ", text, flags=re.S)
    for m in pat.finditer(text):
        t, c = m.group(1), m.group(2).lower()
        found.setdefault(t, set()).add(c)

out = {t: sorted(cols) for t, cols in sorted(found.items())}
with open(OUT, "w", encoding="utf-8") as f:
    json.dump(out, f, ensure_ascii=False, indent=2)

print(f"SQL 文件 {len(files)} 个 → 表 {len(out)} 张\n")
for t, cols in out.items():
    print(f"{t} ({len(cols)})")
    print("   " + ", ".join(cols))