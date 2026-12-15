# Findings: eleven quarters loaded (2024q1 to 2026q3)

Queries: [`include/dbt/filings/analyses/findings.sql`](../include/dbt/filings/analyses/findings.sql), run against the marts.

## 1. How common are revisions?

| Measure | Value |
|---|---:|
| Facts reported more than once | 3,319,338 |
| Facts whose value changed | 188,655 |
| Share revised | 5.68% |

## 2. Most revised concepts (top 5)

| Concept (XBRL tag) | Revisions | Median change |
|---|---:|---:|
| EarningsPerShareBasic | 4,963 | 300.80% |
| EarningsPerShareDiluted | 4,880 | 200.00% |
| OperatingIncomeLoss | 4,573 | 13.52% |
| StockholdersEquity | 4,502 | 1.57% |
| NetIncomeLoss | 4,272 | 5.96% |

## 3. Look-ahead bias: full-year 2024 revenue, as known on 30 June 2025 vs now (top 5 by size of change)

| Company | Known on 30 Jun 2025 (USD) | Known now (USD) | Change |
|---|---:|---:|---:|
| American Bitcoin Corp. | 20,539,000 | 71,537,000 | +248.30% |
| Sow Good Inc. | 31,992,511 | 0 | -100.00% |
| Sentinel Holdings Ltd. | 4,605,338 | 0 | -100.00% |
| Tiptree Inc. | 2,042,854,000 | 1,520,000 | -99.93% |
| Rythm, Inc. | 9,680,000 | 18,000 | -99.81% |

The as-of value comes from `facts_as_of('2025-06-30')` and the current value from the latest version in `fct_fact_versions`. Changes this large are not all restatements: some come from a company later reporting a different revenue line under the same tag, or a narrower scope. Checking each against the original filings is the next step before drawing conclusions about any single company.
