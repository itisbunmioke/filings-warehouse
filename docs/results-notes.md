# Project 1: measured results

Each value replaces a placeholder. "Read from" says where it came from, so it can be measured again.
Tuning numbers (seconds, MB, partitions, credits per change) live in README.md's tuning table, not here.

| # | Number | Value | Read from | Measured on |
|---|---|---|---|---|
| 1 | Numbers loaded (NUM_RAW) | 39908422 | step17.sql, LOAD_LOG query, NUM_RAW row, `loaded` | 2026-12-15 |
| 2 | Filings loaded (SUB_RAW) | 73377 | step17.sql, LOAD_LOG query, SUB_RAW row, `loaded` | 2026-12-15 |
| 3 | Quarters loaded | 11 | step17.sql, LOAD_LOG query, `quarters` | 2026-12-15 |
| 4 | Rows rejected at load (%) | 0.00 | step17.sql, `rejected_pct` | 2026-12-15 |
| 5 | Versions / facts / revisions | 9054581 / 8853552 / 201029 | step17.sql, versions query | 2026-12-15 |
| 6 | Facts reported more than once that were revised (%) | 5.68 | docs/findings.md, "Percent revised" (query 1 of analyses/findings.sql) | 2026-12-15 |
| 7 | As-of from raw tables: count, sum, seconds, MB | 1364 / 8584379200656.0000 / 2.06 / 720.1 | step17.sql, query A + history query | 2026-12-15 |
| 8 | As-of from the model: count, sum, seconds, MB | 1331 / 8584379200656.0000 / 0.46 / 155.4 | step17.sql, query B + history query | 2026-12-15 |
| 9 | Data tests / unit tests passed | 14 / 2 | dbt build at the end of step 16 (PASS lines) | 2026-12-15 |
| 10 | Backfill: quarters, duration | 10 / 18 min 43 s | Airflow UI, filings_quarterly > Runs | 2026-12-15 |
| 11 | Credits used / monthly quota | 2.50 / 20 | step17.sql, credits query + SHOW RESOURCE MONITORS | 2026-12-15 |

## Notes
- Raw vs model: same sum (8584379200656.0000); the count differs by 33 (raw 1364, model 1331). Those 33 companies' latest report by 30 June 2025 has an empty value; the model drops empty values (int_reported_facts.sql: value is not null), so the raw query counts them and adds nothing to the sum. The model's 1331 is right.
- Revised share: findings.md showed 4.09% (595,205 facts reported more than once, 24,370 revised) from 29 Nov; re-running findings.sql query 1 on 2026-12-15 gave 5.68% (3,319,338 and 188,655), so findings.md was refreshed to the current data.
