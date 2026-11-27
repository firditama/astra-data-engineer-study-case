-- =====================================================================
-- 02_silver.sql
-- Bronze -> Silver: casting tipe data, deduplikasi, flag kualitas data,
-- dan karantina baris yang tidak valid.
-- Prasyarat: tabel bronze.transactions, bronze.customers, bronze.branches
-- sudah dimuat oleh notebook (kolom metadata: _row_num, _source_file, _ingested_at).
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. BRANCHES
--    Tidak ada branch_id duplikat. Cabang INACTIVE TIDAK dibuang,
--    karena transaksi historis masih merujuk ke cabang tersebut.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE silver.branches AS
SELECT
    TRIM(branch_id)                          AS branch_id,
    TRIM(branch_name)                        AS branch_name,
    UPPER(TRIM(region))                      AS region,
    TRIM(city)                               AS city,
    UPPER(TRIM(branch_type))                 AS branch_type,
    UPPER(TRIM(branch_status))               AS branch_status,
    UPPER(TRIM(branch_status)) = 'ACTIVE'    AS is_active,
    TRY_CAST(opening_date AS DATE)           AS opening_date,
    _ingested_at
FROM bronze.branches
QUALIFY ROW_NUMBER() OVER (PARTITION BY TRIM(branch_id) ORDER BY _row_num DESC) = 1;

-- ---------------------------------------------------------------------
-- 2. CUSTOMERS
--    Ada customer_id duplikat (nama sama, kontak/atribut berbeda) dan
--    tidak ada kolom updated_at. Asumsi: baris yang muncul paling akhir
--    di file sumber adalah versi terbaru -> ambil _row_num terbesar.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE silver.customers AS
SELECT
    TRIM(customer_id)                        AS customer_id,
    TRIM(customer_name)                      AS customer_name,
    TRIM(city)                               AS city,
    TRY_CAST(registration_date AS DATE)      AS registration_date,
    UPPER(TRIM(customer_status))             AS customer_status,
    UPPER(TRIM(customer_status)) = 'ACTIVE'  AS is_active,
    UPPER(TRIM(customer_segment))            AS customer_segment,
    LOWER(TRIM(email))                       AS email,
    TRIM(phone_number)                       AS phone_number,
    TRY_CAST(birth_date AS DATE)             AS birth_date,
    TRIM(occupation)                         AS occupation,
    TRIM(income_band)                        AS income_band,
    UPPER(TRIM(kyc_status))                  AS kyc_status,
    _ingested_at
FROM bronze.customers
QUALIFY ROW_NUMBER() OVER (PARTITION BY TRIM(customer_id) ORDER BY _row_num DESC) = 1;

-- Simpan duplikat master data untuk audit (dikirim ke tim pemilik sumber)
CREATE OR REPLACE TABLE silver.customers_duplicates_audit AS
SELECT *
FROM bronze.customers
WHERE TRIM(customer_id) IN (
    SELECT TRIM(customer_id) FROM bronze.customers GROUP BY 1 HAVING COUNT(*) > 1
);

-- ---------------------------------------------------------------------
-- 3. TRANSACTIONS
--    a) Cast tipe data
--    b) Dedup: transaction_id yang sama = update terlambat (late updated
--       record) -> ambil versi dengan updated_at terbaru.
--    c) Flag kualitas data
-- ---------------------------------------------------------------------
CREATE OR REPLACE TEMP TABLE tx_typed AS
SELECT
    TRIM(transaction_id)                         AS transaction_id,
    TRIM(customer_id)                            AS customer_id,
    TRIM(branch_id)                              AS branch_id,
    TRY_CAST(transaction_date AS TIMESTAMP)      AS transaction_ts,
    TRY_CAST(amount AS DECIMAL(18, 2))           AS amount,
    UPPER(TRIM(currency))                        AS currency,
    TRIM(payment_method)                         AS payment_method,
    UPPER(TRIM(transaction_status))              AS transaction_status,
    UPPER(TRIM(channel))                         AS channel,
    UPPER(TRIM(merchant_category))               AS merchant_category,
    UPPER(TRIM(device_type))                     AS device_type,
    UPPER(TRIM(fraud_flag)) = 'Y'                AS fraud_flag,
    NULLIF(TRIM(promo_code), '')                 AS promo_code,
    TRY_CAST(updated_at AS TIMESTAMP)            AS updated_at,
    _row_num,
    _ingested_at
FROM bronze.transactions;

CREATE OR REPLACE TEMP TABLE tx_dedup AS
SELECT *
FROM tx_typed
QUALIFY ROW_NUMBER() OVER (
    PARTITION BY transaction_id
    ORDER BY updated_at DESC, _row_num DESC
) = 1;

CREATE OR REPLACE TEMP TABLE tx_flagged AS
SELECT
    t.*,
    t.amount IS NULL                                 AS dq_amount_null,
    t.amount IS NOT NULL AND t.amount <= 0           AS dq_amount_non_positive,
    c.customer_id IS NULL                            AS dq_orphan_customer,
    b.branch_id IS NULL                              AS dq_orphan_branch,
    b.opening_date IS NOT NULL
        AND CAST(t.transaction_ts AS DATE) < b.opening_date AS dq_before_branch_opening,
    b.is_active = FALSE                              AS dq_inactive_branch
FROM tx_dedup t
LEFT JOIN silver.customers c ON t.customer_id = c.customer_id
LEFT JOIN silver.branches  b ON t.branch_id  = b.branch_id;

-- Karantina: amount kosong / tidak valid TIDAK boleh masuk reporting finansial
CREATE OR REPLACE TABLE silver.transactions_quarantine AS
SELECT
    *,
    CASE
        WHEN dq_amount_null         THEN 'AMOUNT_NULL'
        WHEN dq_amount_non_positive THEN 'AMOUNT_NON_POSITIVE'
    END AS reject_reason
FROM tx_flagged
WHERE dq_amount_null OR dq_amount_non_positive;

-- Transaksi valid. FK yatim TIDAK dibuang (agar total tetap rekonsiliasi
-- dengan sumber), tapi nanti diarahkan ke baris 'UNKNOWN' di dimensi.
CREATE OR REPLACE TABLE silver.transactions AS
SELECT *
FROM tx_flagged
WHERE NOT (dq_amount_null OR dq_amount_non_positive);
