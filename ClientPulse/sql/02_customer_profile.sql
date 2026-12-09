use ravenstack;

/*
02_customer_profile.sql
【分析问题 2：哪些用户发生了流失事件？（流失客户画像）】

输出 6 类画像指标：
1. 用户的生命周期（注册至流失天数、客户存续阶段：磨合期/成长期/稳定期/忠实期）
2. 流失时订阅状态（流失前存在非试用订阅 / 仅存在试用记录 / 无订阅记录）
3. 套餐和付费频率（套餐等级 plan_tier、流失前最近一份订阅的付费频率 billing_frequency：月付/年付，纯按时间倒序取最新）
4. 行业（industry）
5. 流失原因（reason_code、feedback_text）
6. 退款情况（是否有退款、refund_amount_usd）
*/

with Churn_ranked as (
    select
        c.account_id,
        c.churn_event_id,
        c.churn_date,
        c.reason_code,
        c.feedback_text,
        c.refund_amount_usd,

        row_number() over (
            partition by c.account_id
            order by
                c.churn_date,
                c.churn_event_id
        ) as churn_rank

    from churn_events c

    where c.churn_date >= '2023-01-01'
      and c.churn_date <  '2024-01-01'
),

/* 每个账户只保留2023年的第一条流失事件 */
Churn_2023 as (
    select
        account_id,
        churn_event_id,
        churn_date,
        reason_code,
        feedback_text,
        refund_amount_usd

    from Churn_ranked

    where churn_rank = 1
),

/* 汇总流失前订阅状态与最近一次订阅的付费频率（monthly / annual） */
Subscription_profile as (
    select
        c.account_id,
        c.churn_date,

        case
            when max(case when s.is_trial = 'False' and s.start_date < c.churn_date then 1 else 0 end) = 1
                then '流失前存在非试用订阅记录'
            when max(case when s.is_trial = 'True' and s.start_date < c.churn_date then 1 else 0 end) = 1
                then '流失前仅存在试用记录'
            else '流失前无订阅记录'
        end as 流失时订阅状态,

        /* 纯按时间倒序取流失前最近一条订阅记录的付费频率（monthly 月付 / annual 年付） */
        substring_index(
            group_concat(
                case when s.start_date < c.churn_date then s.billing_frequency end
                order by
                    s.start_date desc,
                    s.subscription_id desc
            ),
            ',',
            1
        ) as 付费频率

    from Churn_2023 c

    left join subscriptions s
        on s.account_id = c.account_id

    group by
        c.account_id,
        c.churn_date
)

select
    c.account_id,
    c.churn_event_id,
    c.churn_date as 流失日期,

    /* 1. 用户的生命周期 */
    a.signup_date as 注册日期,
    case
        when a.signup_date is null or c.churn_date < a.signup_date then null
        else datediff(c.churn_date, a.signup_date)
    end as 注册至流失天数,
    case
        when a.signup_date is null then '注册日期缺失'
        when c.churn_date < a.signup_date then '日期异常'
        when datediff(c.churn_date, a.signup_date) < 90 then '磨合期'
        when datediff(c.churn_date, a.signup_date) <= 180 then '成长期'
        when datediff(c.churn_date, a.signup_date) <= 365 then '稳定期'
        else '忠实期'
    end as 客户生命周期阶段,

    /* 2. 流失时订阅状态 */
    sp.流失时订阅状态,

    /* 3. 套餐和付费频率 */
    a.plan_tier as 套餐等级,
    coalesce(sp.付费频率, '无流失前订阅') as 付费频率,

    /* 4. 行业 */
    a.industry as 行业,

    /* 5. 流失原因 */
    c.reason_code as 流失原因码,
    c.feedback_text as 流失反馈文本,

    /* 6. 退款情况 */
    case
        when c.refund_amount_usd > 0 then '有退款'
        else '无退款'
    end as 退款状态,
    c.refund_amount_usd as 退款金额_USD

from Churn_2023 c

left join accounts a
    on a.account_id = c.account_id

left join Subscription_profile sp
    on sp.account_id = c.account_id
   and sp.churn_date = c.churn_date

order by
    c.churn_date,
    c.account_id;