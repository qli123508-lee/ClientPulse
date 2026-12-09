/*
================================================================================
 02_analysis_cohort.sql  —  建立 64 对配对分析队列
================================================================================

前置条件：必须先执行 00_fix_data.sql 和 analysis_feature_daily_clean_v1.sql

⚠ 本文件是 03 的前置建表脚本，不直接产出分析结果（流失客户画像见 02_customer_profile.sql）。

关键处理
--------
1. 使用 drop table if exists，脚本可重复执行

2. Churn_group 加注册日期护栏：
       where a.signup_date is not null and c.churn_date >= a.signup_date
   缺少这层时，signup_date 为 NULL 的账户 datediff 得 NULL，
   CASE 全部穿透落到 else '忠实期'，最后又被匹配 join 静默丢弃。

3. 【最关键】对照组候选池排除所有已进入流失组的账户：
       and a.account_id not in (select 流失账户ID from Churn_group)
   不排除时，体检发现有 10 个账户同时出现在两个组里 —— 一个 2023-12 才流失的账户，
   可以给 2023-03 锚点的流失客户当对照。这会系统性抹平两组差异。

4. 末尾 4 条验证查询，直接输出配对质量（重叠账户 / 复用 / 行业错配 / 阶段分布）

配对口径（写入报告时建议注明）
------------------------------
- 流失组：每个账户 2023 年内的第一条流失事件（64 人）
- 对照组：锚点后 30 天内未记录流失事件的账户
- 硬条件：存续阶段相同 + 锚点前订阅经历相同
- 优先级：同行业 > 存续天数差更小
- 对照组允许复用（同一账户最多服务 2 位流失客户），复用次数写在
  `样本账户复用次数` 列，下游统计时应按 1/复用次数 加权或做去重校验
================================================================================
*/

use ravenstack;

drop table if exists analysis_cohort_2023_v2;

create table analysis_cohort_2023_v2 as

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

/* 每个账户保留 2023 年第一条流失事件 */
Churn_2023 as (
    select
        account_id,
        churn_event_id,
        churn_date
    from Churn_ranked
    where churn_rank = 1
),

/* 为流失客户建立匹配信息 */
Churn_group as (
    select
        c.account_id as 流失账户ID,
        c.churn_event_id,
        c.churn_date as anchor_date,

        a.signup_date as 流失账户注册日期,
        a.industry    as 流失账户行业,

        datediff(c.churn_date, a.signup_date) as 流失账户存续天数,

        case
            when datediff(c.churn_date, a.signup_date) < 90   then '磨合期'
            when datediff(c.churn_date, a.signup_date) <= 180 then '成长期'
            when datediff(c.churn_date, a.signup_date) <= 365 then '稳定期'
            else '忠实期'
        end as 流失账户存续阶段,

        /* 只判断锚点前是否出现过订阅记录，不使用不可信的 end_date */
        case
            when exists (
                select 1 from subscriptions s
                where s.account_id = c.account_id
                  and s.start_date < c.churn_date
                  and s.is_trial = 'False'
            ) then '锚点前存在非试用订阅记录'

            when exists (
                select 1 from subscriptions s
                where s.account_id = c.account_id
                  and s.start_date < c.churn_date
                  and s.is_trial = 'True'
            ) then '锚点前仅存在试用记录'

            else '锚点前无订阅记录'
        end as 流失账户订阅经历
    from Churn_2023 c
    left join accounts a
        on a.account_id = c.account_id

    /* 【改动 2】注册日期护栏 */
    where a.signup_date is not null
      and c.churn_date >= a.signup_date
),

/* 为每位流失客户寻找候选对照客户 */
Control_candidate_base as (
    select
        cg.流失账户ID,
        cg.anchor_date,
        cg.流失账户行业,
        cg.流失账户存续天数,
        cg.流失账户存续阶段,
        cg.流失账户订阅经历,

        a.account_id  as 对照账户ID,
        a.signup_date as 对照账户注册日期,
        a.industry    as 对照账户行业,

        datediff(cg.anchor_date, a.signup_date) as 对照账户存续天数,

        case
            when datediff(cg.anchor_date, a.signup_date) < 90   then '磨合期'
            when datediff(cg.anchor_date, a.signup_date) <= 180 then '成长期'
            when datediff(cg.anchor_date, a.signup_date) <= 365 then '稳定期'
            else '忠实期'
        end as 对照账户存续阶段,

        case
            when exists (
                select 1 from subscriptions s
                where s.account_id = a.account_id
                  and s.start_date < cg.anchor_date
                  and s.is_trial = 'False'
            ) then '锚点前存在非试用订阅记录'

            when exists (
                select 1 from subscriptions s
                where s.account_id = a.account_id
                  and s.start_date < cg.anchor_date
                  and s.is_trial = 'True'
            ) then '锚点前仅存在试用记录'

            else '锚点前无订阅记录'
        end as 对照账户订阅经历

    from Churn_group cg

    join accounts a
        on a.account_id <> cg.流失账户ID
       and a.signup_date <= cg.anchor_date

    where
        /* 【改动 3】流失组账户不得再充当对照 */
        a.account_id not in (select 流失账户ID from Churn_group)

        /* 锚点前已流失，或锚点后 30 天内即将流失的账户，不得充当对照 */
        and not exists (
            select 1
            from churn_events ce
            where ce.account_id = a.account_id
              and ce.churn_date < date_add(cg.anchor_date, interval 30 day)
        )

        /* ------------------------------------------------------------------
           严格模式（可选）：对照组只保留"任何时间点都没有流失过"的真留存客户。
           取消下面 2 行的注释即可启用。启用后配对数可能少于 64，
           因为 2024 年之后流失的账户也会被排除。
           ------------------------------------------------------------------
        -- and not exists (
        --     select 1 from churn_events ce2 where ce2.account_id = a.account_id
        -- )
        */
),

/* 硬性条件：存续阶段相同 + 锚点前订阅经历相同 */
Control_candidates as (
    select
        ccb.*,
        abs(ccb.对照账户存续天数 - ccb.流失账户存续天数) as tenure_gap_days,
        case when ccb.对照账户行业 <=> ccb.流失账户行业 then 0 else 1 end
            as industry_mismatch
    from Control_candidate_base ccb
    where ccb.对照账户存续阶段 = ccb.流失账户存续阶段
      and ccb.对照账户订阅经历 = ccb.流失账户订阅经历
),

/* 按同行业优先、存续天数差更小排序 */
Control_match_ranked as (
    select
        cc.*,
        row_number() over (
            partition by cc.流失账户ID
            order by cc.industry_mismatch, cc.tenure_gap_days, cc.对照账户ID
        ) as final_match_rank
    from Control_candidates cc
),

/* 每位流失客户保留最合适的一位对照客户 */
Matched_controls_base as (
    select
        cmr.流失账户ID,
        cmr.anchor_date,
        cmr.对照账户ID,
        cmr.对照账户注册日期,
        cmr.对照账户行业,
        cmr.对照账户存续天数,
        cmr.对照账户存续阶段,
        cmr.对照账户订阅经历,
        cmr.tenure_gap_days     as 存续天数差,
        cmr.industry_mismatch   as 行业是否不同
    from Control_match_ranked cmr
    where cmr.final_match_rank = 1
),

/* 统计每个对照账户被复用了多少次 */
Matched_controls as (
    select
        mcb.*,
        count(*) over (partition by mcb.对照账户ID) as 对照账户复用次数
    from Matched_controls_base mcb
),

/* 公共匹配分析队列（流失组 + 对照组，行结构一致） */
Analysis_cohort as (
    /* 流失组 */
    select
        cg.流失账户ID as 匹配编号,
        '流失组'      as 分组,

        cg.流失账户ID as account_id,
        cg.流失账户ID as 对应流失账户ID,

        cg.anchor_date,
        cg.流失账户注册日期 as signup_date,
        cg.流失账户行业     as industry,
        cg.流失账户存续天数 as 客户存续天数,
        cg.流失账户存续阶段 as 客户存续阶段,
        cg.流失账户订阅经历 as 锚点前订阅经历,

        least(60, greatest(0, cg.流失账户存续天数)) as 实际可观察天数,

        1 as 样本账户复用次数
    from Churn_group cg
    join Matched_controls mc
        on mc.流失账户ID = cg.流失账户ID

    union all

    /* 对照组 */
    select
        mc.流失账户ID as 匹配编号,
        '截至锚点后30天未记录流失组' as 分组,

        mc.对照账户ID as account_id,
        mc.流失账户ID as 对应流失账户ID,

        mc.anchor_date,
        mc.对照账户注册日期 as signup_date,
        mc.对照账户行业     as industry,
        mc.对照账户存续天数 as 客户存续天数,
        mc.对照账户存续阶段 as 客户存续阶段,
        mc.对照账户订阅经历 as 锚点前订阅经历,

        least(60, greatest(0, mc.对照账户存续天数)) as 实际可观察天数,

        mc.对照账户复用次数 as 样本账户复用次数
    from Matched_controls mc
)

select *
from Analysis_cohort;


/* ============================================================================
   配对质量验证（建表后自动执行，全部应满足预期）
   ============================================================================ */

/* V1  两组样本数 / 匹配对数 */
select
    分组,
    count(*)                 as 样本数,
    count(distinct account_id) as 不同账户数
from analysis_cohort_2023_v2
group by 分组;

/* V2  对照组复用次数分布（预期：复用1次 40 行、复用2次 24 行） */
select
    样本账户复用次数,
    count(*) as 样本行数
from analysis_cohort_2023_v2
where 分组 <> '流失组'
group by 样本账户复用次数
order by 样本账户复用次数;

/* V3  【关键】同时出现在流失组和对照组的账户数（修复后必须为 0） */
select
    count(*) as 同时出现在两组的账户数
from (
    select account_id
    from analysis_cohort_2023_v2
    group by account_id
    having count(distinct 分组) = 2
) t;

/* V4  匹配质量：行业错配数 / 平均存续天数差 / 阶段分布 */
select
    分组,
    count(*)                       as 样本数,
    sum(行业是否不同)              as 跨行业匹配数,
    round(avg(存续天数差), 2)      as 平均存续天数差,
    max(存续天数差)                as 最大存续天数差,
    round(avg(客户存续天数), 2)    as 平均存续天数
from analysis_cohort_2023_v2
group by 分组;

select
    分组,
    客户存续阶段,
    count(*) as 样本数
from analysis_cohort_2023_v2
group by 分组, 客户存续阶段
order by 分组, 客户存续阶段;
