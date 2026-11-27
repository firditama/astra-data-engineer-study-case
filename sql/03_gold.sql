-- =====================================================================
-- 03_gold.sql
-- Silver -> Gold: star schema + data mart.
-- Prinsip anti join-duplication (Incident 2):
--   1. Dimensi dijamin UNIK per key (dedup di silver + PRIMARY KEY di gold)
--   2. Cabang INACTIVE tetap ada di dimensi (bukan difilter di join)
--   3. FK yatim diarahkan ke baris 'UNKNOWN' -> pakai INNER JOIN aman,
--      tidak ada transaksi yang hilang dan tidak ada yang berlipat
-- =====================================================================

-- ---------------------------------------------------------------------
-- DIM CUSTOMER (full refresh, kecil)
-- ---------------------------------------------------------------------
DELETE FROM gold.dim_customer;

INSERT INTO gold.dim_customer
SELECT
    customer_id, customer_name, city, registration_date, customer_status,
    customer_segment, occupation, income_band, kyc_status, is_active,
    FALSE AS is_unknown_member,
    CURRENT_TIMESTAMP AS loaded_at
FROM silver.customers
UNION ALL
SELECT 'UNKNOWN', 'Unknown Customer', NULL, NULL, 'UNKNOWN', 'UNKNOWN',
       NULL, NULL, 'UNKNOWN', FALSE, TRUE, CURRENT_TIMESTAMP;

-- ---------------------------------------------------------------------
-- DIM BRANCH
-- ---------------------------------------------------------------------
DELETE FROM gold.dim_branch;

INSERT INTO gold.dim_branch
SELECT
    branch_id, branch_name, region, city, branch_type, branch_status,
    is_active, opening_date,
    FALSE AS is_unknown_member,
    CURRENT_TIMESTAMP AS loaded_at
FROM silver.branches
UNION ALL
SELECT 'UNKNOWN', 'Unknown Branch', 'UNKNOWN', NULL, 'UNKNOWN', 'UNKNOWN',
       FALSE, NULL, TRUE, CURRENT_TIMESTAMP;

-- ---------------------------------------------------------------------
-- FACT TRANSACTIONS
-- Upsert idempotent: jalan berkali-kali (retry) hasilnya tetap sama.
-- Versi lama hanya ditimpa jika updated_at yang baru lebih besar.
-- ---------------------------------------------------------------------
INSERT INTO gold.fact_transactions
SELECT
    t.transaction_id,
    CASE WHEN t.dq_orphan_customer THEN 'UNKNOWN' ELSE t.customer_id END,
    CASE WHEN t.dq_orphan_branch   THEN 'UNKNOWN' ELSE t.branch_id   END,
    t.transaction_ts,
    CAST(t.transaction_ts AS DATE),
    t.amount,
    t.currency,
    t.payment_method,
    t.transaction_status,
    t.channel,
    t.merchant_category,
    t.device_type,
    t.fraud_flag,
    t.promo_code,
    t.customer_id,
    t.branch_id,
    t.dq_orphan_customer,
    t.dq_orphan_branch,
    t.updated_at,
    CURRENT_TIMESTAMP
FROM silver.transactions t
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

-- ---------------------------------------------------------------------
-- DATA MART: ringkasan harian untuk dashboard
-- Catatan: amount TIDAK dijumlahkan lintas currency (IDR & USD dipisah)
-- karena tidak ada tabel kurs di dataset.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE gold.mart_daily_transactions AS
SELECT
    f.transaction_date,
    b.region,
    b.branch_name,
    f.currency,
    f.transaction_status,
    COUNT(*)                         AS trx_count,
    SUM(f.amount)                    AS total_amount,
    SUM(CASE WHEN f.fraud_flag THEN 1 ELSE 0 END) AS fraud_flag_count
FROM gold.fact_transactions f
JOIN gold.dim_branch b ON f.branch_id = b.branch_id   -- aman: dim unik + ada UNKNOWN
GROUP BY ALL;
