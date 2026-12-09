use ravenstack;

/*
================================================================================
 04_post_churn_status.sql  —  流失后状态
 【分析问题 4：流失后状态 —— 订阅中断后的恢复行为】
================================================================================

⚠ 数据口径说明（写报告时必须保留这一段）
--------------------------------------------------------------------------
本数据集中的 churn_events 记录的是"订阅中断事件"，与 subscriptions 表并非
严格自洽。校验结果显示：64 个 2023 年流失账户中，有 63 个（98.4%）在观察期
内重新出现了付费订阅，其中 29.7% 在 30 天内即回流。

因此本脚本分析的是"订阅中断后的恢复速度与稳定性"，而不是"客户永久流失"。
→ "全周期回流率"一列受此数据限制恒接近 100%，仅供参考，不可作为主要结论；
→ 核心可解释指标为："90 天内回流率"与"平均回流间隔天数"。

三个结果集：
- 【Result 1】恢复路径：重新续订 vs 首次付费 / 多久后再次付费 / 观察期内是否再次流失
- 【Result 2】按"流失时的客户存续阶段"拆分回流速度
- 【Result 3】按"流失原因"拆分回流速度

口径处理
--------------------------------------------------------------------------
1. 再次流失按"观察期内"统计，而不是"年内"：
   若只统计 2023 年内的流失事件，12 月流失的账户只剩 0 天可以"再次流失"，
   产生严重右删失；因此统计该账户在全部数据期间的流失次数。

2. "再次流失率%"列，把再次流失数放到分母上，便于跨阶段/跨原因比较。

3. 列名用 `流失时存续阶段`，指流失那一刻的存续阶段，不是回流那一刻。
   取值为 1_磨合期 / 2_成长期 / 3_稳定期 等。
================================================================================
*/


/* =========================================================
   Result 1：恢复路径 —— 重新续订还是第一次付费？多久后再次付费？
   ========================================================= */
with Churn_ranked as (
    select
        c.account_id,
        c.churn_event_id,
        c.churn_date,
        c.reason_code,
        row_number() over (
            partition by c.account_id
            order by c.churn_date, c.churn_event_id
        ) as churn_rank
    from churn_events c
    where c.churn_date >= '2023-01-01'
      and c.churn_date <  '2024-01-01'
),
/* 每个账户只保留 2023 年第一条流失事件 */
Churn_2023 as (
    select account_id, churn_event_id, churn_date, reason_code
    from Churn_ranked
    where churn_rank = 1
),
/* 全期流失次数：避免只统计 2023 年内造成的删失偏差 */
Churn_all_time as (
    select
        account_id,
        count(*) as 累计流失次数
    from churn_events
    group by account_id
),
Post_subscription_summary as (
    select
        c.account_id,
        c.churn_date,
        c.reason_code,
        coalesce(cat.累计流失次数, 1) as 累计流失次数,
        max(case when s.is_trial = 'False' and s.start_date < c.churn_date then 1 else 0 end) as 流失前存在非试用订阅,
        max(case when s.is_trial = 'False' and s.start_date > c.churn_date then 1 else 0 end) as 流失后出现非试用订阅,
        min(case when s.is_trial = 'False' and s.start_date > c.churn_date then s.start_date end) as 流失后首个非试用订阅日期
    from Churn_2023 c
    left join subscriptions s
        on s.account_id = c.account_id
    left join Churn_all_time cat
        on cat.account_id = c.account_id
    group by c.account_id, c.churn_date, c.reason_code, cat.累计流失次数
),
Post_churn_customer_detail as (
    select
        pss.account_id,
        case when pss.累计流失次数 > 1 then 1 else 0 end as 观察期内再次流失,
        datediff(pss.流失后首个非试用订阅日期, pss.churn_date) as 流失至再次付费天数,
        case
            when pss.流失后出现非试用订阅 = 1 and pss.流失前存在非试用订阅 = 1
                then '重新续订（原非试用客户）'
            when pss.流失后出现非试用订阅 = 1 and pss.流失前存在非试用订阅 = 0
                then '第一次付费（原仅试用/无订阅客户）'
            else '未观察到后续付费记录'
        end as 流失后订阅结果,
        case
            when pss.流失后首个非试用订阅日期 is null then '未观察到后续付费记录'
            when datediff(pss.流失后首个非试用订阅日期, pss.churn_date) <= 7  then '7天内'
            when datediff(pss.流失后首个非试用订阅日期, pss.churn_date) <= 30 then '8-30天'
            when datediff(pss.流失后首个非试用订阅日期, pss.churn_date) <= 90 then '31-90天'
            else '90天以上'
        end as 再次付费间隔分组
    from Post_subscription_summary pss
),
/* 先在 CTE 中完成 GROUP BY，避免 MySQL 在同一层同时执行 GROUP BY 与中文列名窗口函数报错 */
Post_churn_summary as (
    select
        流失后订阅结果,
        再次付费间隔分组,
        count(*) as 流失账户数,
        round(avg(流失至再次付费天数), 2) as 平均再次付费天数,
        sum(观察期内再次流失) as 观察期内再次流失账户数
    from Post_churn_customer_detail
    group by 流失后订阅结果, 再次付费间隔分组
)
select
    流失后订阅结果,
    再次付费间隔分组,
    流失账户数,
    round(
        流失账户数 * 100.0
        / sum(流失账户数) over (partition by 流失后订阅结果),
        2
    ) as `结果组内占比%`,
    round(
        流失账户数 * 100.0
        / sum(流失账户数) over (),
        2
    ) as `占全部流失账户比例%`,
    平均再次付费天数,
    观察期内再次流失账户数,
    round(
        观察期内再次流失账户数 * 100.0 / nullif(流失账户数, 0),
        2
    ) as `该组再次流失率%`
from Post_churn_summary
order by
    case 流失后订阅结果
        when '重新续订（原非试用客户）' then 1
        when '第一次付费（原仅试用/无订阅客户）' then 2
        else 3
    end,
    case 再次付费间隔分组
        when '7天内'        then 1
        when '8-30天'       then 2
        when '31-90天'      then 3
        when '90天以上'     then 4
        else 5
    end;


/* =========================================================
   Result 2：按"流失时的客户存续阶段"拆分回流速度
   ========================================================= */
with Churn_ranked as (
    select
        c.account_id,
        c.churn_event_id,
        c.churn_date,
        row_number() over (
            partition by c.account_id
            order by c.churn_date, c.churn_event_id
        ) as churn_rank
    from churn_events c
    where c.churn_date >= '2023-01-01'
      and c.churn_date <  '2024-01-01'
),
Churn_2023 as (
    select account_id, churn_date
    from Churn_ranked
    where churn_rank = 1
),
Churn_all_time as (
    select account_id, count(*) as 累计流失次数
    from churn_events
    group by account_id
),
Account_level as (
    select
        c.account_id,
        c.churn_date,
        coalesce(cat.累计流失次数, 1) as 累计流失次数,
        max(case when s.is_trial = 'False' and s.start_date > c.churn_date then 1 else 0 end) as 是否回流,
        min(case when s.is_trial = 'False' and s.start_date > c.churn_date then s.start_date end) as 回流日期
    from Churn_2023 c
    left join subscriptions s
        on s.account_id = c.account_id
    left join Churn_all_time cat
        on cat.account_id = c.account_id
    group by c.account_id, c.churn_date, cat.累计流失次数
),
Stage_level as (
    select
        al.*,
        a.signup_date,
        datediff(al.回流日期, al.churn_date) as 回流间隔天数,
        case when datediff(al.回流日期, al.churn_date) <= 90 then 1 else 0 end as 是否90天内回流,
        case when al.累计流失次数 > 1 then 1 else 0 end as 观察期内再次流失,
        case
            when a.signup_date is null                       then '0_注册日期缺失'
            when al.churn_date < a.signup_date               then '0_日期异常'
            when datediff(al.churn_date, a.signup_date) < 90 then '1_磨合期(<90天)'
            when datediff(al.churn_date, a.signup_date) <= 180 then '2_成长期(90-180天)'
            when datediff(al.churn_date, a.signup_date) <= 365 then '3_稳定期(181-365天)'
            else                                                  '4_忠实期(>365天)'
        end as 流失时存续阶段
    from Account_level al
    left join accounts a
        on a.account_id = al.account_id
)
select
    流失时存续阶段,
    count(*)                                     as `该阶段流失账户总数`,
    sum(是否90天内回流)                          as `90天内回流账户数`,
    round(100.0 * sum(是否90天内回流) / nullif(count(*), 0), 2) as `90天内回流率%`,
    sum(是否回流)                                as `全周期回流账户数`,
    round(100.0 * sum(是否回流) / nullif(count(*), 0), 2)      as `全周期回流率%`,
    round(avg(回流间隔天数), 2)                  as `平均回流间隔天数`,
    sum(观察期内再次流失)                        as `观察期内再次流失账户数`,
    round(100.0 * sum(观察期内再次流失) / nullif(count(*), 0), 2) as `再次流失率%`
from Stage_level
group by 流失时存续阶段
order by 流失时存续阶段;


/* =========================================================
   Result 3：按"流失原因"拆分回流速度
   ========================================================= */
with Churn_ranked as (
    select
        c.account_id,
        c.churn_event_id,
        c.churn_date,
        c.reason_code,
        row_number() over (
            partition by c.account_id
            order by c.churn_date, c.churn_event_id
        ) as churn_rank
    from churn_events c
    where c.churn_date >= '2023-01-01'
      and c.churn_date <  '2024-01-01'
),
Churn_2023 as (
    select account_id, churn_date, reason_code
    from Churn_ranked
    where churn_rank = 1
),
Churn_all_time as (
    select account_id, count(*) as 累计流失次数
    from churn_events
    group by account_id
),
Reason_level as (
    select
        c.account_id,
        c.churn_date,
        c.reason_code,
        coalesce(cat.累计流失次数, 1) as 累计流失次数,
        max(case when s.is_trial = 'False' and s.start_date > c.churn_date then 1 else 0 end) as 是否回流,
        min(case when s.is_trial = 'False' and s.start_date > c.churn_date then s.start_date end) as 回流日期
    from Churn_2023 c
    left join subscriptions s
        on s.account_id = c.account_id
    left join Churn_all_time cat
        on cat.account_id = c.account_id
    group by c.account_id, c.churn_date, c.reason_code, cat.累计流失次数
),
Reason_metrics as (
    select
        rl.*,
        datediff(rl.回流日期, rl.churn_date) as 回流间隔天数,
        case when datediff(rl.回流日期, rl.churn_date) <= 90 then 1 else 0 end as 是否90天内回流,
        case when rl.累计流失次数 > 1 then 1 else 0 end as 观察期内再次流失
    from Reason_level rl
)
select
    coalesce(reason_code, '未填写原因')          as `流失原因码`,
    count(*)                                     as `流失账户总数`,
    sum(是否90天内回流)                          as `90天内回流账户数`,
    round(100.0 * sum(是否90天内回流) / nullif(count(*), 0), 2) as `90天内回流率%`,
    sum(是否回流)                                as `全周期回流账户数`,
    round(100.0 * sum(是否回流) / nullif(count(*), 0), 2)      as `全周期回流率%`,
    round(avg(回流间隔天数), 2)                  as `平均回流间隔天数`,
    sum(观察期内再次流失)                        as `观察期内再次流失账户数`,
    round(100.0 * sum(观察期内再次流失) / nullif(count(*), 0), 2) as `再次流失率%`
from Reason_metrics
group by coalesce(reason_code, '未填写原因')
order by `90天内回流率%` desc, `平均回流间隔天数` asc;