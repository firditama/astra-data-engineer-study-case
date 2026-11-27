-- =====================================================================
-- 01_ddl.sql
-- Membuat schema dan tabel untuk arsitektur Medallion:
--   bronze  : data mentah apa adanya + metadata ingestion
--   silver  : data yang sudah dibersihkan, dideduplikasi, dan bertipe benar
--   gold    : star schema (dimensi + fakta) dan data mart untuk reporting
--   ops     : tabel operasional (log pipeline, watermark, hasil data quality)
-- =====================================================================

CREATE SCHEMA IF NOT EXISTS bronze;
CREATE SCHEMA IF NOT EXISTS silver;
CREATE SCHEMA IF NOT EXISTS gold;
CREATE SCHEMA IF NOT EXISTS ops;

-- ---------------------------------------------------------------------
-- GOLD: dimensi & fakta
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS gold.dim_customer (
    customer_id        VARCHAR PRIMARY KEY,   -- natural key, 'UNKNOWN' untuk FK yang tidak valid
    customer_name      VARCHAR,
    city               VARCHAR,
    registration_date  DATE,
    customer_status    VARCHAR,
    customer_segment   VARCHAR,
    occupation         VARCHAR,
    income_band        VARCHAR,
    kyc_status         VARCHAR,
    is_active          BOOLEAN,
    is_unknown_member  BOOLEAN DEFAULT FALSE,
    loaded_at          TIMESTAMP
);

CREATE TABLE IF NOT EXISTS gold.dim_branch (
    branch_id          VARCHAR PRIMARY KEY,   -- 'UNKNOWN' untuk FK yang tidak valid
    branch_name        VARCHAR,
    region             VARCHAR,
    city               VARCHAR,
    branch_type        VARCHAR,
    branch_status      VARCHAR,
    is_active          BOOLEAN,               -- cabang INACTIVE tetap disimpan (transaksi historis)
    opening_date       DATE,
    is_unknown_member  BOOLEAN DEFAULT FALSE,
    loaded_at          TIMESTAMP
);

CREATE TABLE IF NOT EXISTS gold.fact_transactions (
    transaction_id       VARCHAR PRIMARY KEY, -- grain: 1 baris = 1 transaksi (versi terbaru)
    customer_id          VARCHAR NOT NULL,    -- selalu terisi; FK invalid -> 'UNKNOWN'
    branch_id            VARCHAR NOT NULL,
    transaction_ts       TIMESTAMP,
    transaction_date     DATE,
    amount               DECIMAL(18, 2),
    currency             VARCHAR,
    payment_method       VARCHAR,
    transaction_status   VARCHAR,
    channel              VARCHAR,
    merchant_category    VARCHAR,
    device_type          VARCHAR,
    fraud_flag           BOOLEAN,
    promo_code           VARCHAR,
    source_customer_id   VARCHAR,             -- nilai asli dari sumber (untuk audit FK invalid)
    source_branch_id     VARCHAR,
    is_orphan_customer   BOOLEAN,
    is_orphan_branch     BOOLEAN,
    updated_at           TIMESTAMP,           -- dipakai untuk incremental & conflict resolution
    loaded_at            TIMESTAMP
);

-- ---------------------------------------------------------------------
-- OPS: tabel operasional
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS ops.pipeline_run_log (
    run_id          VARCHAR,
    pipeline_name   VARCHAR,
    step_name       VARCHAR,
    status          VARCHAR,      -- SUCCESS / FAILED
    rows_in         BIGINT,
    rows_out        BIGINT,
    started_at      TIMESTAMP,
    finished_at     TIMESTAMP,
    error_message   VARCHAR
);

CREATE TABLE IF NOT EXISTS ops.watermark (
    table_name        VARCHAR PRIMARY KEY,
    last_updated_at   TIMESTAMP,   -- max(updated_at) yang sudah berhasil diproses
    last_run_at       TIMESTAMP
);

CREATE TABLE IF NOT EXISTS ops.data_quality_results (
    run_id        VARCHAR,
    check_name    VARCHAR,
    table_name    VARCHAR,
    severity      VARCHAR,     -- CRITICAL (stop pipeline) / WARNING (lanjut + alert)
    failed_rows   BIGINT,
    status        VARCHAR,     -- PASS / FAIL
    checked_at    TIMESTAMP
);
