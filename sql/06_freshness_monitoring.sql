-- =====================================================================
-- 06_freshness_monitoring.sql
-- Monitoring data freshness (jawaban Incident 4).
-- Membedakan:
--   SOURCE_DELAY      -> data terbaru dari sumber sudah lama (file tidak datang)
--   PIPELINE_FAILURE  -> run terakhir pipeline gagal / tidak jalan
-- Parameter: $as_of (waktu pengecekan), $sla_hours (mis. 26 jam)
-- =====================================================================

WITH last_success AS (
    SELECT MAX(finished_at) AS last_success_at
    FROM ops.pipeline_run_log
    WHERE status = 'SUCCESS'
),
last_run AS (
    SELECT status AS last_run_status, finished_at AS last_run_at, error_message
    FROM ops.pipeline_run_log
    ORDER BY finished_at DESC
    LIMIT 1
),
source_freshness AS (
    SELECT MAX(TRY_CAST(updated_at AS TIMESTAMP)) AS max_source_updated_at,
           MAX(_ingested_at)                      AS last_file_ingested_at
    FROM bronze.transactions
),
target_freshness AS (
    SELECT MAX(updated_at) AS max_fact_updated_at,
           MAX(loaded_at)  AS last_fact_loaded_at
    FROM gold.fact_transactions
)
SELECT
    CAST($as_of AS TIMESTAMP)                                                   AS checked_at,
    s.max_source_updated_at,
    s.last_file_ingested_at,
    t.max_fact_updated_at,
    ls.last_success_at,
    lr.last_run_status,
    DATE_DIFF('hour', t.max_fact_updated_at, CAST($as_of AS TIMESTAMP))        AS data_lag_hours,
    DATE_DIFF('hour', s.max_source_updated_at, t.max_fact_updated_at)          AS source_vs_target_gap_hours,
    CASE
        WHEN lr.last_run_status = 'FAILED'
            THEN 'PIPELINE_FAILURE'
        WHEN DATE_DIFF('hour', s.last_file_ingested_at, CAST($as_of AS TIMESTAMP)) > $sla_hours
            THEN 'SOURCE_DELAY'
        WHEN s.max_source_updated_at > t.max_fact_updated_at
            THEN 'PIPELINE_LAGGING'
        WHEN DATE_DIFF('hour', t.max_fact_updated_at, CAST($as_of AS TIMESTAMP)) > $sla_hours
            THEN 'STALE_DATA'
        ELSE 'FRESH'
    END AS freshness_status
FROM source_freshness s, target_freshness t, last_success ls, last_run lr;
