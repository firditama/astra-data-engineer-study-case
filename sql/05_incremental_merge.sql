-- =====================================================================
-- 05_incremental_merge.sql
-- Pola incremental load yang aman (jawaban Incident 1):
--   - Watermark disimpan di ops.watermark (bukan "jam jalan pipeline")
--   - Lookback window: ambil ulang data dengan updated_at >= watermark - N hari
--     -> menangkap late-arriving data & record yang diupdate terlambat
--   - Dedup di dalam batch (QUALIFY ROW_NUMBER)
--   - Upsert idempotent (ON CONFLICT) -> retry tidak membuat duplikat
--   - Watermark hanya dimajukan SETELAH load sukses
--
-- Parameter: $lookback_days (mis. 3)
-- Sumber batch: bronze.transactions_batch (file harian terbaru)
-- =====================================================================

-- 1. Tentukan batas bawah batch berdasarkan watermark - lookback
CREATE OR REPLACE TEMP TABLE batch_window AS
SELECT
    COALESCE(MAX(last_updated_at), TIMESTAMP '1900-01-01')
        - TO_DAYS(CAST($lookback_days AS INTEGER)) AS lower_bound
FROM ops.watermark
WHERE table_name = 'gold.fact_transactions';

-- 2. Ambil batch, cast, dan dedup di dalam batch
CREATE OR REPLACE TEMP TABLE stg_tx_batch AS
SELECT
    TRIM(transaction_id)                      AS transaction_id,
    TRIM(customer_id)                         AS customer_id,
    TRIM(branch_id)                           AS branch_id,
    TRY_CAST(transaction_date AS TIMESTAMP)   AS transaction_ts,
    TRY_CAST(amount AS DECIMAL(18, 2))        AS amount,
    UPPER(TRIM(currency))                     AS currency,
    TRIM(payment_method)                      AS payment_method,
    UPPER(TRIM(transaction_status))           AS transaction_status,
    UPPER(TRIM(channel))                      AS channel,
    UPPER(TRIM(merchant_category))            AS merchant_category,
    UPPER(TRIM(device_type))                  AS device_type,
    UPPER(TRIM(fraud_flag)) = 'Y'             AS fraud_flag,
    NULLIF(TRIM(promo_code), '')              AS promo_code,
    TRY_CAST(updated_at AS TIMESTAMP)         AS updated_at
FROM bronze.transactions_batch
WHERE TRY_CAST(updated_at AS TIMESTAMP) >= (SELECT lower_bound FROM batch_window)
QUALIFY ROW_NUMBER() OVER (
    PARTITION BY TRIM(transaction_id)
    ORDER BY TRY_CAST(updated_at AS TIMESTAMP) DESC, _row_num DESC
) = 1;

-- 3. Upsert ke fact (hanya baris valid; yang invalid masuk quarantine)
INSERT INTO gold.fact_transactions
SELECT
    s.transaction_id,
    COALESCE(c.customer_id, 'UNKNOWN'),
    COALESCE(b.branch_id, 'UNKNOWN'),
    s.transaction_ts,
    CAST(s.transaction_ts AS DATE),
    s.amount, s.currency, s.payment_method, s.transaction_status, s.channel,
    s.merchant_category, s.device_type, s.fraud_flag, s.promo_code,
    s.customer_id, s.branch_id,
    c.customer_id IS NULL, b.branch_id IS NULL,
    s.updated_at,
    CURRENT_TIMESTAMP
FROM stg_tx_batch s
LEFT JOIN gold.dim_customer c ON s.customer_id = c.customer_id AND NOT c.is_unknown_member
LEFT JOIN gold.dim_branch   b ON s.branch_id   = b.branch_id   AND NOT b.is_unknown_member
WHERE s.amount IS NOT NULL AND s.amount > 0
ON CONFLICT (transaction_id) DO UPDATE SET
    customer_id        = EXCLUDED.customer_id,
    branch_id          = EXCLUDED.branch_id,
    transaction_ts     = EXCLUDED.transaction_ts,
    transaction_date   = EXCLUDED.transaction_date,
    amount             = EXCLUDED.amount,
    currency           = EXCLUDED.currency,
    payment_method     = EXCLUDED.payment_method,
    transaction_status = EXCLUDED.transaction_status,
    channel            = EXCLUDED.channel,
    merchant_category  = EXCLUDED.merchant_category,
    device_type        = EXCLUDED.device_type,
    fraud_flag         = EXCLUDED.fraud_flag,
    promo_code         = EXCLUDED.promo_code,
    source_customer_id = EXCLUDED.source_customer_id,
    source_branch_id   = EXCLUDED.source_branch_id,
    is_orphan_customer = EXCLUDED.is_orphan_customer,
    is_orphan_branch   = EXCLUDED.is_orphan_branch,
    updated_at         = EXCLUDED.updated_at,
    loaded_at          = EXCLUDED.loaded_at
WHERE EXCLUDED.updated_at >= gold.fact_transactions.updated_at;

-- 4. Majukan watermark (hanya dieksekusi jika langkah di atas sukses)
INSERT INTO ops.watermark (table_name, last_updated_at, last_run_at)
SELECT 'gold.fact_transactions', MAX(updated_at), CURRENT_TIMESTAMP
FROM gold.fact_transactions
ON CONFLICT (table_name) DO UPDATE SET
    last_updated_at = EXCLUDED.last_updated_at,
    last_run_at     = EXCLUDED.last_run_at;
