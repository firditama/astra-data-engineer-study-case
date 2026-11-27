# Data Engineer Study Case — Retail Financing Data Platform

Solusi end-to-end untuk study case Data Engineer Astra Integrasi Digital: profiling data,
pipeline ETL **Bronze → Silver → Gold**, data quality gate, pola incremental load yang aman,
dan monitoring data freshness. Dijalankan lokal dengan **Python + DuckDB**, dirancang agar
mudah dipindahkan ke cloud data warehouse (BigQuery/Snowflake).

---

## 1. Cara Menjalankan

```bash
# 0. Clone repository
git clone https://github.com/firditama/astra-data-engineer-study-case.git
cd astra-data-engineer-study-case

# 1. Buat environment
conda env create -f environment.yml
conda activate astra-de

# 2. Taruh file Excel study case di data/raw/
#    (file data tidak disertakan di repo karena milik perusahaan)

# 3. Jalankan notebook berurutan (VS Code / Jupyter)
notebooks/01_data_profiling.ipynb
notebooks/02_etl_pipeline.ipynb
```

Hasil: `data/output/warehouse.duckdb` + export CSV tabel gold, quarantine, dan hasil data quality.

## 2. Struktur Project

```
astra-study-case/
├── data/raw/                     # taruh file Excel study case di sini (tidak di-commit)
├── data/output/                  # warehouse.duckdb + CSV hasil (tidak di-commit)
├── notebooks/
│   ├── 01_data_profiling.ipynb   # bukti setiap isu data quality + simulasi join duplication
│   └── 02_etl_pipeline.ipynb     # orchestrator: bronze → silver → gold → DQ + demo incident
├── sql/
│   ├── 01_ddl.sql                # schema bronze/silver/gold/ops
│   ├── 02_silver.sql             # cast, dedup, flag DQ, quarantine
│   ├── 03_gold.sql               # star schema, upsert idempotent, data mart
│   ├── 04_data_quality_checks.sql# quality gate (CRITICAL / WARNING)
│   ├── 05_incremental_merge.sql  # watermark + lookback + upsert (Incident 1)
│   └── 06_freshness_monitoring.sql # freshness & source-delay vs pipeline-failure (Incident 4)
├── src/pipeline_utils.py         # helper: ingestion, runner SQL, logging pipeline
├── docs/                         # diagram arsitektur, grafik, PPT
├── environment.yml
└── README.md
```

## 3. Arsitektur

![Architecture](docs/architecture.png)

Versi editable: `docs/architecture.drawio` (buka di app.diagrams.net). Presentasi: `docs/Data_Engineer_Study_Case_Achmad_Firditama.pptx`.

```mermaid
flowchart LR
    A[Operational Systems<br/>Transactions / Customers / Branches] -->|daily files| B[(Cloud Storage<br/>landing zone)]
    B --> C[Bronze<br/>raw + metadata]
    C --> D[Silver<br/>cast · dedup · DQ flags]
    D --> Q[(Quarantine)]
    D --> E[Gold<br/>Star Schema + Marts]
    E --> F[Dashboard / Reporting<br/>Regulatory Reporting]
    O[Orchestrator<br/>Airflow / Composer] -.-> C & D & E
    G[Data Quality Gate] -.-> E
    M[Monitoring & Alerting<br/>run log · freshness · DQ results] -.-> O
```

| Layer | Isi | Aturan |
|---|---|---|
| **Bronze** | Salinan mentah, semua kolom string + `_row_num`, `_source_file`, `_ingested_at` | Append-only, bisa di-replay |
| **Silver** | Tipe data benar, dedup, flag DQ, data invalid dikarantina | Satu baris per business key |
| **Gold** | `fact_transactions`, `dim_customer`, `dim_branch`, `mart_daily_transactions` | PK unik, FK selalu valid (`UNKNOWN` member) |
| **Ops** | `pipeline_run_log`, `watermark`, `data_quality_results` | Dasar monitoring & investigasi |

### Data model (Gold)
- **fact_transactions** — grain: 1 baris = 1 transaksi (versi `updated_at` terbaru)
- **dim_customer** — 1 baris per `customer_id` + baris `UNKNOWN`
- **dim_branch** — 1 baris per `branch_id` (termasuk cabang INACTIVE) + baris `UNKNOWN`
- **mart_daily_transactions** — agregasi harian per region/cabang/currency/status

## 4. Temuan Data Quality

| Isu | Jumlah | Penanganan |
|---|---:|---|
| `transaction_id` duplikat (late updated record) | 300 id | Ambil versi `updated_at` terbaru |
| `amount` null | 179 baris | Karantina (`AMOUNT_NULL`) |
| `amount` ≤ 0 | 84 baris | Karantina (`AMOUNT_NON_POSITIVE`) |
| `customer_id` tidak ditemukan (`C99999`) | 80 baris | Map ke `UNKNOWN` + flag `is_orphan_customer` |
| `branch_id` tidak ditemukan (`B999`) | 80 baris | Map ke `UNKNOWN` + flag `is_orphan_branch` |
| `customer_id` duplikat di master | 100 id | Dedup (baris terakhir di file) + tabel audit |
| Cabang INACTIVE | 13 dari 30 | **Tetap di dimensi** (punya 5.333 transaksi historis) |
| Transaksi sebelum `opening_date` cabang | 1.190 baris | WARNING, dilaporkan ke pemilik sumber |
| Nama cabang ≠ kolom `city` | 27 dari 30 | Dicatat sebagai inkonsistensi master data |
| IDR & USD punya rentang amount sama | — | Tidak dijumlahkan lintas currency |

Hasil akhir: **12.300** baris mentah → **12.000** transaksi unik → **11.747** masuk fact + **253** dikarantina.
Rekonsiliasi `bronze = fact + quarantine` lulus, seluruh check CRITICAL pass.

## 5. Keputusan Desain & Asumsi

1. **Customer duplikat tanpa `updated_at`** → baris yang muncul terakhir di file dianggap versi terbaru.
   Di production, minta sumber menyediakan `updated_at` atau gunakan SCD Type 2.
2. **FK yatim tidak dibuang** agar total transaksi tetap cocok dengan sumber; diarahkan ke `UNKNOWN`.
3. **Amount invalid dikarantina**, tidak di-impute — data finansial tidak boleh ditebak.
4. **Tidak ada tabel kurs**, sehingga amount dilaporkan per currency.
5. **Upsert idempotent** (`ON CONFLICT ... WHERE updated_at >= ...`) di semua load ke fact.
6. DuckDB dipakai untuk demo lokal; SQL ditulis standar agar mudah diport ke BigQuery (`MERGE`).

## 6. Ringkasan Jawaban Production Incidents

### Incident 1 — Incremental load
- **Root cause:** watermark berbasis waktu run (bukan `max(updated_at)` yang sukses), tidak ada lookback
  sehingga data telat terlewat, load memakai INSERT biasa sehingga retry membuat duplikat, dan perbedaan timezone.
- **Investigasi:** rekonsiliasi count & sum per tanggal sumber vs target, cari `transaction_id` duplikat,
  bandingkan `updated_at` data yang hilang dengan watermark & waktu run di log.
- **Redesign (Hybrid):** incremental harian dengan watermark − lookback 3 hari + dedup + upsert idempotent,
  ditambah full reconciliation mingguan untuk data yang telat lebih lama.
- **Bukti:** demo di notebook 02 — naive load kehilangan 29 transaksi & membuat 299 duplikat; redesign
  menghasilkan baris identik dengan full load, termasuk setelah retry.

### Incident 2 — Join duplication
- **Penyebab:** dimensi tidak unik (`customer_id` dobel), filter cabang inactive di join, INNER JOIN ke FK invalid.
- **Fix:** dedup dimensi di silver + PRIMARY KEY, cabang inactive tetap di dimensi dengan flag `is_active`,
  FK invalid → `UNKNOWN`.
- **Pencegahan:** check `pk_unique_*`, `join_no_fanout`, `rowcount_fact_vs_silver` sebagai quality gate CRITICAL.

### Incident 3 — Schema evolution
- **Investigasi:** bandingkan schema file baru vs kontrak, cek log error, identifikasi tabel terdampak.
- **Recovery:** pin ke schema lama (pilih kolom eksplisit), replay dari bronze setelah fix.
- **Desain:** bronze menyimpan semua kolom (schema-on-read), silver memilih kolom eksplisit, kolom baru
  → WARNING + review, kolom hilang/tipe berubah → CRITICAL; data contract dengan tim sumber.
- **Alerting:** alert langsung saat step FAILED (bukan menunggu dashboard), dikirim ke Slack/email/on-call.

### Incident 4 — Data freshness
- **Monitoring:** `max(updated_at)` di gold, waktu file terakhir masuk, status run terakhir (`06_freshness_monitoring.sql`).
- **Membedakan:** file tidak datang → `SOURCE_DELAY`; file ada tapi run gagal → `PIPELINE_FAILURE`;
  sumber lebih baru dari target → `PIPELINE_LAGGING`.
- **SLA/SLO:** dashboard terupdate H-1 paling lambat 07.00 WIB, SLO 99% hari dalam sebulan; alert jika
  lag > 26 jam.

## 7. Skalabilitas (10K → 20M+ baris/hari)

| Area | Rekomendasi |
|---|---|
| Arsitektur | Cloud storage → BigQuery/Spark, orkestrasi Airflow, format Parquet/Delta |
| Partisi | Partisi `transaction_date` (harian), cluster `customer_id`, `branch_id` |
| Optimasi ETL | Incremental + partition pruning, hindari `SELECT *`, pre-aggregate mart |
| Spark vs SQL | SQL warehouse untuk transformasi relasional; Spark untuk file mentah sangat besar, transformasi kompleks, atau streaming |
| Bottleneck | Paralelisasi per partisi, hindari data skew, pisahkan ingestion & transformation |
| Retry & recovery | Idempotent upsert, retry dengan exponential backoff, replay dari bronze per partisi |
| Biaya | Partition pruning, lifecycle storage (hot → cold), slot/autoscaling, monitor biaya per query |
| Production-ready | CI/CD + test SQL, data contract, lineage, alerting on-call, dokumentasi runbook |
