"""Write metrics.json: the numbers your resume and README quote, each read from Snowflake or from dbt's own record.

Usage inside the Airflow container:  python include/write_metrics.py
It writes include/metrics.json (the include folder is shared with your PC); step 17 then moves it to the project root.
A number it cannot measure is left out and printed as NOT MEASURED. It never writes a guess or a default.
"""
import json
import os
import sys
from datetime import datetime
from decimal import ROUND_HALF_UP, Decimal
from pathlib import Path

import snowflake.connector

HERE = Path(__file__).resolve().parent                                   # /usr/local/airflow/include
OUT = HERE / "metrics.json"
RUN_RESULTS = HERE / "dbt" / "filings" / "target" / "run_results.json"   # dbt's record of its last command

KEYS = ["facts_millions", "quarters_loaded", "revised_pct", "data_tests", "rejected_pct",
        "asof_partitions_before", "asof_partitions_after", "asof_seconds_before", "asof_seconds_after",
        "credits_total"]
LOAD_KEYS = ["facts_millions", "quarters_loaded", "rejected_pct"]
ASOF_KEYS = ["asof_partitions_before", "asof_partitions_after", "asof_seconds_before", "asof_seconds_after"]

# Query 1 of analyses/findings.sql (step 11), returning the two counts so the percentage is rounded only once
REVISED_SQL = """
WITH reported AS (
    SELECT cik, tag, period_end, qtrs, uom, COUNT(*) AS times_reported
    FROM FIN.ANALYTICS_STAGING.INT_REPORTED_FACTS GROUP BY 1, 2, 3, 4, 5
), versioned AS (
    SELECT cik, tag, period_end, qtrs, uom, MAX(version_number) AS versions
    FROM FIN.ANALYTICS_MARTS.FCT_FACT_VERSIONS GROUP BY 1, 2, 3, 4, 5
)
SELECT COUNT(*)                 AS facts_reported_more_than_once,
       COUNT_IF(v.versions > 1) AS facts_revised
FROM reported r JOIN versioned v USING (cik, tag, period_end, qtrs, uom)
WHERE r.times_reported > 1
"""

# Q1 of step 15 (the as-of query through FACTS_AS_OF): the last run tagged tune-2-sorted, and the last
# run tagged tune-0-baseline made before the first sorted run, so "before" really is before the change
ASOF_SQL = """
WITH q1 AS (
    SELECT query_tag, start_time, partitions_scanned, total_elapsed_time
    FROM SNOWFLAKE.ACCOUNT_USAGE.QUERY_HISTORY
    WHERE query_tag IN ('tune-0-baseline', 'tune-2-sorted')
      AND query_type = 'SELECT' AND execution_status = 'SUCCESS' AND warehouse_name = 'FIN_WH'
      AND query_text ILIKE '%FACTS_AS_OF(%'
)
SELECT query_tag, partitions_scanned, total_elapsed_time FROM q1
WHERE query_tag = 'tune-2-sorted'
   OR start_time < (SELECT MIN(start_time) FROM q1 WHERE query_tag = 'tune-2-sorted')
QUALIFY ROW_NUMBER() OVER (PARTITION BY query_tag ORDER BY start_time DESC) = 1
"""

# The last query of step 17
CREDITS_SQL = """
SELECT ROUND(SUM(credits_used), 2) AS credits
FROM SNOWFLAKE.ACCOUNT_USAGE.WAREHOUSE_METERING_HISTORY WHERE warehouse_name = 'FIN_WH'
"""

values = {}


def rounded(number, places):
    """Round half up for display (41.35 becomes 41.4), as a plain JSON number."""
    return float(Decimal(str(number)).quantize(Decimal(1).scaleb(-places), rounding=ROUND_HALF_UP))


def not_measured(keys, why):
    for key in keys:
        if key not in values:
            print(f"NOT MEASURED: {key} ({why})")


def connect():
    # The same login as include/load_quarter.py (the key is read as text there too). Nothing secret is printed.
    return snowflake.connector.connect(
        account=os.environ["SNOWFLAKE_ACCOUNT"],
        user=os.environ["SNOWFLAKE_USER"],
        authenticator="SNOWFLAKE_JWT",
        private_key=Path(os.environ["SNOWFLAKE_PRIVATE_KEY_PATH"]).read_text(),
        role="FIN_PIPELINE", warehouse="FIN_WH", database="FIN",
    )


def from_load_log(cur):
    """The loader's own record (step 5): numbers loaded, quarters, and the share of rows rejected."""
    cur.execute("""
        SELECT SUM(loaded_rows), COUNT(DISTINCT source_quarter)
        FROM FIN.RAW.LOAD_LOG WHERE table_name = 'NUM_RAW'""")
    numbers, quarters = cur.fetchone()
    if not quarters:
        return not_measured(LOAD_KEYS, "LOAD_LOG has no NUM_RAW rows; the loads in steps 6 to 14 have not run")
    values["facts_millions"] = rounded(Decimal(numbers) / 1_000_000, 1)
    values["quarters_loaded"] = int(quarters)
    cur.execute("SELECT SUM(rejected_rows), SUM(file_rows) FROM FIN.RAW.LOAD_LOG")
    rejected, file_rows = cur.fetchone()
    values["rejected_pct"] = rounded(Decimal(100) * Decimal(rejected) / Decimal(file_rows), 2)


def from_findings(cur):
    cur.execute(REVISED_SQL)
    repeated, revised = cur.fetchone()
    if not repeated:
        return not_measured(["revised_pct"], "no fact has been reported twice yet; run the backfill in step 14")
    values["revised_pct"] = rounded(Decimal(100) * Decimal(revised) / Decimal(repeated), 1)


def from_dbt_build():
    """Data tests that passed in the last full dbt build (the PASS lines you counted in step 12)."""
    if not RUN_RESULTS.exists():
        return not_measured(["data_tests"], "no target/run_results.json; run dbt build --profiles-dir . first")
    run = json.loads(RUN_RESULTS.read_text(encoding="utf-8"))
    args = run.get("args", {})
    if args.get("which") != "build" or args.get("select") or args.get("exclude"):
        return not_measured(["data_tests"], f"dbt's last command was '{args.get('which')}' or only part of the project, "
                                            "not a full build; run dbt build --profiles-dir . and run this again")
    data = [r for r in run["results"] if r["unique_id"].startswith("test.")]
    unit = [r for r in run["results"] if r["unique_id"].startswith("unit_test.")]
    failing = [r["unique_id"] for r in data + unit if r["status"] != "pass"]
    if failing:
        return not_measured(["data_tests"], f"{len(failing)} tests did not pass in that build, "
                                            f"for example {failing[0]}; fix them and run dbt build again")
    if not data:
        return not_measured(["data_tests"], "the last dbt build ran no data tests")
    values["data_tests"] = len(data)
    print(f"dbt build of {run['metadata']['generated_at']}: {len(data)} data tests and {len(unit)} unit tests passed")


def from_tuning(cur):
    cur.execute(ASOF_SQL)
    runs = {tag: (partitions, ms) for tag, partitions, ms in cur.fetchall()}
    before, after = runs.get("tune-0-baseline"), runs.get("tune-2-sorted")
    if not before or not after or None in before + after:
        return not_measured(ASOF_KEYS, f"QUERY_HISTORY has usable Q1 runs for {sorted(runs) or 'neither tag'}; "
                                       "it needs tune-0-baseline and tune-2-sorted from step 15")
    values["asof_partitions_before"] = int(before[0])
    values["asof_partitions_after"] = int(after[0])
    values["asof_seconds_before"] = rounded(Decimal(before[1]) / 1000, 2)
    values["asof_seconds_after"] = rounded(Decimal(after[1]) / 1000, 2)
    if after[0] >= before[0]:
        print("CHECK: partitions scanned did not fall for Q1. The numbers are written as measured; "
              "reword that resume line so it says what really happened.")


def from_metering(cur):
    total = cur.execute(CREDITS_SQL).fetchone()[0]
    if total is None:
        return not_measured(["credits_total"], "no metering rows yet; the view lags by up to 3 hours")
    values["credits_total"] = rounded(total, 2)


def measure(keys, work, *args):
    """Run one measurement. If it fails, its keys stay out of the file and the reason is printed."""
    try:
        work(*args)
    except Exception as error:
        not_measured(keys, f"{type(error).__name__}: {' '.join(str(error).split())[:300]}")


def write():
    doc = {
        "project": "p1",
        # The container's clock is UTC; step 17 restamps this with your PC's local time when it moves the file.
        "written_at": datetime.now().isoformat(timespec="seconds"),
        "values": {key: values[key] for key in KEYS if key in values},
        "entered_by_hand": [],      # every number comes from a query or from dbt; none is typed in
    }
    tmp = OUT.with_name(OUT.name + ".tmp")
    tmp.write_text(json.dumps(doc, indent=2) + "\n", encoding="utf-8")
    os.replace(tmp, OUT)            # all or nothing: nobody ever reads a half-written file
    for key, value in doc["values"].items():
        print(f"  {key} = {value}")
    print(f"Wrote {len(doc['values'])} of {len(KEYS)} numbers to {OUT}")


def main():
    measure(["data_tests"], from_dbt_build)
    try:
        conn = connect()
    except Exception as error:
        sys.exit(f"Could not connect to Snowflake, so nothing was written: {type(error).__name__}: {error}")
    try:
        cur = conn.cursor()
        measure(LOAD_KEYS, from_load_log, cur)
        measure(["revised_pct"], from_findings, cur)
        try:
            cur.execute("USE ROLE FIN_MONITOR")      # read-only access to ACCOUNT_USAGE, from 05_metrics_role.sql
        except Exception as error:
            not_measured(ASOF_KEYS + ["credits_total"], f"cannot use role FIN_MONITOR ({type(error).__name__}); "
                                                        "run snowflake/05_metrics_role.sql")
        else:
            measure(ASOF_KEYS, from_tuning, cur)
            measure(["credits_total"], from_metering, cur)
    finally:
        conn.close()
    if not values:
        sys.exit("Nothing could be measured, so nothing was written.")
    write()


if __name__ == "__main__":
    main()
