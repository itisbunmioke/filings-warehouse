USE ROLE ACCOUNTADMIN;
USE WAREHOUSE FIN_WH;          -- a new file starts on COMPUTE_WH; keep every query on the monitored warehouse

-- Every tagged tuning query, with an estimated credit cost (result-cache hits used no warehouse: 0)
SELECT query_tag,
       CASE WHEN query_text ILIKE '%FACTS_AS_OF(%'          THEN 'Q1'
            WHEN query_text ILIKE '%known_from <=%'         THEN 'Q1b'
            WHEN query_text ILIKE '%AS revisions%'          THEN 'Q2'
            WHEN query_text ILIKE '%SELECT cik, period_end%' THEN 'Q3b'
            WHEN query_text ILIKE '%SELECT *%'              THEN 'Q3' END AS query_name,
       warehouse_size,
       ROUND(total_elapsed_time / 1000, 2)                          AS seconds,
       ROUND(bytes_scanned / POWER(1024, 2), 1)                     AS mb_scanned,
       partitions_scanned, partitions_total,
       ROUND(100 * percentage_scanned_from_cache)                   AS percent_from_cache,
       bytes_spilled_to_local_storage + bytes_spilled_to_remote_storage AS bytes_spilled,
       ROUND(total_elapsed_time / 1000 / 3600
             * DECODE(UPPER(REPLACE(warehouse_size, '-', '')), 'XSMALL', 1, 'SMALL', 2, 0), 5) AS est_credits
FROM SNOWFLAKE.ACCOUNT_USAGE.QUERY_HISTORY
WHERE query_tag LIKE 'tune-%' AND query_type = 'SELECT'
  AND query_text NOT ILIKE '%query_history%'      -- the history checks from step 15 are tagged too
  AND start_time > DATEADD('day', -14, CURRENT_TIMESTAMP())
ORDER BY start_time;

-- The dbt builds of the version table: size, time, and whether they spilled
SELECT start_time, warehouse_size, ROUND(total_elapsed_time / 1000, 1) AS seconds,
       bytes_spilled_to_local_storage, bytes_spilled_to_remote_storage
FROM SNOWFLAKE.ACCOUNT_USAGE.QUERY_HISTORY
WHERE user_name = 'FIN_SVC' AND query_type = 'CREATE_TABLE_AS_SELECT'
  AND query_text ILIKE '%fct_fact_versions%'
  AND query_text NOT ILIKE '%fct_revisions%'      -- that model's build reads fct_fact_versions too
  AND query_text NOT ILIKE '%dbt_tmp%'            -- unit tests build a temporary copy, fct_fact_versions__dbt_tmp
  AND start_time > DATEADD('day', -14, CURRENT_TIMESTAMP())
ORDER BY start_time;

-- The spending limit from step 2: quota, used, remaining
SHOW RESOURCE MONITORS LIKE 'FIN_LIMIT';

-- Credits used by the whole project, per day (this view can be up to 3 hours behind)
SELECT TO_DATE(start_time) AS day,
       ROUND(SUM(credits_used), 3)                AS credits,
       ROUND(SUM(credits_used_compute), 3)        AS compute,
       ROUND(SUM(credits_used_cloud_services), 3) AS cloud_services
FROM SNOWFLAKE.ACCOUNT_USAGE.WAREHOUSE_METERING_HISTORY
WHERE warehouse_name = 'FIN_WH'
GROUP BY 1 ORDER BY 1;

-- Today's figure without waiting: the Information Schema function (last 6 months only)
SELECT ROUND(SUM(credits_used), 3) AS credits_last_30_days
FROM TABLE(FIN.INFORMATION_SCHEMA.WAREHOUSE_METERING_HISTORY(
    DATE_RANGE_START => DATEADD('day', -30, CURRENT_DATE()),
    DATE_RANGE_END   => CURRENT_TIMESTAMP(),
    WAREHOUSE_NAME   => 'FIN_WH'));
