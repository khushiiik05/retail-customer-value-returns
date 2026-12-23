"""Download the retail data and the Canadian context tables into data/raw/.

Sources:
  - UCI Online Retail II (zip holding one .xlsx workbook, one sheet per year).
    The workbook is converted once to data/raw/online_retail_II.csv: both sheets
    stacked, values unchanged, plus a `sheet` column naming the source sheet.
  - Statistics Canada Table 20-10-0056-01, monthly retail trade sales (2017 on).
  - Statistics Canada Table 20-10-0008-01, the archived table it replaced, for
    the retailer's own years (2009-2011).

Writes data/raw/MANIFEST.json with each file's source URL, licence, credit
line, retrieval time and SHA-256, so the exact inputs can be traced later.

Run from the project root:  python scripts/download_data.py
"""
import hashlib
import json
import urllib.request
import zipfile
from datetime import datetime, timezone
from pathlib import Path

import pandas as pd

RAW = Path(__file__).resolve().parent.parent / "data" / "raw"
STATCAN_LICENCE = "Statistics Canada Open Licence (https://www.statcan.gc.ca/en/terms-conditions/open-licence)"
WORKBOOK = "online_retail_II.xlsx"
RETAIL_CSV = "online_retail_II.csv"

SOURCES = [
    {
        "name": "Online Retail II (UCI Machine Learning Repository)",
        "page": "https://archive.ics.uci.edu/dataset/502/online+retail+ii",
        "url": "https://archive.ics.uci.edu/static/public/502/online+retail+ii.zip",
        "file": "online_retail_ii.zip",
        "licence": "CC BY 4.0 (https://creativecommons.org/licenses/by/4.0/)",
        "credit": "Chen, D. (2012). Online Retail II [Dataset]. UCI Machine Learning "
                  "Repository. https://doi.org/10.24432/C5CG6D. Changes: the two "
                  "yearly sheets are stacked into one CSV; all cleaning is done in "
                  "SQL views, and the raw file is not modified.",
    },
    {
        "name": "Monthly retail trade sales by province and territory (Table 20-10-0056-01)",
        "page": "https://www150.statcan.gc.ca/t1/tbl1/en/tv.action?pid=2010005601",
        "url": "https://www150.statcan.gc.ca/n1/tbl/csv/20100056-eng.zip",
        "file": "20100056-eng.zip",
        "licence": STATCAN_LICENCE,
        "credit": "Adapted from Statistics Canada, Table 20-10-0056-01 Monthly retail "
                  "trade sales by province and territory. This does not constitute an "
                  "endorsement by Statistics Canada of this product.",
    },
    {
        "name": "Retail trade sales by province and territory, inactive (Table 20-10-0008-01, archived)",
        "page": "https://www150.statcan.gc.ca/t1/tbl1/en/tv.action?pid=2010000801",
        "url": "https://www150.statcan.gc.ca/n1/tbl/csv/20100008-eng.zip",
        "file": "20100008-eng.zip",
        "licence": STATCAN_LICENCE,
        "credit": "Adapted from Statistics Canada, Table 20-10-0008-01 Retail trade "
                  "sales by province and territory (archived). This does not constitute "
                  "an endorsement by Statistics Canada of this product.",
    },
]


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def fetch(url: str, target: Path) -> None:
    req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0 (data download script)"})
    with urllib.request.urlopen(req, timeout=300) as resp, target.open("wb") as out:
        while chunk := resp.read(1 << 20):
            out.write(chunk)


def extract(zip_path: Path) -> list[Path]:
    """Extract a zip into data/raw/, flattening paths so nothing lands outside it."""
    out = []
    with zipfile.ZipFile(zip_path) as zf:
        for member in zf.infolist():
            name = Path(member.filename).name
            if member.is_dir() or not name or name.startswith("."):
                continue
            target = RAW / name
            with zf.open(member) as src, target.open("wb") as dst:
                while chunk := src.read(1 << 20):
                    dst.write(chunk)
            out.append(target)
    return out


def workbook_to_csv(xlsx: Path, csv: Path) -> int:
    """Stack every sheet into one CSV, keeping values as published.

    Codes are written as text (Excel stores most invoice and stock codes as
    numbers), customer IDs as whole numbers, and timestamps as ISO 8601.
    """
    sheets = pd.read_excel(xlsx, sheet_name=None, engine="calamine")
    frames = []
    for name, df in sheets.items():
        df = df.copy()
        df.insert(0, "sheet", name)
        df["Invoice"] = df["Invoice"].astype(str)
        df["StockCode"] = df["StockCode"].astype(str)
        df["Customer ID"] = df["Customer ID"].astype("Int64")
        df["InvoiceDate"] = df["InvoiceDate"].dt.strftime("%Y-%m-%d %H:%M:%S")
        frames.append(df)
        print(f"  sheet '{name}': {len(df):,} rows")
    out = pd.concat(frames, ignore_index=True)
    out.to_csv(csv, index=False, encoding="utf-8")
    return len(out)


def main() -> None:
    RAW.mkdir(parents=True, exist_ok=True)
    manifest = {"retrieved_utc": datetime.now(timezone.utc).isoformat(timespec="seconds"),
                "sources": []}
    for src in SOURCES:
        target = RAW / src["file"]
        print(f"Downloading {src['name']}")
        fetch(src["url"], target)
        files = [target] + extract(target)
        if (RAW / WORKBOOK) in files:
            n = workbook_to_csv(RAW / WORKBOOK, RAW / RETAIL_CSV)
            print(f"  converted to {RETAIL_CSV}: {n:,} rows")
            files.append(RAW / RETAIL_CSV)
        entry = {k: src[k] for k in ("name", "page", "url", "licence", "credit")}
        entry["files"] = {p.name: {"bytes": p.stat().st_size, "sha256": sha256(p)} for p in files}
        manifest["sources"].append(entry)
        for name, info in entry["files"].items():
            print(f"  {name}: {info['bytes']:,} bytes")
    (RAW / "MANIFEST.json").write_text(json.dumps(manifest, indent=2))
    print("Wrote data/raw/MANIFEST.json")


if __name__ == "__main__":
    main()
