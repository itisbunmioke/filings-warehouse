# SEC Filings Warehouse

A bitemporal warehouse of company financial statements that answers "what was known on this date?", built on **Airflow, Snowflake and dbt**.

## The problem

Bank of America first reported full-year 2024 revenue of $101,887,000,000 in a filing accepted on 25 February 2025, and a year later reported the same period as $105,856,000,000. A warehouse that keeps only the latest value would hand a model tested on mid-2025 the second number, which nobody knew at the time.

Companies often re-report past periods, and the numbers change. A warehouse that keeps only the latest value quietly rewrites history, so anyone testing a model on 2025 would be using numbers nobody knew in 2025. This warehouse keeps every version of every reported number, records when each version became known, and can answer "what did we know on this date?" for any past moment.

![Two versions of one fact](docs/bofa-two-versions.png)

One query gives the view from any date:

```sql
SELECT * FROM TABLE(FIN.ANALYTICS_MARTS.FACTS_AS_OF('2025-06-30'::timestamp_ntz))
WHERE tag = 'Revenues' AND period_end = '2024-12-31' AND qtrs = 4 AND uom = 'USD';
```

The data is the SEC's public [Financial Statement Data Sets](https://www.sec.gov/dera/data/financial-statement-data-sets), published quarterly.

## Architecture

![Architecture](docs/architecture.png)

- **SEC website:** the quarterly zip files, the only source.
- **Airflow** (`filings_quarterly`): schedules each quarter's load, then the dbt build, with retries and one run at a time.
- **Snowflake RAW:** `SUB_RAW` and `NUM_RAW` hold the files as loaded, and `LOAD_LOG` records every load; Snowflake because storage and compute are separate and a small warehouse suspends when idle.
- **dbt:** turns raw text into typed, tested models; every rule is SQL with a test beside it.
- **As-of queries:** `facts_as_of(ts)` answers any past date in two lines instead of a twenty-line hand query.
- **GitHub Actions:** lints the Python, parses the dbt project and runs the unit tests on every push.

### Modelling

- Staging types the raw text, keeps one row per filing and one row per documented key (the source contains a few duplicates under that key), and stamps every number with the SEC acceptance time of its filing.
- `int_reported_facts` keeps company-wide figures from 10-K and 10-Q reports and their amendments.
- `fct_fact_versions` is the core. It keeps every distinct value of each fact (company, concept, period, unit), with `known_from` (the filing's acceptance time) and `known_to` (when the next version arrived, or 9999-12-31). Re-reports that repeat the previous value are dropped. A correction that is later undone is still recorded.
- `facts_as_of(ts)` returns exactly what was known at any moment.
- `fct_revisions` lists every change with its old value, new value and relative size.

![dbt lineage](docs/lineage.png)

### Testing

- **Data tests** check the promises of the design: one latest version per fact, versions that chain with no gaps or overlaps, `facts_as_of()` far in the future equal to the latest versions, and no loaded quarter losing more than 0.05% of its rows. Schema tests cover keys, valid intervals, form types and the link to `dim_company`.
- **Unit tests** feed hand-made rows to the versioning logic, for example 100, 100, 120 must give two versions, and 50, 55, 50 must give three.
- `dbt build` runs models and tests together, so a quarter that breaks an invariant fails the Airflow run instead of reaching the marts.

### Orchestration

`filings_quarterly` runs at 06:00 UTC on the 15th of January, April, July and October and loads the quarter that just ended. A `quarter` parameter loads any quarter by hand. Catch-up is off (history is loaded with a deliberate backfill), only one run is active at a time, and failed tasks retry twice, 10 minutes apart.

![Airflow backfill](docs/airflow-grid-backfill.png)

### Security and cost

- The pipeline signs in as a Snowflake service user with key-pair authentication. It has no password, and its role owns one database only.
- dbt uses the same role and key, never a personal login.
- The extra-small warehouse suspends after 60 idle seconds, and a resource monitor suspends it at 20 credits a month.
- `.env`, key files and local settings have been in `.gitignore` since the first commit.
- CI signs in as its own service user, `FIN_CI_SVC`, whose role reads the two raw tables and builds only in its own CI schemas; reading the real marts or deleting a raw row is refused.

## What it handles

- **Reruns:** each quarter is deleted and reloaded inside one transaction, so loading the same quarter twice never duplicates rows.
- **Bad data:** file rows are reconciled against loaded rows in `LOAD_LOG`, and the whole quarter is rolled back if more than 0.05% of rows are rejected; after the load, fourteen data tests run, and a failed test fails the Airflow run before the marts change.
- **Change in the source:** the loader checks that every column it needs is in the file header and selects columns by name, so a reordered or wider file still loads and a missing column fails loudly.
- **Failure:** a task that dies halfway leaves the previous state, because the load commits only as a whole; Airflow retries twice, 10 minutes apart.

## Results (measured)

Measured on 15 December 2026; sources in [`docs/results-notes.md`](docs/results-notes.md) and [`metrics.json`](metrics.json).

| Measure | Value |
|---|---:|
| Numbers loaded (`NUM_RAW`) | 39,908,422 |
| Filings loaded (`SUB_RAW`) | 73,377 |
| Quarters loaded | 11 (2024 Q1 to 2026 Q3) |
| Rows rejected at load | 0.00% |
| Versions / facts / revisions | 9,054,581 / 8,853,552 / 201,029 |
| Facts reported more than once that changed value | 5.68% (188,655 of 3,319,338) |
| As-of question from raw tables | 2.06 s, 720.1 MB scanned |
| Same question through the model | 0.46 s, 155.4 MB scanned, same total |
| Data tests / unit tests passing | 14 / 2 |
| Backfill of 10 quarters | 18 min 43 s |
| Credits used, whole project | 2.6 of a 20-credit monthly limit |

- The most revised concepts are basic and diluted earnings per share (4,963 and 4,880 revisions).
- Full-year 2024 revenue as known on 30 June 2025, compared with the latest figure, moved by up to 248% for a single company. That gap is the look-ahead bias a backtest would silently carry.
- The raw query counts 33 more companies than the model (1,364 against 1,331) with the same total: their latest report has an empty value, which the model leaves out.

Queries and full tables: [`docs/findings.md`](docs/findings.md) and [`include/dbt/filings/analyses/findings.sql`](include/dbt/filings/analyses/findings.sql). CI catching a planted ordering bug: [`docs/ci-red-unit-test.png`](docs/ci-red-unit-test.png).

While the Snowflake trial was live, CI ran the dbt unit tests in Snowflake as `FIN_CI_SVC` on every push; [the last such run](https://github.com/itisbunmioke/filings-warehouse/actions/runs/49659896834) passed. Since the trial ended, CI runs lint and dbt parse only.

### Cost and query tuning (measured, X-Small warehouse unless stated, result cache off)

| Change | Query | Seconds | MB scanned | Partitions scanned / total | Est. credits |
|---|---|---|---|---|---|
| Baseline | Q1 as-of (function) | 0.14 | 139.3 | 16 / 16 | 0.00004 |
| 1. Lean columns, bare filter column | Q3 → Q3b lookup | 0.31 → 0.24 | 337.7 → 150.6 | 16 / 16 → 16 / 16 | 0.00009 → 0.00007 |
| 2. Rows sorted on build (period_end, tag) | Q1 as-of | 0.14 → 0.29 | 139.3 → 10.1 | 16 / 16 → 2 / 16 | 0.00004 → 0.00008 |
| 3. Cold → warm → result cache | Q2 revisions | 0.53 → 0.15 → 0.04 | 8.8 → 5.1 → 0 | 8 / 8 → 8 / 8 → 0 / 0 | 0.00015 → 0.00004 → 0 |
| 4. X-Small → Small | fct_fact_versions build | 13.9 → 10.8 | n/a | n/a | 0.0039 → 0.0060 |
| 4. X-Small → Small | Q2 revisions | 0.15 → 0.25 | 5.1 → 5.1 | 8 / 8 → 8 / 8 | 0.00004 → 0.00014 |
| 5. Table → view | Q1 as-of | 0.29 → 5.16 | 10.1 → 273.5 | 2 / 16 → 16 / 16 | 0.00008 → 0.00143 |

No clustering key: the version table is 275 MB in 16 micro-partitions; the sorted rebuild gives the same pruning at no background cost.
Credits used by the whole project so far: 2.50 (resource monitor: 20 a month, suspend at 100%).

## Run it yourself

You need Docker, the [Astro CLI](https://www.astronomer.io/docs/astro/cli/overview) and a Snowflake account.

1. In Snowflake, run `snowflake/01_setup.sql` as ACCOUNTADMIN. It creates the warehouse, resource monitor, pipeline role, database and service user.
2. Create an RSA key pair, keep the private key outside Git, and register the public key with `snowflake/02_key.sql`.
3. Run `snowflake/02_raw.sql` to create the raw tables and the load log.
4. Put the private key in `include/keys/` (ignored by Git) and create a `.env` file with:
   - `SNOWFLAKE_ACCOUNT` and `SNOWFLAKE_USER`
   - `SNOWFLAKE_PRIVATE_KEY_PATH`, the key's path inside the container, for example `/usr/local/airflow/include/keys/rsa_key.p8`
   - `SEC_USER_AGENT`, your name and email address. The SEC refuses downloads without it, and the loader stops with a clear message if it is missing.
5. Start Airflow with `astro dev start`, open http://localhost:8080 and trigger `filings_quarterly`, optionally with `quarter` set to a value such as `2025q1`.
6. Optional, for CI: run `snowflake/06_ci_role.sql`, register a second key on `FIN_CI_SVC`, and store `SNOWFLAKE_PRIVATE_KEY`, `SNOWFLAKE_ACCOUNT` and the variable `SNOWFLAKE_LIVE=true` in the repository's Actions settings.

### Repository layout

```
dags/filings_quarterly.py        Airflow DAG: load_raw, then dbt_build
include/load_quarter.py          quarter loader
include/dbt/filings/             dbt project (models, tests, analyses)
snowflake/                       setup, tuning, cost, metrics-role and CI-role scripts
docs/                            findings, measured results and pictures
Dockerfile                       Airflow image with dbt in its own virtual environment
```

## What I would do next

- `fct_fact_versions` is rebuilt in full on every run; at larger scale it should be incremental by fact key.
- Only company-wide 10-K and 10-Q numbers are modelled, not segment breakdowns or other forms.
- The SEC does not document the time zone of its acceptance time, so `known_from` is taken as given.
- Revisions are not classified by cause (restatement, reclassification, error fix).
- Next project: the same ideas on an AWS data lake (S3, Glue, Athena, Apache Iceberg, Terraform).
