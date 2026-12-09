use ravenstack;

/*
================================================================================
 00_fix_data.sql  —  数据清洗（会修改数据，执行前请备份）
================================================================================

背景（体检结论）
----------------
subscriptions.end_date 中"未结束"的订阅被 CSV 导入成了空字符串 ''，
而不是 NULL。导致：
  - end_date is null        → 对 4514 份订阅永远为假
  - end_date >= '2023-xx'   → '' 比任何非空串都小，恒为假
  → 这 4514 份仍在生效的订阅，在所有脚本里都被当成"不存在"

执行前确认：
  1. 备份数据库：mysqldump -u root -p ravenstack > ravenstack_backup.sql
  2. 先跑第 0 节，确认要修的行数与预期一致
  3. 第 3 节的 alter table 如果报 1292 错误，说明有非法日期值，
     先跑第 0 节最后那条查询定位

执行顺序：
  00_fix_data.sql  →  analysis_feature_daily_clean_v1.sql  →  02_analysis_cohort.sql
  →  01_business_health.sql / 02_customer_profile.sql / 03 / 04
================================================================================
*/


/* ============================================================================
   第 0 节  执行前的体检（只读）
   ============================================================================ */

/* 0-1  各日期列的空字符串数量 */
select 'subscriptions.end_date'   as 列, sum(trim(end_date)     = '') as 空字符串数 from subscriptions
union all
select 'subscriptions.start_date',        sum(trim(start_date)   = '') from subscriptions
union all
select 'accounts.signup_date',            sum(trim(signup_date)  = '') from accounts
union all
select 'churn_events.churn_date',         sum(trim(churn_date)   = '') from churn_events
union all
select 'feature_usage.usage_date',        sum(trim(usage_date)   = '') from feature_usage
union all
select 'support_tickets.submitted_at',    sum(trim(submitted_at) = '') from support_tickets
union all
select 'support_tickets.closed_at',       sum(trim(closed_at)    = '') from support_tickets;

/* 0-2  有没有无法解析成日期的脏值（应全部返回 0） */
select 'subscriptions.start_date' as 列, count(*) as 无法解析的行数
from subscriptions
where start_date is not null and start_date <> ''
  and str_to_date(start_date, '%Y-%m-%d') is null
union all
select 'subscriptions.end_date', count(*)
from subscriptions
where end_date is not null and end_date <> ''
  and str_to_date(end_date, '%Y-%m-%d') is null
union all
select 'accounts.signup_date', count(*)
from accounts
where signup_date is not null and signup_date <> ''
  and str_to_date(signup_date, '%Y-%m-%d') is null
union all
select 'churn_events.churn_date', count(*)
from churn_events
where churn_date is not null and churn_date <> ''
  and str_to_date(churn_date, '%Y-%m-%d') is null;

/* 0-3  如果 0-2 有返回值，用这条看清到底是什么格式（取前 20 行） */
-- select subscription_id, start_date, end_date
-- from subscriptions
-- where end_date is not null and end_date <> ''
--   and str_to_date(end_date, '%Y-%m-%d') is null
-- limit 20;


/* ============================================================================
   第 1 节  空字符串归一为 NULL
   ============================================================================ */
update subscriptions   set end_date     = null where trim(end_date)     = '';
update subscriptions   set start_date   = null where trim(start_date)   = '';
update accounts        set signup_date  = null where trim(signup_date)  = '';
update churn_events    set churn_date   = null where trim(churn_date)   = '';
update feature_usage   set usage_date   = null where trim(usage_date)   = '';
update support_tickets set submitted_at = null where trim(submitted_at) = '';
update support_tickets set closed_at    = null where trim(closed_at)    = '';

/* 验证：真NULL 应该从 0 变成 4514 */
select
    count(*)                          as 总订阅,
    sum(end_date is null)             as end_date为NULL,
    sum(end_date is not null)         as end_date有值
from subscriptions;


/* ============================================================================
   第 2 节  日期列 text → date / datetime
   —— 改完之后 is null 判断从此可靠，日期比较不再依赖字典序，索引也能用上
   ============================================================================ */
alter table accounts
    modify signup_date date null;

alter table subscriptions
    modify start_date date null,
    modify end_date   date null;

alter table churn_events
    modify churn_date date null;

alter table feature_usage
    modify usage_date date null;

alter table support_tickets
    modify submitted_at datetime null,
    modify closed_at    datetime null;

/* 验证：类型应该变成 date / datetime */
select table_name, column_name, column_type
from information_schema.columns
where table_schema = 'ravenstack'
  and column_name in ('signup_date', 'start_date', 'end_date',
                      'churn_date', 'usage_date', 'submitted_at', 'closed_at')
order by table_name, ordinal_position;


/* ============================================================================
   第 3 节  清掉旧快照
   —— 下面两张表都是改数据之前建的（10/16 和 9/22），必须重建，
      否则 03/04 读到的还是脏数据
   ============================================================================ */
drop table if exists analysis_feature_daily_clean_v1;
drop table if exists analysis_cohort_2023_v2;


/* ============================================================================
   第 4 节  清洗后的复核（对照体检脚本的 Result 9 / 11 / 17 / 18）
   ============================================================================ */

/* 4-1  subscriptions 时间逻辑（原 结束早于开始 4514，现在应该接近 0） */
select
    count(*)                        as 订阅总数,
    sum(end_date < start_date)      as 结束早于开始,
    sum(end_date is null)           as 未结束订阅,
    sum(start_date is null)         as 开始日为空,
    sum(mrr_amount <= 0)            as MRR非正
from subscriptions;

/* 4-2  月初付费池逐月（对比体检的 Result 16 / 17，账户数应该明显变大） */
with recursive Months as (
    select cast('2023-01-01' as date) as month_date
    union all
    select date_add(month_date, interval 1 month)
    from Months where month_date < '2023-12-01'
)
select
    m.month_date                  as 月份,
    count(distinct s.account_id)  as 月初付费账户数,
    count(*)                      as 月初付费订阅数,
    round(sum(s.mrr_amount), 2)   as 月初MRR
from Months m
join subscriptions s
  on s.is_trial = 'False'
 and s.start_date <= m.month_date
 and (s.end_date is null or s.end_date >= m.month_date)
group by m.month_date
order by m.month_date;
