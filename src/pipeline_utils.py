"""Helper untuk menjalankan pipeline ETL berbasis DuckDB.

Dipakai oleh notebooks/02_etl_pipeline.ipynb.
"""
from __future__ import annotations

import re
import time
import uuid
from datetime import datetime
from pathlib import Path

import duckdb
import pandas as pd

PROJECT_ROOT = Path(__file__).resolve().parents[1]
RAW_DIR = PROJECT_ROOT / "data" / "raw"
OUTPUT_DIR = PROJECT_ROOT / "data" / "output"
SQL_DIR = PROJECT_ROOT / "sql"
SHEETS = ["transactions", "customers", "branches"]


def find_source_file() -> Path:
    """Cari file Excel study case di data/raw."""
    files = sorted(RAW_DIR.glob("*.xlsx"))
    if not files:
        raise FileNotFoundError(f"Tidak ada file .xlsx di {RAW_DIR}")
    return files[0]


def read_raw_sheets(path: Path) -> dict[str, pd.DataFrame]:
    """Baca semua sheet sebagai STRING (bronze = apa adanya, tanpa tebak tipe)."""
    frames = {}
    for sheet in SHEETS:
        df = pd.read_excel(path, sheet_name=sheet, dtype=str)
        df = df.where(df.notna(), None)
        frames[sheet] = df
    return frames


def add_ingestion_metadata(df: pd.DataFrame, source_file: str) -> pd.DataFrame:
    out = df.copy()
    out["_row_num"] = range(1, len(out) + 1)          # urutan baris di file sumber
    out["_source_file"] = source_file
    out["_ingested_at"] = pd.Timestamp(datetime.now())
    return out


def split_sql(sql_text: str) -> list[str]:
    """Pecah file SQL jadi statement terpisah (hapus komentar '--')."""
    no_comments = re.sub(r"--[^\n]*", "", sql_text)
    return [s.strip() for s in no_comments.split(";") if s.strip()]


def run_sql_file(con: duckdb.DuckDBPyConnection, filename: str,
                 params: dict | None = None) -> pd.DataFrame | None:
    """Jalankan file SQL statement per statement. Return hasil statement terakhir."""
    params = params or {}
    result = None
    for stmt in split_sql((SQL_DIR / filename).read_text(encoding="utf-8")):
        used = {k: v for k, v in params.items() if f"${k}" in stmt}
        cur = con.execute(stmt, used) if used else con.execute(stmt)
        # DDL/DML tetap dihabiskan hasilnya supaya koneksi bersih untuk statement berikutnya
        result = cur.df() if cur.description and stmt.lstrip().upper().startswith(("SELECT", "WITH")) else None
        if result is None:
            cur.fetchall()
    return result


class PipelineRun:
    """Mencatat setiap step ke ops.pipeline_run_log (untuk monitoring & investigasi)."""

    def __init__(self, con: duckdb.DuckDBPyConnection, pipeline_name: str):
        self.con = con
        self.pipeline_name = pipeline_name
        self.run_id = datetime.now().strftime("%Y%m%d%H%M%S") + "-" + uuid.uuid4().hex[:6]

    def step(self, step_name: str, func, rows_in_sql: str | None = None,
             rows_out_sql: str | None = None):
        started = datetime.now()
        t0 = time.perf_counter()
        rows_in = self._count(rows_in_sql)
        try:
            out = func()
            status, err = "SUCCESS", None
        except Exception as exc:  # catat error lalu lempar lagi supaya pipeline berhenti
            status, err, out = "FAILED", str(exc)[:500], None
        rows_out = self._count(rows_out_sql) if status == "SUCCESS" else None
        self.con.execute(
            "INSERT INTO ops.pipeline_run_log VALUES (?,?,?,?,?,?,?,?,?)",
            [self.run_id, self.pipeline_name, step_name, status, rows_in, rows_out,
             started, datetime.now(), err],
        )
        print(f"[{status}] {step_name:<28} in={rows_in} out={rows_out} "
              f"({time.perf_counter() - t0:.2f}s)")
        if status == "FAILED":
            raise RuntimeError(f"Step '{step_name}' gagal: {err}")
        return out

    def _count(self, sql: str | None):
        return self.con.execute(sql).fetchall()[0][0] if sql else None
