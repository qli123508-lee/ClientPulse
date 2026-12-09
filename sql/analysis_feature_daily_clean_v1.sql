use ravenstack;

create table analysis_feature_daily_clean_v1 as

select
    cast(
        s.account_id as char(64)
    ) as account_id,

    cast(
        f.feature_name as char(100)
    ) as feature_name,

	cast(
		f.usage_date as date
) as usage_date,

    sum(f.usage_count)
        as usage_count,

    count(*)
        as 原始功能记录数

from feature_usage f

join subscriptions s
    on s.subscription_id = f.subscription_id

join accounts a
    on a.account_id = s.account_id

/* 排除注册前的不合理功能记录 */
where f.usage_date >= a.signup_date

group by
    s.account_id,
    f.feature_name,
    f.usage_date;
    
    
alter table analysis_feature_daily_clean_v1
    modify column usage_date date not null;
    
alter table analysis_feature_daily_clean_v1
    add index idx_feature_lookup (
        account_id,
        feature_name,
        usage_date
    );
    
show columns
from analysis_feature_daily_clean_v1;

show index
from analysis_feature_daily_clean_v1;

select
    count(*) as 聚合后功能日记录数,

    sum(原始功能记录数)
        as 清洗后原始记录数,

    count(distinct account_id)
        as 账户数,

    count(distinct feature_name)
        as 功能数,

    min(usage_date) as 最早功能日期,
    max(usage_date) as 最晚功能日期

from analysis_feature_daily_clean_v1;