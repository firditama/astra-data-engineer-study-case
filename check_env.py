"""Cek apakah VS Code sudah memakai environment conda 'astra-de' dan semua library siap.

Cara pakai:
  1. Simpan file ini di folder project (astra-study-case).
  2. Di VS Code: Ctrl+Shift+P -> "Python: Select Interpreter" -> pilih astra-de.
  3. Klik tombol Run (segitiga) di kanan atas, atau jalankan: python check_env.py
"""
import os
import sys
import tempfile

ok = True


def check(name, func):
    global ok
    try:
        info = func()
        print(f"[OK]    {name}: {info}")
    except Exception as e:  # noqa: BLE001
        ok = False
        print(f"[GAGAL] {name}: {e}")


print("=" * 60)
print("CEK ENVIRONMENT astra-de")
print("=" * 60)

# 1. Interpreter yang dipakai
print(f"Python      : {sys.version.split()[0]}")
print(f"Interpreter : {sys.executable}")
env_name = os.environ.get("CONDA_DEFAULT_ENV", "(tidak terdeteksi)")
print(f"Conda env   : {env_name}")
if "astra-de" not in sys.executable:
    ok = False
    print("[GAGAL] Interpreter BUKAN astra-de. Pilih ulang lewat 'Python: Select Interpreter'.")
else:
    print("[OK]    Interpreter sudah astra-de")
print("-" * 60)

# 2. Import library
def _ver(mod):
    m = __import__(mod)
    return getattr(m, "__version__", "terpasang")

for lib in ["pandas", "openpyxl", "duckdb", "matplotlib", "ipykernel"]:
    check(f"import {lib}", lambda lib=lib: _ver(lib))
print("-" * 60)

# 3. Tes fungsi nyata
def test_excel():
    import pandas as pd
    path = os.path.join(tempfile.gettempdir(), "astra_test.xlsx")
    pd.DataFrame({"id": [1, 2], "amount": [100, 200]}).to_excel(path, index=False)
    df = pd.read_excel(path)
    os.remove(path)
    return f"tulis & baca Excel berhasil ({len(df)} baris)"


def test_duckdb():
    import duckdb
    import pandas as pd
    df = pd.DataFrame({"id": [1, 1, 2], "amount": [100, 100, 200]})
    con = duckdb.connect()
    n = con.execute("SELECT COUNT(DISTINCT id) FROM df").fetchone()[0]
    con.close()
    return f"query SQL ke DataFrame berhasil (distinct id = {n})"


def test_matplotlib():
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    path = os.path.join(tempfile.gettempdir(), "astra_test.png")
    plt.bar(["A", "B"], [1, 2])
    plt.savefig(path)
    plt.close()
    os.remove(path)
    return "membuat grafik berhasil"


check("pandas + openpyxl (Excel)", test_excel)
check("DuckDB (SQL)", test_duckdb)
check("matplotlib (grafik)", test_matplotlib)

print("=" * 60)
print("SEMUA SIAP DIPAKAI!" if ok else "ADA YANG GAGAL - lihat baris [GAGAL] di atas.")
print("=" * 60)
