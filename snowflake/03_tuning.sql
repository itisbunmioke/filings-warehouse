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

ALTER SESSION SET QUERY_TAG = 'tune-1-rewrite';

-- Q1b, the same as-of question as one range predicate on the table
SELECT COUNT(*), SUM(value) FROM FCT_FACT_VERSIONS
WHERE tag = 'Revenues' AND period_end = '2024-12-31' AND qtrs = 4 AND uom = 'USD'
  AND known_from <= '2025-06-30'::timestamp_ntz AND '2025-06-30'::timestamp_ntz < known_to;

-- Q3b, the lean lookup: only the columns you need, and the filter column left bare
SELECT cik, period_end, qtrs, value, known_from, known_to FROM FCT_FACT_VERSIONS
WHERE period_end BETWEEN '2024-01-01' AND '2024-12-31' AND tag = 'Revenues';

ALTER SESSION SET QUERY_TAG = 'tune-2-sorted';
-- then rerun Q1, Q1b, Q3 and Q3b from above, twice each

-- Shown, not run: what a real clustering key would look like on a table big enough to need one.
-- It switches on Automatic Clustering, a background service billed in credits.
-- ALTER TABLE FCT_FACT_VERSIONS CLUSTER BY (period_end, tag);
-- In dbt the same thing is the model config cluster_by=['period_end', 'tag'].



ALTER SESSION SET QUERY_TAG = 'tune-3-cold';
ALTER WAREHOUSE FIN_WH SUSPEND;     -- empties the warehouse cache; the next query wakes it
-- paste Q2 here and run it: cold
-- Q2, the revisions analysis (query 2 of analyses/findings.sql)
SELECT tag, COUNT(*) AS revisions, ROUND(100 * MEDIAN(ABS(relative_change)), 2) AS median_percent_change
FROM FCT_REVISIONS WHERE uom = 'USD' AND old_value <> 0
GROUP BY tag HAVING COUNT(*) >= 200 ORDER BY revisions DESC LIMIT 15;

ALTER SESSION SET QUERY_TAG = 'tune-3-warm';
-- paste Q2 here and run it: warm
-- Q2, the revisions analysis (query 2 of analyses/findings.sql)
SELECT tag, COUNT(*) AS revisions, ROUND(100 * MEDIAN(ABS(relative_change)), 2) AS median_percent_change
FROM FCT_REVISIONS WHERE uom = 'USD' AND old_value <> 0
GROUP BY tag HAVING COUNT(*) >= 200 ORDER BY revisions DESC LIMIT 15;

ALTER SESSION SET USE_CACHED_RESULT = TRUE;
ALTER SESSION SET QUERY_TAG = 'tune-3-result-cache';
-- paste Q2 here and run it twice: the second run is answered from the result cache
-- Q2, the revisions analysis (query 2 of analyses/findings.sql)
SELECT tag, COUNT(*) AS revisions, ROUND(100 * MEDIAN(ABS(relative_change)), 2) AS median_percent_change
FROM FCT_REVISIONS WHERE uom = 'USD' AND old_value <> 0
GROUP BY tag HAVING COUNT(*) >= 200 ORDER BY revisions DESC LIMIT 15;

ALTER SESSION SET USE_CACHED_RESULT = FALSE;   -- back to fair timing


-- In 03_tuning.sql: select from here down to the end of Q2 (pasted in) and run that twice
USE ROLE FIN_PIPELINE;
USE WAREHOUSE FIN_WH;          -- without this line Q2 may run on COMPUTE_WH, which is not the one you resized
USE SCHEMA FIN.ANALYTICS_MARTS;
ALTER SESSION SET USE_CACHED_RESULT = FALSE;
ALTER SESSION SET QUERY_TAG = 'tune-4-small';
-- paste Q2 here
-- Q2, the revisions analysis (query 2 of analyses/findings.sql)
SELECT tag, COUNT(*) AS revisions, ROUND(100 * MEDIAN(ABS(relative_change)), 2) AS median_percent_change
FROM FCT_REVISIONS WHERE uom = 'USD' AND old_value <> 0
GROUP BY tag HAVING COUNT(*) >= 200 ORDER BY revisions DESC LIMIT 15;

-- Then select only these last three lines and run them together:
-- back to X-Small straight away, then confirm size and auto-suspend
USE ROLE ACCOUNTADMIN;
ALTER WAREHOUSE FIN_WH SET WAREHOUSE_SIZE = 'XSMALL';
SHOW WAREHOUSES LIKE 'FIN_WH';


-- Select this whole block (with Q1 pasted in) and run it
USE ROLE FIN_PIPELINE;
USE WAREHOUSE FIN_WH;
USE SCHEMA FIN.ANALYTICS_MARTS;
ALTER SESSION SET USE_CACHED_RESULT = FALSE;
ALTER SESSION SET QUERY_TAG = 'tune-5-view';
-- paste Q1 here and run it twice
-- Q1, the as-of query (the same as query B in "Measure it")
SELECT COUNT(*), SUM(value) FROM TABLE(FACTS_AS_OF('2025-06-30'::timestamp_ntz))
WHERE tag = 'Revenues' AND period_end = '2024-12-31' AND qtrs = 4 AND uom = 'USD';