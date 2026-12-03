USE ROLE FIN_PIPELINE;
USE WAREHOUSE FIN_WH;
USE SCHEMA FIN.ANALYTICS_MARTS;

-- How big are the tables you are tuning?
SELECT table_name, row_count, ROUND(bytes / POWER(1024, 2)) AS mb
FROM FIN.INFORMATION_SCHEMA.TABLES
WHERE table_schema = 'ANALYTICS_MARTS' AND table_name IN ('FCT_FACT_VERSIONS', 'FCT_REVISIONS');

-- How well are the rows ordered for the as-of filters? Works on a table with no clustering key.
-- average_depth near 1 = each value sits in very few partitions; near total_partition_count = in all of them.
SELECT SYSTEM$CLUSTERING_INFORMATION('FCT_FACT_VERSIONS', '(period_end, tag)');

-- Fair timing: never answer from the result cache in this experiment (15c turns it back on once)
ALTER SESSION SET USE_CACHED_RESULT = FALSE;
ALTER SESSION SET QUERY_TAG = 'tune-0-baseline';

-- Q1, the as-of query (the same as query B in "Measure it")
SELECT COUNT(*), SUM(value) FROM TABLE(FACTS_AS_OF('2025-06-30'::timestamp_ntz))
WHERE tag = 'Revenues' AND period_end = '2024-12-31' AND qtrs = 4 AND uom = 'USD';

-- Q2, the revisions analysis (query 2 of analyses/findings.sql)
SELECT tag, COUNT(*) AS revisions, ROUND(100 * MEDIAN(ABS(relative_change)), 2) AS median_percent_change
FROM FCT_REVISIONS WHERE uom = 'USD' AND old_value <> 0
GROUP BY tag HAVING COUNT(*) >= 200 ORDER BY revisions DESC LIMIT 15;

-- Q3, a lazy lookup: every column, and a function wrapped around the filter column
SELECT * FROM FCT_FACT_VERSIONS WHERE YEAR(period_end) = 2024 AND tag = 'Revenues';

-- Read the numbers straight away. This function sees your queries from every session (last 7 days)
-- but has no partition or spill columns; you get those in step 16. Times are in milliseconds.
SELECT query_tag, LEFT(query_text, 45) AS query_start,
       ROUND(total_elapsed_time / 1000, 2) AS seconds,
       ROUND(queued_provisioning_time / 1000, 2) AS startup_seconds,
       ROUND(bytes_scanned / POWER(1024, 2), 1) AS mb_scanned,
       warehouse_size
FROM TABLE(FIN.INFORMATION_SCHEMA.QUERY_HISTORY_BY_USER(RESULT_LIMIT => 1000))
WHERE query_tag LIKE 'tune-%' AND query_type = 'SELECT'
  AND query_text NOT ILIKE '%query_history%'      -- leave out this history query itself
ORDER BY start_time;