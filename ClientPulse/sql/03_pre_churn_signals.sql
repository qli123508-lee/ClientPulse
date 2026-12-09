use ravenstack;

/*
03_pre_churn_signals.sql
【分析问题 3：流失前出现什么信号？（①流失客户 vs ②相同阶段但留存客户）】

在一个脚本中通过 5 个独立的 SELECT 语句（运行时在 MySQL Workbench 底部生成
Result 1 ~ Result 5 五个标签页，互不干扰、无笛卡尔积）：

- 【Result 1】功能使用频率趋势：账户整体"倒数第2个月 vs 倒数第1个月"的
              活跃退化与断崖归零对比
- 【Result 2】行为活跃度画像：流失前 60 天的沉默天数、活跃天占比、功能宽度、
              日均使用次数、沉默超21天占比
- 【Result 3】功能渗透率分布：验证"是否存在被多数客户依赖的核心功能"
              （阴性结果支撑：若 A/B 档均为 0 个功能，则不存在核心功能）
- 【Result 4】服务与续约信号：重复工单 / 最近订阅是否关闭自动续费 /
              SLA是否违约 / VOC低分评价
- 【Result 5】流失组内部：不同流失原因（reason_code）下的工单与SLA体验交叉验证

样本量说明：Result 1/2/3 依赖配对队列 analysis_cohort_2023_v2，
           各结果对"可观察天数"的要求不同，样本数略有差异，以各表"样本数"列为准。
*/


/* =========================================================
   Result 1：功能使用频率趋势（账户整体倒数第2个月 vs 倒数第1个月）
   ========================================================= */
with Feature_data_bounds as (
    select min(usage_date) as 最早功能日期
    from analysis_feature_daily_clean_v1
),
Cohort_windows as (
    select
        ac.匹配编号,
        ac.分组,
        cast(ac.account_id as char(64)) as account_id,
        cast(ac.anchor_date as date) as anchor_date,
        greatest(
            0,
            least(
                30,
                datediff(
                    cast(ac.anchor_date as date),
                    greatest(
                        date_sub(cast(ac.anchor_date as date), interval 30 day),
                        cast(ac.signup_date as date),
                        b.最早功能日期
                    )
                )
            )
        ) as 前1个月可观察天数,
        greatest(
            0,
            least(
                30,
                datediff(
                    date_sub(cast(ac.anchor_date as date), interval 30 day),
                    greatest(
                        date_sub(cast(ac.anchor_date as date), interval 60 day),
                        cast(ac.signup_date as date),
                        b.最早功能日期
                    )
                )
            )
        ) as 前2个月可观察天数
    from analysis_cohort_2023_v2 ac
    cross join Feature_data_bounds b
),
Comparable_pair_ids as (
    select 匹配编号
    from Cohort_windows
    where 前2个月可观察天数 >= 7
      and 前1个月可观察天数 >= 7
    group by 匹配编号
    having count(distinct 分组) = 2
),
Account_window_summary as (
    select
        cw.匹配编号,
        cw.分组,
        cw.account_id,
        cw.前2个月可观察天数,
        cw.前1个月可观察天数,
        coalesce(
            sum(
                case
                    when f.usage_date >= date_sub(cw.anchor_date, interval 60 day)
                     and f.usage_date <  date_sub(cw.anchor_date, interval 30 day)
                    then f.usage_count else 0
                end
            ), 0
        ) as 前2个月使用总次数,
        coalesce(
            sum(
                case
                    when f.usage_date >= date_sub(cw.anchor_date, interval 30 day)
                     and f.usage_date <  cw.anchor_date
                    then f.usage_count else 0
                end
            ), 0
        ) as 前1个月使用总次数,
        count(
            distinct case
                when f.usage_date >= date_sub(cw.anchor_date, interval 60 day)
                 and f.usage_date <  date_sub(cw.anchor_date, interval 30 day)
                 and f.usage_count > 0
                then f.feature_name
            end
        ) as 前2个月使用功能数,
        count(
            distinct case
                when f.usage_date >= date_sub(cw.anchor_date, interval 30 day)
                 and f.usage_date <  cw.anchor_date
                 and f.usage_count > 0
                then f.feature_name
            end
        ) as 前1个月使用功能数
    from Cohort_windows cw
    join Comparable_pair_ids cp on cp.匹配编号 = cw.匹配编号
    left join analysis_feature_daily_clean_v1 f
        on f.account_id = cw.account_id
       and f.usage_date >= date_sub(cw.anchor_date, interval 60 day)
       and f.usage_date <  cw.anchor_date
    group by
        cw.匹配编号, cw.分组, cw.account_id, cw.前2个月可观察天数, cw.前1个月可观察天数
),
Account_window_metrics as (
    select
        *,
        前2个月使用总次数 / nullif(前2个月可观察天数, 0) as 前2个月日均使用次数,
        前1个月使用总次数 / nullif(前1个月可观察天数, 0) as 前1个月日均使用次数,
        case
            when 前2个月使用总次数 = 0 and 前1个月使用总次数 = 0 then '连续未使用'
            when 前2个月使用总次数 > 0 and 前1个月使用总次数 = 0 then '使用归零'
            when 前2个月使用总次数 = 0 and 前1个月使用总次数 > 0 then '新增使用'
            when (前1个月使用总次数 / nullif(前1个月可观察天数, 0))
               < (前2个月使用总次数 / nullif(前2个月可观察天数, 0)) then '使用强度下降'
            else '使用强度上升或持平'
        end as 整体功能变化趋势
    from Account_window_summary
)
select
    case when 分组 = '流失组' then '流失组' else '对照组（同阶段留存）' end as 分组,
    count(*) as 可比较样本数,
    round(avg(前2个月使用功能数), 2) as 前2个月人均使用功能个数,
    round(avg(前1个月使用功能数), 2) as 前1个月人均使用功能个数,
    round(avg(前2个月日均使用次数), 4) as 前2个月平均日均总次数,
    round(avg(前1个月日均使用次数), 4) as 前1个月平均日均总次数,
    sum(case when 整体功能变化趋势 = '使用归零' then 1 else 0 end) as 整体归零人数,
    sum(case when 整体功能变化趋势 = '使用强度下降' then 1 else 0 end) as 强度下降人数,
    sum(case when 整体功能变化趋势 in ('新增使用', '使用强度上升或持平') then 1 else 0 end) as 强度上升或新增人数,
    sum(case when 整体功能变化趋势 = '连续未使用' then 1 else 0 end) as 连续未使用人数,
    round(
        100.0 * sum(case when 整体功能变化趋势 in ('使用归零', '使用强度下降') then 1 else 0 end)
        / nullif(count(*), 0), 2
    ) as `整体活跃退化占比%`
from Account_window_metrics
group by 分组
order by case when 分组 = '流失组' then 1 else 2 end;


/* =========================================================
   Result 2：行为活跃度画像（流失前 60 天）
   ========================================================= */
with Feature_data_bounds as (
    select min(f.usage_date) as 最早功能日期
    from analysis_feature_daily_clean_v1 f
),
Cohort_windows as (
    select
        ac.匹配编号,
        ac.分组,
        cast(ac.account_id as char(64)) as account_id,
        cast(ac.anchor_date as date)  as anchor_date,
        cast(ac.signup_date as date)  as signup_date,

        /* 60 天窗口内实际可观察的天数 */
        greatest(0, least(
            60,
            datediff(
                cast(ac.anchor_date as date),
                greatest(
                    date_sub(cast(ac.anchor_date as date), interval 60 day),
                    cast(ac.signup_date as date),
                    b.最早功能日期
                )
            )
        )) as 可观察天数
    from analysis_cohort_2023_v2 ac
    cross join Feature_data_bounds b
),
/* 只保留两侧都可观察至少 21 天的配对 */
Valid_pairs as (
    select 匹配编号
    from Cohort_windows
    where 可观察天数 >= 21
    group by 匹配编号
    having count(distinct 分组) = 2
),
Account_behavior as (
    select
        cw.匹配编号,
        cw.分组,
        cw.account_id,
        cw.可观察天数,

        /* 沉默天数：最后一次有使用距锚点多少天；从未使用则等于可观察天数 */
        datediff(
            cw.anchor_date,
            coalesce(
                max(case when f.usage_count > 0 then f.usage_date end),
                date_sub(cw.anchor_date, interval cw.可观察天数 day)
            )
        ) as 沉默天数,

        count(distinct case when f.usage_count > 0 then f.usage_date end)  as 活跃天数,
        count(distinct case when f.usage_count > 0 then f.feature_name end) as 使用功能数,
        coalesce(sum(case when f.usage_count > 0 then f.usage_count end), 0) as 使用总次数

    from Cohort_windows cw
    join Valid_pairs vp on vp.匹配编号 = cw.匹配编号

    left join analysis_feature_daily_clean_v1 f
        on f.account_id = cw.account_id
       and f.usage_date >= date_sub(cw.anchor_date, interval 60 day)
       and f.usage_date <  cw.anchor_date

    group by
        cw.匹配编号, cw.分组, cw.account_id, cw.anchor_date, cw.可观察天数
)
select
    分组,
    count(*)                                                as 样本数,
    round(avg(沉默天数), 1)                                 as 平均沉默天数,
    round(avg(100.0 * 活跃天数 / nullif(可观察天数, 0)), 2)  as 平均活跃天占比,
    round(avg(使用功能数), 2)                               as 平均使用功能数,
    round(avg(使用总次数 / nullif(可观察天数, 0)), 4)        as 平均日均使用次数,
    sum(case when 沉默天数 >= 21 then 1 else 0 end)          as 沉默超21天人数,
    round(100.0 * sum(case when 沉默天数 >= 21 then 1 else 0 end) / count(*), 2)
                                                            as 沉默超21天占比
from Account_behavior
group by 分组
order by case when 分组 = '流失组' then 1 else 2 end;


/* =========================================================
   Result 3：功能渗透率分布 —— 验证"是否存在核心功能"
   ========================================================= */
with Feature_data_bounds as (
    select min(f.usage_date) as 最早功能日期
    from analysis_feature_daily_clean_v1 f
),
Cohort_windows as (
    select
        ac.匹配编号,
        ac.分组,
        cast(ac.account_id as char(64)) as account_id,
        cast(ac.anchor_date as date) as anchor_date,
        greatest(0, least(60, datediff(
            cast(ac.anchor_date as date),
            greatest(
                date_sub(cast(ac.anchor_date as date), interval 60 day),
                cast(ac.signup_date as date),
                b.最早功能日期
            )
        ))) as 可观察天数
    from analysis_cohort_2023_v2 ac
    cross join Feature_data_bounds b
),
Valid_pairs as (
    select 匹配编号 from Cohort_windows
    where 可观察天数 >= 21
    group by 匹配编号
    having count(distinct 分组) = 2
),
Valid_pair_count as (
    select count(*) as n from Valid_pairs
),
Feature_coverage as (
    select
        f.feature_name,
        count(distinct case when cw.分组 = '流失组' then cw.account_id end)  as 流失组人数,
        count(distinct case when cw.分组 <> '流失组' then cw.account_id end) as 留存组人数
    from Cohort_windows cw
    join Valid_pairs vp on vp.匹配编号 = cw.匹配编号
    join analysis_feature_daily_clean_v1 f
        on f.account_id = cw.account_id
       and f.usage_date >= date_sub(cw.anchor_date, interval 60 day)
       and f.usage_date <  cw.anchor_date
       and f.usage_count > 0
    group by f.feature_name
),
Feature_coverage_pct as (
    select
        feature_name,
        流失组人数,
        留存组人数,
        留存组人数 * 100.0 / (select n from Valid_pair_count) as 留存组覆盖率
    from Feature_coverage
)
select
    case
        when 留存组覆盖率 >= 50 then 'A. 50% 以上'
        when 留存组覆盖率 >= 20 then 'B. 20% ~ 50%'
        when 留存组覆盖率 >= 10 then 'C. 10% ~ 20%'
        else 'D. 10% 以下'
    end                          as 功能渗透档位,
    count(*)                     as 功能个数,
    round(avg(留存组覆盖率), 1)  as 组内平均覆盖率,
    round(max(留存组覆盖率), 1)  as 组内最高覆盖率
from Feature_coverage_pct
group by 功能渗透档位
order by 功能渗透档位;


/* =========================================================
   Result 4：重复工单、最近订阅续费设置、SLA违约信号与VOC满意度对比（流失组 vs 对照组）
   ========================================================= */
with Sample_renewal_status as (
    /* 纯按时间倒序取锚点前最近一份订阅的 auto_renew_flag，避免历史旧订阅或跨期错位干扰 */
    select
        ac.匹配编号,
        ac.分组,
        ac.account_id,
        substring_index(
            group_concat(
                case when s.start_date < ac.anchor_date then s.auto_renew_flag end
                order by
                    s.start_date desc,
                    s.subscription_id desc
            ),
            ',',
            1
        ) as 最近订阅自动续费设置
    from analysis_cohort_2023_v2 ac
    left join subscriptions s
        on s.account_id = ac.account_id
    group by ac.匹配编号, ac.分组, ac.account_id
),
Sample_ticket_metrics as (
    select
        ac.匹配编号,
        ac.分组,
        ac.account_id,
        cast(ac.anchor_date as date) as anchor_date,
        case when sr.最近订阅自动续费设置 = 'False' then 1 else 0 end as 最近订阅关闭自动续费,

        count(distinct t.ticket_id) as 锚点前累计工单数,
        count(
            distinct case
                when cast(t.submitted_at as date) >= date_sub(cast(ac.anchor_date as date), interval 60 day)
                then t.ticket_id
            end
        ) as 前60天内工单数,
        count(distinct case when t.priority in ('high', 'urgent') then t.ticket_id end) as 高优紧急工单数,
        count(distinct case when t.escalation_flag = 'True' then t.ticket_id end) as 升级工单数,
        avg(t.first_response_time_minutes) as 账户平均首响分钟数,
        avg(t.resolution_time_hours) as 账户平均解决小时数,
        avg(t.satisfaction_score) as 账户平均满意度评分,
        max(case when t.satisfaction_score <= 2 then 1 else 0 end) as 出现低分差评VOC

    from analysis_cohort_2023_v2 ac
    left join Sample_renewal_status sr
        on sr.匹配编号 = ac.匹配编号 and sr.分组 = ac.分组 and sr.account_id = ac.account_id
    left join support_tickets t
        on t.account_id = ac.account_id
       and cast(t.submitted_at as date) >= cast(ac.signup_date as date)
       and cast(t.submitted_at as date) <  cast(ac.anchor_date as date)
    group by
        ac.匹配编号, ac.分组, ac.account_id, cast(ac.anchor_date as date), sr.最近订阅自动续费设置
)
select
    case when 分组 = '流失组' then '流失组' else '对照组（同阶段留存）' end as 分组,
    count(*) as 样本总数,

    /* 工单触发与重复工单（>=2单）信号 */
    round(100.0 * sum(case when 锚点前累计工单数 > 0 then 1 else 0 end) / nullif(count(*), 0), 2) as `工单触发率%`,
    round(100.0 * sum(case when 锚点前累计工单数 >= 2 then 1 else 0 end) / nullif(count(*), 0), 2) as `重复工单客户占比(>=2单)%`,
    round(avg(锚点前累计工单数), 2) as 人均累计工单数,

    /* 续约信号（锚点前最近一份订阅是否关闭自动续费） */
    round(100.0 * sum(最近订阅关闭自动续费) / nullif(count(*), 0), 2) as `最近订阅关闭自动续费占比%`,

    /* SLA 服务体验信号 */
    round(100.0 * sum(升级工单数) / nullif(sum(锚点前累计工单数), 0), 2) as `SLA工单升级率%`,
    round(avg(账户平均首响分钟数), 2) as 平均首响时长_分钟,
    round(avg(账户平均解决小时数), 2) as 平均解决时长_小时,

    /* VOC 客户声音信号（满意度评价） */
    round(avg(账户平均满意度评分), 2) as 平均满意度评分_5分制,
    round(
        100.0 * sum(出现低分差评VOC) / nullif(sum(case when 锚点前累计工单数 > 0 then 1 else 0 end), 0), 2
    ) as `提单客户VOC差评率(<=2分)%`

from Sample_ticket_metrics
group by 分组
order by case when 分组 = '流失组' then 1 else 2 end;


/* =========================================================
   Result 5：流失组内部 — 流失原因（reason_code）× 工单SLA与VOC体验交叉验证
   ========================================================= */
with Churn_2023 as (
    select
        ranked.account_id,
        ranked.churn_date,
        ranked.reason_code,
        a.signup_date
    from (
        select
            c.account_id, c.churn_date, c.reason_code,
            row_number() over (partition by c.account_id order by c.churn_date, c.churn_event_id) as churn_rank
        from churn_events c
        where c.churn_date >= '2023-01-01' and c.churn_date < '2024-01-01'
    ) ranked
    left join accounts a on a.account_id = ranked.account_id
    where ranked.churn_rank = 1
),
Churn_ticket_detail as (
    select
        c.account_id,
        c.reason_code,
        count(distinct t.ticket_id) as 流失前工单数,
        count(distinct case when t.escalation_flag = 'True' then t.ticket_id end) as 升级工单数,
        avg(t.first_response_time_minutes) as 账户平均首响分钟数,
        avg(t.resolution_time_hours) as 账户平均解决小时数,
        avg(t.satisfaction_score) as 账户平均满意度评分
    from Churn_2023 c
    left join support_tickets t
        on t.account_id = c.account_id
       /* 严格对齐 Result 4：仅统计账户注册日期之后、流失日期之前提交的有效工单 */
       and cast(t.submitted_at as date) >= cast(c.signup_date as date)
       and cast(t.submitted_at as date) <  cast(c.churn_date as date)
    group by c.account_id, c.reason_code
)
select
    coalesce(reason_code, '未填写原因') as 流失原因码,
    count(*) as 流失账户数,
    round(avg(流失前工单数), 2) as 人均流失前工单数,
    round(100.0 * sum(升级工单数) / nullif(sum(流失前工单数), 0), 2) as `工单升级率%`,
    round(avg(账户平均首响分钟数), 2) as 平均首响时长_分钟,
    round(avg(账户平均解决小时数), 2) as 平均解决时长_小时,
    round(avg(账户平均满意度评分), 2) as 平均满意度评分_5分制
from Churn_ticket_detail
group by coalesce(reason_code, '未填写原因')
order by 流失账户数 desc;