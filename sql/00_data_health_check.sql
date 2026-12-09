use ravenstack;

/*
================================================================================
 00_data_health_check.sql  —  RavenStack 数据体检（只读）
================================================================================

用途
----
在执行 01~04 分析脚本之前，先确认数据本身是否满足这些脚本的隐含假设。
全部语句均为 SELECT / information_schema 查询，不建表、不改表、不删任何数据。
可以放心在正式库上跑。

执行方法（MySQL Workbench）
--------------------------
1. 打开本文件 → 菜单 Query → Execute (All or Selection)  或 Ctrl+Shift+Enter
2. 底部会出现 Result 1 ~ Result 29 个标签页，每个标签页对应下面的编号
3. 按下方编号对照查看各标签页结果；报错的标签页记下编号，便于排查

结果标签页与编号的对应关系
--------------------------
Result 1  = A1   表行数
Result 2  = A2   各表日期跨度
Result 3  = A3   列清单与真实数据类型        ← 很重要
Result 4  = B1   布尔字段真实取值            ← 最重要
Result 5  = B2   分类字段取值（枚举）
Result 6  = C1   主键唯一性
Result 7  = C2   外键孤儿检查
Result 8  = D1   accounts.signup_date 空值/异常
Result 9  = D2   subscriptions 时间逻辑
Result 10 = D3   churn 早于 signup
Result 11 = D4   流失后仍有有效订阅          ← 决定 01 是否错
Result 12 = D5   流失与订阅开始日期的相对关系
Result 13 = D6   support_tickets 时间逻辑
Result 14 = D7   satisfaction_score 分布
Result 15 = D8   feature_usage 时间逻辑
Result 16 = E1   月初活跃账户池逐月趋势（含并发订阅）
Result 17 = E2   月初付费账户数 / 付费订阅数 / MRR
Result 18 = E3   流失 MRR 是否超过月初 MRR   ← 出现负数即并发重复计算
Result 19 = F1   billing_frequency 取值
Result 20 = F2   02 的"付费频率"取错影响面
Result 21 = F3   refund_amount_usd 分布
Result 22 = G1   物化表是否存在
Result 23 = G2a  cohort 表分组分布           ← 依赖 cohort 表
Result 24 = G2b  同时出现在两组的账户数      ← 依赖 cohort 表
Result 25 = G3   对照账户复用次数分布        ← 依赖 cohort 表
Result 26 = G4a  流失事件跨年分布
Result 27 = G4b  首次流失口径对比
Result 28 = G4c  多次流失账户数
Result 29 = G5   90 天观察窗的删失影响

如果 Result 22 显示 analysis_cohort_2023_v2 不存在，则 Result 23~25 会报错，
直接跳过即可，那三条本来就是为了验证这张表。
================================================================================
*/


/* ============================================================================
   A1  五张表的基础行数（和 README 声称的 500 / 5000 / 25000 / 2000 / 600 对照）
   ============================================================================ */
select 'accounts'         as 表名, count(*) as 行数 from accounts
union all
select 'subscriptions',            count(*) from subscriptions
union all
select 'feature_usage',            count(*) from feature_usage
union all
select 'support_tickets',          count(*) from support_tickets
union all
select 'churn_events',             count(*) from churn_events;


/* ============================================================================
   A2  各表日期跨度（确认数据覆盖区间，判断"2023 年"这个筛选窗口是否合理）
   ============================================================================ */
select 'accounts.signup_date'        as 字段, min(signup_date)  as 最早, max(signup_date)  as 最晚 from accounts
union all
select 'subscriptions.start_date',            min(start_date),           max(start_date)          from subscriptions
union all
select 'subscriptions.end_date',              min(end_date),             max(end_date)            from subscriptions
union all
select 'feature_usage.usage_date',            min(usage_date),           max(usage_date)          from feature_usage
union all
select 'support_tickets.submitted_at',        min(submitted_at),         max(submitted_at)        from support_tickets
union all
select 'churn_events.churn_date',             min(churn_date),           max(churn_date)          from churn_events;


/* ============================================================================
   A3  列清单与真实数据类型
   —— 这一条直接回答"布尔字段到底是 VARCHAR 还是 TINYINT"，
      以及 submitted_at 是 DATETIME 还是 VARCHAR
   ============================================================================ */
select
    table_name      as 表名,
    ordinal_position as 序号,
    column_name     as 列名,
    column_type     as 真实类型,
    is_nullable     as 可空,
    column_default  as 默认值
from information_schema.columns
where table_schema = 'ravenstack'
  and table_name in (
      'accounts', 'subscriptions', 'feature_usage',
      'support_tickets', 'churn_events'
  )
order by table_name, ordinal_position;


/* ============================================================================
   B1  【最关键】布尔字段的真实取值
   —— 如果这里不是 'False' / 'True'，那么 01~04 里所有 is_trial='False'
      之类的过滤都会静默返回 0 行（不报错），整个分析结果全是 0 或 NULL
   ============================================================================ */
select 'subscriptions.is_trial'        as 字段, cast(is_trial        as char) as 取值, count(*) as 行数 from subscriptions group by cast(is_trial as char)
union all
select 'subscriptions.auto_renew_flag',        cast(auto_renew_flag as char),        count(*) from subscriptions group by cast(auto_renew_flag as char)
union all
select 'subscriptions.upgrade_flag',           cast(upgrade_flag    as char),        count(*) from subscriptions group by cast(upgrade_flag as char)
union all
select 'subscriptions.downgrade_flag',         cast(downgrade_flag  as char),        count(*) from subscriptions group by cast(downgrade_flag as char)
union all
select 'subscriptions.churn_flag',             cast(churn_flag      as char),        count(*) from subscriptions group by cast(churn_flag as char)
union all
select 'accounts.is_trial',                    cast(is_trial        as char),        count(*) from accounts      group by cast(is_trial as char)
union all
select 'accounts.churn_flag',                  cast(churn_flag      as char),        count(*) from accounts      group by cast(churn_flag as char)
union all
select 'churn_events.is_reactivation',         cast(is_reactivation as char),        count(*) from churn_events  group by cast(is_reactivation as char)
union all
select 'churn_events.preceding_upgrade_flag',  cast(preceding_upgrade_flag as char), count(*) from churn_events  group by cast(preceding_upgrade_flag as char)
union all
select 'churn_events.preceding_downgrade_flag',cast(preceding_downgrade_flag as char),count(*) from churn_events group by cast(preceding_downgrade_flag as char)
union all
select 'support_tickets.escalation_flag',      cast(escalation_flag as char),        count(*) from support_tickets group by cast(escalation_flag as char)
union all
select 'feature_usage.is_beta_feature',        cast(is_beta_feature as char),        count(*) from feature_usage  group by cast(is_beta_feature as char);


/* ============================================================================
   B2  分类字段取值（确认枚举值大小写/拼写，避免 03/04 里
       priority in ('high','urgent') 这类过滤漏掉 'High'
   ============================================================================ */
select 'accounts.industry'          as 字段, cast(industry          as char) as 取值, count(*) as 行数 from accounts        group by cast(industry as char)
union all
select 'accounts.referral_source',          cast(referral_source   as char),        count(*) from accounts        group by cast(referral_source as char)
union all
select 'accounts.plan_tier',                cast(plan_tier         as char),        count(*) from accounts        group by cast(plan_tier as char)
union all
select 'accounts.country',                  cast(country           as char),        count(*) from accounts        group by cast(country as char)
union all
select 'subscriptions.plan_tier',           cast(plan_tier         as char),        count(*) from subscriptions   group by cast(plan_tier as char)
union all
select 'subscriptions.billing_frequency',   cast(billing_frequency as char),        count(*) from subscriptions   group by cast(billing_frequency as char)
union all
select 'churn_events.reason_code',          cast(reason_code       as char),        count(*) from churn_events    group by cast(reason_code as char)
union all
select 'support_tickets.priority',          cast(priority          as char),        count(*) from support_tickets group by cast(priority as char);


/* ============================================================================
   C1  主键唯一性（总行数 vs 唯一值数量，不相等就有重复主键）
   ============================================================================ */
select 'accounts.account_id'          as 主键, count(*) as 总行数, count(distinct account_id)      as 唯一值数 from accounts
union all
select 'subscriptions.subscription_id',        count(*),            count(distinct subscription_id)                from subscriptions
union all
select 'feature_usage.usage_id',               count(*),            count(distinct usage_id)                       from feature_usage
union all
select 'support_tickets.ticket_id',            count(*),            count(distinct ticket_id)                      from support_tickets
union all
select 'churn_events.churn_event_id',          count(*),            count(distinct churn_event_id)                 from churn_events;


/* ============================================================================
   C2  外键孤儿检查（README 说"无孤儿"，这里验证）
   ============================================================================ */
select 'subscriptions  → accounts'      as 关系, count(*) as 孤儿行数
from subscriptions s
left join accounts a on a.account_id = s.account_id
where a.account_id is null
union all
select 'feature_usage  → subscriptions', count(*)
from feature_usage f
left join subscriptions s on s.subscription_id = f.subscription_id
where s.subscription_id is null
union all
select 'support_tickets → accounts',     count(*)
from support_tickets t
left join accounts a on a.account_id = t.account_id
where a.account_id is null
union all
select 'churn_events   → accounts',      count(*)
from churn_events c
left join accounts a on a.account_id = c.account_id
where a.account_id is null;


/* ============================================================================
   D1  accounts.signup_date 的空值与异常
   —— 02/04 里 signup_date 为 NULL 会污染生命周期阶段分类
   ============================================================================ */
select
    count(*)                                   as 账户总数,
    sum(signup_date is null)                   as 注册日为空,
    sum(signup_date > '2023-12-31')            as 注册日晚于2023年末,
    sum(signup_date < '2020-01-01')            as 注册日早于2020年,
    min(signup_date)                           as 最早注册日,
    max(signup_date)                           as 最晚注册日
from accounts;


/* ============================================================================
   D2  subscriptions 的时间逻辑
   —— 对应 README 承诺的 signup <= subscription.start
   ============================================================================ */
select
    count(*)                                        as 订阅总数,
    sum(s.start_date < a.signup_date)               as 订阅早于注册,
    sum(s.end_date < s.start_date)                  as 结束早于开始,
    sum(s.end_date is null)                         as 未结束订阅,
    sum(s.end_date = s.start_date)                  as 当天开始当天结束,
    sum(s.mrr_amount is null)                       as MRR为空,
    sum(s.mrr_amount <= 0)                          as MRR非正
from subscriptions s
join accounts a on a.account_id = s.account_id;


/* ============================================================================
   D3  churn_date 早于 signup_date（日期异常账户）
   —— 这类账户在 02 里会被标 '日期异常'，在 01/03/04 里会被静默当成正常样本
   ============================================================================ */
select
    count(*)                                                          as 流失早于注册的行数,
    count(distinct c.account_id)                                      as 涉及账户数,
    sum(c.churn_date >= '2023-01-01' and c.churn_date < '2024-01-01') as 其中2023年的行数
from churn_events c
join accounts a on a.account_id = c.account_id
where a.signup_date is not null
  and c.churn_date < a.signup_date;


/* ============================================================================
   D4  【关键】流失之后，该账户的订阅是否仍然"有效"
   —— 这是 01_business_health.sql 的命门。
      如果返回的行数 > 0，说明 01 的"月初付费账户池"会把已流失客户继续算作活跃，
      导致留存率虚高、且越到年末越离谱。
   ============================================================================ */
select
    cast(s.is_trial as char)                as is_trial取值,
    count(*)                                as 组合行数,
    count(distinct c.account_id)            as 受影响账户数,
    sum(s.end_date is null)                 as 其中end_date为空,
    min(c.churn_date)                       as 最早流失日,
    max(c.churn_date)                       as 最晚流失日
from churn_events c
join subscriptions s
  on s.account_id = c.account_id
 and s.start_date < c.churn_date
 and (s.end_date is null or s.end_date > c.churn_date)
group by cast(s.is_trial as char);


/* ============================================================================
   D5  流失日期与订阅开始日期的相对位置
   —— 03/04 用 start_date > churn_date（严格大于）判断"流失后回流"，
      00 天的同日订阅会被两头都漏掉
   ============================================================================ */
select
    sum(datediff(s.start_date, c.churn_date) <  0)  as 流失前开始的订阅,
    sum(datediff(s.start_date, c.churn_date) =  0)  as 与流失同日开始（会被漏掉）,
    sum(datediff(s.start_date, c.churn_date) =  1)  as 次日开始,
    sum(datediff(s.start_date, c.churn_date) >  0 and datediff(s.start_date, c.churn_date) <= 30) as 31天内开始,
    sum(datediff(s.start_date, c.churn_date) > 30)  as 30天以后开始
from churn_events c
join subscriptions s on s.account_id = c.account_id;


/* ============================================================================
   D6  support_tickets 的时间与一致性
   —— 若 submitted_at / closed_at 是 VARCHAR，这条可能报错，报错就跳过
   ============================================================================ */
select
    count(*)                                                                as 工单总数,
    sum(t.submitted_at < a.signup_date)                                     as 工单早于注册,
    sum(t.closed_at is null)                                                as 未关闭工单,
    sum(t.closed_at < t.submitted_at)                                       as 关闭早于提交,
    sum(t.resolution_time_hours is null)                                    as 解决时长为空,
    sum(t.first_response_time_minutes is null)                              as 首响时长为空,
    sum(t.first_response_time_minutes > 60 * 24 * 30)                       as 首响超过30天,
    sum(abs(timestampdiff(minute, t.submitted_at, t.closed_at) / 60
        - t.resolution_time_hours) > 0.5)                                   as 解决时长与实际时间差不符
from support_tickets t
join accounts a on a.account_id = t.account_id;


/* ============================================================================
   D7  satisfaction_score 分布
   —— 03 用 avg() 和 <=2 统计，NULL 表示"未评分"，不能当 0 分
   ============================================================================ */
select
    sum(satisfaction_score is null)                 as 满意度为空,
    sum(satisfaction_score = 1)                     as 评分1,
    sum(satisfaction_score = 2)                     as 评分2,
    sum(satisfaction_score = 3)                     as 评分3,
    sum(satisfaction_score = 4)                     as 评分4,
    sum(satisfaction_score = 5)                     as 评分5,
    sum(satisfaction_score < 1 or satisfaction_score > 5) as 超出1到5范围,
    count(*)                                        as 工单总数
from support_tickets;


/* ============================================================================
   D8  feature_usage 的时间逻辑
   —— analysis_feature_daily_clean_v1 只过滤了 usage_date >= signup_date，
      没有过滤 usage_date < subscription.start_date
   ============================================================================ */
select
    count(*)                              as 使用记录数,
    sum(f.usage_date < a.signup_date)     as 使用早于注册,
    sum(f.usage_date < s.start_date)      as 使用早于订阅开始,
    sum(f.usage_date > s.end_date)        as 使用晚于订阅结束,
    sum(f.usage_count <= 0)               as 使用次数非正,
    sum(f.usage_count is null)            as 使用次数为空,
    sum(f.error_count < 0)                as 错误数为负,
    min(f.usage_date)                     as 最早使用日,
    max(f.usage_date)                     as 最晚使用日
from feature_usage f
join subscriptions s on s.subscription_id = f.subscription_id
join accounts a      on a.account_id      = s.account_id;


/* ============================================================================
   E1  月初活跃账户池逐月趋势（不区分试用/付费，看整体形状）
   —— 如果"活跃账户数"逐月只增不减，基本可以断定 end_date 大面积失真
   ============================================================================ */
with recursive Months as (
    select cast('2023-01-01' as date) as month_date
    union all
    select date_add(month_date, interval 1 month)
    from Months
    where month_date < '2023-12-01'
),
Per_account as (
    select
        m.month_date,
        s.account_id,
        count(*)          as 并发订阅数,
        sum(s.mrr_amount) as 该账户MRR
    from Months m
    join subscriptions s
      on s.start_date <= m.month_date
     and (s.end_date is null or s.end_date >= m.month_date)
    group by m.month_date, s.account_id
)
select
    month_date                          as 月份,
    count(*)                            as 活跃账户数,
    sum(并发订阅数)                     as 活跃订阅数,
    max(并发订阅数)                     as 单账户最大并发,
    sum(并发订阅数 > 1)                 as 存在并发订阅的账户数,
    round(sum(该账户MRR), 2)            as 月初合计MRR
from Per_account
group by month_date
order by month_date;


/* ============================================================================
   E2  月初付费账户数 / 付费订阅数 / 月初 MRR（复刻 01 的口径）
   —— 如果这里账户数和 E1 完全一样，说明 is_trial 过滤没生效
      （即 'False' 这个字面量对不上实际取值），01 的"付费"口径形同虚设
   ============================================================================ */
with recursive Months as (
    select cast('2023-01-01' as date) as month_date
    union all
    select date_add(month_date, interval 1 month)
    from Months
    where month_date < '2023-12-01'
)
select
    m.month_date                    as 月份,
    count(distinct s.account_id)    as 月初付费账户数,
    count(*)                        as 月初付费订阅数,
    round(sum(s.mrr_amount), 2)     as 月初MRR
from Months m
join subscriptions s
  on s.is_trial = 'False'
 and s.start_date <= m.month_date
 and (s.end_date is null or s.end_date >= m.month_date)
group by m.month_date
order by m.month_date;


/* ============================================================================
   E3  【关键】流失 MRR 是否超过月初 MRR
   —— 出现负的"留存MRR"或"异常"标记，说明同一账户多份并发订阅被重复累加
   ============================================================================ */
with recursive Months as (
    select cast('2023-01-01' as date) as month_date
    union all
    select date_add(month_date, interval 1 month)
    from Months
    where month_date < '2023-12-01'
),
Churn_2023 as (
    select account_id, min(churn_date) as churn_date
    from churn_events
    where churn_date >= '2023-01-01'
      and churn_date <  '2024-01-01'
    group by account_id
),
Opening as (
    select m.month_date, s.account_id, s.mrr_amount
    from Months m
    join subscriptions s
      on s.is_trial = 'False'
     and s.start_date <= m.month_date
     and (s.end_date is null or s.end_date >= m.month_date)
),
Opening_mrr as (
    select month_date, sum(mrr_amount) as mrr
    from Opening
    group by month_date
),
Churned_mrr as (
    select o.month_date, sum(o.mrr_amount) as mrr
    from Opening o
    join Churn_2023 c
      on c.account_id = o.account_id
     and c.churn_date >= o.month_date
     and c.churn_date <  date_add(o.month_date, interval 1 month)
    group by o.month_date
)
select
    m.month_date                                            as 月份,
    round(coalesce(om.mrr, 0), 2)                           as 月初MRR,
    round(coalesce(cm.mrr, 0), 2)                           as 流失MRR,
    round(coalesce(om.mrr, 0) - coalesce(cm.mrr, 0), 2)     as 留存MRR,
    case when coalesce(cm.mrr, 0) > coalesce(om.mrr, 0)
         then '异常：流失MRR > 月初MRR' else '' end          as 告警
from Months m
left join Opening_mrr om on om.month_date = m.month_date
left join Churned_mrr cm on cm.month_date = m.month_date
order by m.month_date;


/* ============================================================================
   F1  billing_frequency 的真实取值（02 直接把它当分类输出）
   ============================================================================ */
select
    cast(billing_frequency as char) as 付费频率取值,
    count(*)                        as 订阅数
from subscriptions
group by cast(billing_frequency as char)
order by 订阅数 desc;


/* ============================================================================
   F2  02 的"付费频率"取错的影响面
   —— 02 的排序是"非试用优先"再"按开始日期降序"。
      若最新一份订阅其实是试用、更早有一份付费，02 会取到更早那份的频率。
      这个数字就是受影响的账户数。
   ============================================================================ */
with Latest as (
    select
        s.account_id,
        s.subscription_id,
        s.start_date,
        s.is_trial,
        row_number() over (
            partition by s.account_id
            order by s.start_date desc, s.subscription_id desc
        ) as rn
    from subscriptions s
)
select
    count(*) as 最新订阅为试用但历史有付费订阅的账户数
from Latest l
where l.rn = 1
  and cast(l.is_trial as char) = 'True'
  and exists (
      select 1
      from subscriptions s2
      where s2.account_id = l.account_id
        and cast(s2.is_trial as char) = 'False'
        and s2.start_date < l.start_date
  );


/* ============================================================================
   F3  refund_amount_usd 分布（02 的退款状态判断依赖它）
   ============================================================================ */
select
    count(*)                            as 流失事件数,
    sum(refund_amount_usd is null)      as 为空,
    sum(refund_amount_usd = 0)          as 等于0,
    sum(refund_amount_usd > 0)          as 大于0,
    round(min(refund_amount_usd), 2)    as 最小值,
    round(max(refund_amount_usd), 2)    as 最大值
from churn_events;


/* ============================================================================
   G1  物化表是否存在（03 依赖 analysis_cohort_2023_v2）
   ============================================================================ */
select
    table_name      as 表名,
    table_rows      as 估算行数,
    create_time     as 建表时间,
    update_time     as 更新时间
from information_schema.tables
where table_schema = 'ravenstack'
  and table_name in (
      'analysis_cohort_2023_v2',
      'analysis_feature_daily_clean_v1'
  );


/* ============================================================================
   G2  对照组是否与流失组重叠（依赖 analysis_cohort_2023_v2）
   —— 若"同时出现在两组的账户数" > 0，说明同一账户既当流失样本又当对照样本
   ============================================================================ */
select
    sum(case when 分组 =  '流失组' then 1 else 0 end) as 流失组行数,
    sum(case when 分组 <> '流失组' then 1 else 0 end) as 对照组行数,
    count(distinct account_id)                        as 不同账户总数,
    count(distinct 匹配编号)                          as 匹配对数
from analysis_cohort_2023_v2;

select
    count(*) as 同时出现在流失组和对照组的账户数
from (
    select account_id
    from analysis_cohort_2023_v2
    group by account_id
    having count(distinct 分组) = 2
) t;


/* ============================================================================
   G3  对照账户复用次数分布（依赖 analysis_cohort_2023_v2）
   ============================================================================ */
select
    样本账户复用次数,
    count(*) as 样本行数
from analysis_cohort_2023_v2
where 分组 <> '流失组'
group by 样本账户复用次数
order by 样本账户复用次数;


/* ============================================================================
   G4  流失事件跨年分布 + "全历史首次流失"口径
   —— 01/02/03/04 都只取"2023 年内的首次流失"。
      若存在 2022 年流失→回流→2023 再流失的账户，这四份脚本都会把它当新流失。
      下面第二行给出"全历史首次流失落在 2023 年"的账户数，用来和 64 对比。
   ============================================================================ */
select
    sum(churn_date <  '2023-01-01')                          as 2022年及之前流失事件,
    sum(churn_date >= '2023-01-01' and churn_date < '2024-01-01') as 2023年流失事件,
    sum(churn_date >= '2024-01-01')                          as 2024年及以后流失事件,
    count(*)                                                 as 流失事件总数
from churn_events;

select
    count(*) as 全历史首次流失落在2023年的账户数,
    (select count(distinct account_id)
     from churn_events
     where churn_date >= '2023-01-01' and churn_date < '2024-01-01') as 脚本口径下的账户数,
    (select count(*) from accounts) as 账户总数
from (
    select account_id, min(churn_date) as first_churn
    from churn_events
    group by account_id
) t
where t.first_churn >= '2023-01-01' and t.first_churn < '2024-01-01';

select
    count(*) as 历史上流失过两次及以上的账户数
from (
    select account_id
    from churn_events
    group by account_id
    having count(*) > 1
) t;


/* ============================================================================
   G5  04 的 90 天固定窗口：删失影响面
   —— 若"不满90天可观察"的账户占比高，04 的 90天内回流率会被系统性低估
   ============================================================================ */
select
    count(*)                                                            as 2023年首次流失账户数,
    sum(datediff(数据截止日, churn_date) >= 90)                         as 满90天可观察,
    sum(datediff(数据截止日, churn_date) <  90)                         as 不满90天（删失）,
    round(100.0 * sum(datediff(数据截止日, churn_date) < 90) / count(*), 2) as 删失占比百分比,
    数据截止日
from (
    select
        t.account_id,
        t.churn_date,
        (select max(start_date) from subscriptions) as 数据截止日
    from (
        select account_id, min(churn_date) as churn_date
        from churn_events
        where churn_date >= '2023-01-01' and churn_date < '2024-01-01'
        group by account_id
    ) t
) x
group by 数据截止日;
