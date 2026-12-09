use ravenstack;

/*
================================================================================
 01_business_health.sql  —  月度付费业务健康度
 【分析问题 1：公司付费业务是否健康？】
================================================================================

两处关键口径处理
----------------
1.【订阅去重】每个账户每月只保留"最新一份"非试用订阅。
   数据里的订阅是"套餐变更"式的顺序记录：新订阅顶替旧订阅，但旧记录的
   end_date 一直是空字符串。若全部计入，同一客户会被重复计数（体检显示
   2023-12 人均生效订阅数达 2.75，MRR 虚高约 2.7 倍）。

2.【流失按事件计】2023 年有 8 个账户流失过两次以上（走了→回来→又走）。
   若只取首次流失，这些账户在第二次流失时会从存量池消失，却不计入当月
   流失数，账目不勾稽。因此按 (账户, 月份) 去重的流失台账统计。

口径说明（写报告时建议一并注明）
--------------------------------
- 月初付费账户数 = 月初时仍在付费订阅覆盖内、且未在月初之前流失（或流失后
  已重新付费）的账户数。每个账户此时只对应一份处于生效期的订阅。
- 当月全部流失账户数 = 当月发生的流失事件数（同一账户同月只计一次）。
  2023 年合计为 72 次事件 / 64 个不同账户 —— 前者是"次数"，后者是"人数"，
  与分析问题 2 的 64 人画像口径并存，不冲突。
- 毛留存率 = (月初付费账户 − 当月流失) / 月初付费账户
  这是 Logo Retention（月初队列口径），不含当月新增账户，MRR 口径同理不含
  扩张收入，因此称"毛"留存率而非净留存率。
================================================================================
*/

with recursive Months as (
    select cast('2023-01-01' as date) as month_date
    union all
    select date_add(month_date, interval 1 month)
    from Months
    where month_date < '2023-12-01'
),

/* 2023 年流失台账：按 (账户, 月份) 去重，口径为"事件" */
Churn_events_2023 as (
    select distinct
        account_id,
        cast(date_format(cast(churn_date as date), '%Y-%m-01') as date) as month_date
    from churn_events
    where churn_date >= '2023-01-01'
      and churn_date <  '2024-01-01'
),

/* 月初有效付费订阅：每个账户每月只保留最新一份
   ① 非试用
   ② 订阅覆盖该月月初（空字符串 end_date 视同未结束）
   ③ 月初之前没有"流走了还没回来"的记录
   ④ 同一账户该月若有多条，只取 start_date 最新的一条 */
Opening_subscriptions as (
    select
        month_date,
        account_id,
        subscription_id,
        mrr_amount
    from (
        select
            m.month_date,
            s.account_id,
            s.subscription_id,
            s.mrr_amount,
            row_number() over (
                partition by m.month_date, s.account_id
                order by cast(s.start_date as date) desc,
                         s.subscription_id desc
            ) as rn
        from Months m

        join subscriptions s
            on s.is_trial = 'False'
           and s.start_date <= m.month_date
           and (
               nullif(trim(s.end_date), '') is null
               or s.end_date >= m.month_date
           )

           /* 该订阅开始之后、当月月初之前发生过流失 → 这份订阅已失效。
              流失之后新签的订阅（start_date 更晚）不受影响，因此回流的账户
              会从回流当月重新进入活跃池 */
           and not exists (
               select 1
               from churn_events ce
               where ce.account_id = s.account_id
                 and ce.churn_date >= s.start_date
                 and ce.churn_date <  m.month_date
           )
    ) ranked
    where rn = 1
),

/* 按月汇总月初活跃付费账户数与月初 MRR（已去重，故 count(*) 即账户数） */
Opening_base as (
    select
        month_date,
        count(*)                     as opening_account_count,
        coalesce(sum(mrr_amount), 0) as opening_mrr
    from Opening_subscriptions
    group by month_date
),

/* 全部流失事件的月度分布（含非付费客户） */
All_monthly_churn as (
    select
        m.month_date,
        count(c.account_id) as all_churn_account_count
    from Months m

    left join Churn_events_2023 c
        on c.month_date = m.month_date

    group by m.month_date
),

/* 当月流失且属于当月月初付费客户池的账户与对应流失 MRR */
Opening_customer_churn as (
    select
        os.month_date,
        count(*)                        as churned_paid_accounts,
        coalesce(sum(os.mrr_amount), 0) as churned_paid_mrr
    from Opening_subscriptions os

    join Churn_events_2023 c
        on c.account_id = os.account_id
       and c.month_date = os.month_date

    group by os.month_date
)

select
    m.month_date                             as `2023年月份`,

    coalesce(ob.opening_account_count, 0)    as `月初付费账户数`,
    coalesce(ob.opening_mrr, 0)              as `月初MRR`,

    coalesce(amc.all_churn_account_count, 0) as `当月全部流失账户数`,
    coalesce(occ.churned_paid_accounts, 0)   as `当月付费用户流失数`,

    round(
        (coalesce(ob.opening_account_count, 0) - coalesce(occ.churned_paid_accounts, 0))
        / nullif(ob.opening_account_count, 0) * 100,
        2
    ) as `付费账户毛留存率%`,

    coalesce(occ.churned_paid_mrr, 0)                                    as `当月流失MRR`,
    (coalesce(ob.opening_mrr, 0) - coalesce(occ.churned_paid_mrr, 0))    as `当月留存MRR`,

    round(
        (coalesce(ob.opening_mrr, 0) - coalesce(occ.churned_paid_mrr, 0))
        / nullif(ob.opening_mrr, 0) * 100,
        2
    ) as `付费MRR毛留存率%`

from Months m

left join Opening_base ob
    on ob.month_date = m.month_date

left join All_monthly_churn amc
    on amc.month_date = m.month_date

left join Opening_customer_churn occ
    on occ.month_date = m.month_date

order by m.month_date;