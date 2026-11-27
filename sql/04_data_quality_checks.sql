-- =====================================================================
-- 04_data_quality_checks.sql
-- Setiap check mengembalikan jumlah baris yang gagal.
--   CRITICAL -> pipeline dihentikan, data tidak dipublish ke dashboard
--   WARNING  -> pipeline lanjut, alert dikirim ke tim data
-- Parameter $run_id diisi dari notebook/orchestrator.
-- =====================================================================

INSERT INTO ops.data_quality_results
SELECT $run_id, check_name, table_name, severity, failed_rows,
       CASE WHEN failed_rows = 0 THEN 'PASS' ELSE 'FAIL' END,
       CURRENT_TIMESTAMP
FROM (
    -- ---------- Uniqueness (mencegah join duplication) ----------
    SELECT 'pk_unique_fact_transactions' AS check_name, 'gold.fact_transactions' AS table_name,
           'CRITICAL' AS severity,
           (SELECT COUNT(*) - COUNT(DISTINCT transaction_id) FROM gold.fact_transactions) AS failed_rows
    UNION ALL
    SELECT 'pk_unique_dim_customer', 'gold.dim_customer', 'CRITICAL',
           (SELECT COUNT(*) - COUNT(DISTINCT customer_id) FROM gold.dim_customer)
    UNION ALL
    SELECT 'pk_unique_dim_branch', 'gold.dim_branch', 'CRITICAL',
           (SELECT COUNT(*) - COUNT(DISTINCT branch_id) FROM gold.dim_branch)

    -- ---------- Referential integrity ----------
    UNION ALL
    SELECT 'fk_fact_customer_exists', 'gold.fact_transactions', 'CRITICAL',
           (SELECT COUNT(*) FROM gold.fact_transactions f
             LEFT JOIN gold.dim_customer d USING (customer_id) WHERE d.customer_id IS NULL)
    UNION ALL
    SELECT 'fk_fact_branch_exists', 'gold.fact_transactions', 'CRITICAL',
           (SELECT COUNT(*) FROM gold.fact_transactions f
             LEFT JOIN gold.dim_branch d USING (branch_id) WHERE d.branch_id IS NULL)

    -- ---------- Row count reconciliation (fan-out detector) ----------
    -- fact tidak boleh lebih banyak dari transaksi unik valid di silver
    UNION ALL
    SELECT 'rowcount_fact_vs_silver', 'gold.fact_transactions', 'CRITICAL',
           (SELECT ABS((SELECT COUNT(*) FROM gold.fact_transactions)
                     - (SELECT COUNT(*) FROM silver.transactions)))
    -- semua transaksi unik dari bronze harus ada di fact ATAU quarantine
    UNION ALL
    SELECT 'reconcile_bronze_vs_fact_plus_quarantine', 'gold.fact_transactions', 'CRITICAL',
           (SELECT ABS((SELECT COUNT(DISTINCT TRIM(transaction_id)) FROM bronze.transactions)
                     - (SELECT COUNT(*) FROM gold.fact_transactions)
                     - (SELECT COUNT(*) FROM silver.transactions_quarantine)))
    -- join ke dimensi tidak boleh menambah baris
    UNION ALL
    SELECT 'join_no_fanout', 'gold.fact_transactions', 'CRITICAL',
           (SELECT ABS((SELECT COUNT(*) FROM gold.fact_transactions f
                          JOIN gold.dim_customer c USING (customer_id)
                          JOIN gold.dim_branch b USING (branch_id))
                     - (SELECT COUNT(*) FROM gold.fact_transactions)))

    -- ---------- Validity / completeness ----------
    UNION ALL
    SELECT 'amount_not_null_positive', 'gold.fact_transactions', 'CRITICAL',
           (SELECT COUNT(*) FROM gold.fact_transactions WHERE amount IS NULL OR amount <= 0)
    UNION ALL
    SELECT 'transaction_ts_not_null', 'gold.fact_transactions', 'CRITICAL',
           (SELECT COUNT(*) FROM gold.fact_transactions WHERE transaction_ts IS NULL)
    UNION ALL
    SELECT 'updated_at_after_transaction', 'gold.fact_transactions', 'WARNING',
           (SELECT COUNT(*) FROM gold.fact_transactions WHERE updated_at < transaction_ts)
    UNION ALL
    SELECT 'currency_in_allowed_list', 'gold.fact_transactions', 'WARNING',
           (SELECT COUNT(*) FROM gold.fact_transactions WHERE currency NOT IN ('IDR', 'USD'))

    -- ---------- Monitoring isu yang ditoleransi (WARNING) ----------
    UNION ALL
    SELECT 'orphan_customer_mapped_to_unknown', 'gold.fact_transactions', 'WARNING',
           (SELECT COUNT(*) FROM gold.fact_transactions WHERE is_orphan_customer)
    UNION ALL
    SELECT 'orphan_branch_mapped_to_unknown', 'gold.fact_transactions', 'WARNING',
           (SELECT COUNT(*) FROM gold.fact_transactions WHERE is_orphan_branch)
    UNION ALL
    SELECT 'transactions_quarantined', 'silver.transactions_quarantine', 'WARNING',
           (SELECT COUNT(*) FROM silver.transactions_quarantine)
    UNION ALL
    SELECT 'customer_master_duplicates', 'bronze.customers', 'WARNING',
           (SELECT COUNT(*) - COUNT(DISTINCT TRIM(customer_id)) FROM bronze.customers)
    UNION ALL
    SELECT 'transaction_before_branch_opening', 'silver.transactions', 'WARNING',
           (SELECT COUNT(*) FROM silver.transactions WHERE dq_before_branch_opening)
);
