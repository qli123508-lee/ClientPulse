use ravenstack;

/* ============================================================
   回测面板导出 v2
   ------------------------------------------------------------
   相比 v1 的三处修正：
   ① "在册"定义：v1 = 从未流失过 → 把"流失后又回来"的客户整个排除了，
      而这批人是再次流失率最高（67%）的人群。
      v2 = 排除的是"T 之前流失、且之后没有重新付费"的账户；
           流失后回来的，正常出现在队列里。
   ② "是否付费客户"：v1 = 曾经付过费 → 改成"T 时刻有生效中的非试用订阅"。
   ③ 增加 是否回流客户 字段，方便单独看这批人的风险。

   用法：整段执行 → 导出为 results/voc-agent-panel.csv
   ============================================================ */

with params as (
    select cast('2023-09-30' as date) as T
    union all
    select cast('2023-06-30' as date)
),

/* ---------- 1. T 时刻仍在册的账户（v2 定义） ---------- */
active as (
    select
        p.T,
        a.account_id,
        cast(a.signup_date as date)                          as signup_date,
        a.industry,
        a.plan_tier,
        datediff(p.T, cast(a.signup_date as date))           as 存续天数,
        case
            when datediff(p.T, cast(a.signup_date as date)) < 90  then '磨合期'
            when datediff(p.T, cast(a.signup_date as date)) <= 180 then '成长期'
            else '稳定期'
        end                                                  as 存续阶段,
        /* ② T 时刻正在付费：有生效中的非试用订阅 */
        case when exists (
            select 1 from subscriptions s
            where s.account_id = a.account_id
              and s.is_trial = 'False'
              and cast(s.start_date as date) <= p.T
              and (s.end_date is null or s.end_date = ''
                   or cast(s.end_date as date) > p.T)
        ) then 1 else 0 end                                  as 是否付费客户,
        /* ③ 是否回流客户：T 之前流失过、但后来又重新付费了 */
        case when exists (
            select 1 from churn_events ce
            where ce.account_id = a.account_id
              and cast(ce.churn_date as date) <= p.T
        ) then 1 else 0 end                                  as 是否回流客户
    from params p
    join accounts a
      on cast(a.signup_date as date) <= p.T
    where not exists (
        /* ① 只排除"流失了且没回来"的 */
        select 1 from churn_events ce
        where ce.account_id = a.account_id
          and cast(ce.churn_date as date) <= p.T
          and not exists (
              select 1 from subscriptions s2
              where s2.account_id = ce.account_id
                and s2.is_trial = 'False'
                and cast(s2.start_date as date) >  cast(ce.churn_date as date)
                and cast(s2.start_date as date) <= p.T
          )
    )
),

/* ---------- 2. A 桶素材：近 30 天工单 ---------- */
ticket_stats as (
    select
        ac.T,
        ac.account_id,
        count(distinct t.ticket_id)                                   as 近30天工单数,
        max(case when t.escalation_flag = 'True' then 1 else 0 end)   as 有升级,
        min(t.satisfaction_score)                                     as 最低满意度
    from active ac
    join support_tickets t
      on t.account_id = ac.account_id
     and cast(t.submitted_at as date) >  date_sub(ac.T, interval 30 day)
     and cast(t.submitted_at as date) <= ac.T
    group by ac.T, ac.account_id
),

/* ---------- 3. B 桶素材：沉默天数 + 历史活跃频率 ---------- */
usage_recent as (
    select
        ac.T,
        ac.account_id,
        least(
            datediff(
                ac.T,
                coalesce(
                    max(case when f.usage_count > 0 then f.usage_date end),
                    date_sub(ac.T, interval least(60, greatest(0, datediff(ac.T, ac.signup_date))) day)
                )
            ),
            datediff(ac.T, ac.signup_date)
        )                                                             as 沉默天数,
        count(distinct case when f.usage_count > 0 then f.usage_date end) as 近60天活跃天数
    from active ac
    left join analysis_feature_daily_clean_v1 f
      on f.account_id = ac.account_id
     and f.usage_date >  date_sub(ac.T, interval 60 day)
     and f.usage_date <= ac.T
    group by ac.T, ac.account_id, ac.signup_date
),

usage_history as (
    select
        ac.T,
        ac.account_id,
        count(distinct case when f.usage_count > 0 then f.usage_date end) as 近180天活跃天数
    from active ac
    left join analysis_feature_daily_clean_v1 f
      on f.account_id = ac.account_id
     and f.usage_date >  date_sub(ac.T, interval 180 day)
     and f.usage_date <= ac.T
    group by ac.T, ac.account_id
),

/* ---------- 4. C 桶素材：最近一份订阅的自动续费设置 ---------- */
sub_ranked as (
    select
        ac.T,
        ac.account_id,
        s.auto_renew_flag,
        row_number() over (
            partition by ac.T, ac.account_id
            order by cast(s.start_date as date) desc, s.subscription_id desc
        ) as rn
    from active ac
    join subscriptions s
      on s.account_id = ac.account_id
     and cast(s.start_date as date) <= ac.T
),

renewal as (
    select T, account_id, auto_renew_flag
    from sub_ranked
    where rn = 1
),

/* ---------- 5. 标签：T+90 内是否流失 ---------- */
label as (
    select
        ac.T,
        ac.account_id,
        max(case
                when cast(ce.churn_date as date) >  ac.T
                 and cast(ce.churn_date as date) <= date_add(ac.T, interval 90 day)
            then 1 else 0 end)                                        as 是否90天内流失,
        min(case
                when cast(ce.churn_date as date) >  ac.T
                 and cast(ce.churn_date as date) <= date_add(ac.T, interval 90 day)
            then cast(ce.churn_date as date) end)                     as 流失日期
    from active ac
    left join churn_events ce on ce.account_id = ac.account_id
    group by ac.T, ac.account_id
)

select
    ac.T                                                          as 回测日,
    ac.account_id,
    ac.存续天数,
    ac.存续阶段,
    ac.industry                                                   as 行业,
    ac.plan_tier                                                  as 套餐,
    ac.是否付费客户,
    ac.是否回流客户,
    coalesce(t.近30天工单数, 0)                                    as 近30天工单数,
    coalesce(t.有升级, 0)                                          as 有升级,
    t.最低满意度,
    u.沉默天数,
    u.近60天活跃天数,
    h.近180天活跃天数,
    case when r.auto_renew_flag = 'False' then 1 else 0 end        as 已关闭自动续费,
    l.是否90天内流失,
    l.流失日期
from active ac
left join ticket_stats  t on t.T = ac.T and t.account_id = ac.account_id
left join usage_recent  u on u.T = ac.T and u.account_id = ac.account_id
left join usage_history h on h.T = ac.T and h.account_id = ac.account_id
left join renewal       r on r.T = ac.T and r.account_id = ac.account_id
left join label         l on l.T = ac.T and l.account_id = ac.account_id
order by ac.T, ac.存续阶段, ac.account_id;