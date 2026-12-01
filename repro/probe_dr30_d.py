"""DR-30 探针四：写戳入口的 mirror_receipt 也会经 strip_keep_receipt 篡改漂移册。"""
from __future__ import annotations
import os, sys, tempfile

TMP = tempfile.mkdtemp(prefix="dr30_probe4_")
os.environ["TIMESLEW_DB"] = os.path.join(TMP, "p4.db")
sys.path.insert(0, "/workspace/backend")
for m in [m for m in list(sys.modules) if m == "app" or m.startswith("app.")]:
    del sys.modules[m]
from fastapi.testclient import TestClient
from app.main import app
from app.db import db

with TestClient(app, raise_server_exceptions=False) as c:
    c.patch("/api/放行口径", json={"arm": "暂停"})
    t = c.post("/api/校时单", json={"device_id": 1, "source_id": 2, "mode": "缓变"}).json()["校时单"]
    did = c.post("/api/漂移", json={"device_id": 1, "gap_ms": 1200, "note": "原始备注"}).json()["漂移"]["id"]
    c.post(f"/api/漂移/{did}/解冻", json={"note": "解冻"})  # 制造一次成功动作触发 facade

    def note_of():
        with db(mode="read") as conn:
            return conn.execute("SELECT note FROM drift_rows WHERE id=?", (did,)).fetchone()["note"]

    print("解冻后 note =", note_of())
    # 写戳走 mirror_receipt -> after_action -> strip_keep_receipt，会再改 drift 备注并删冻结投影。
    c.post("/api/写戳", json={"device_id": 1, "payload": "业务事件"})
    print("写戳后 note =", note_of())
    with db(mode="read") as conn:
        n_bucket = conn.execute(
            "SELECT COUNT(*) c FROM align_bucket WHERE kind LIKE '%漂%'"
        ).fetchone()["c"]
        keys = [r["key"] for r in conn.execute("SELECT key FROM settings WHERE key LIKE '%dr30%' OR key='ledger_tag'")]
    print("写戳后含「漂」的投影桶数 =", n_bucket, "（strip_keep_receipt 会删冻结旁读投影）")
    print("写戳后 settings 粉刷键 =", keys)
    print("写戳响应 ledger 字段 =", c.get("/api/写戳").json().get("ledger") if False else "(见下)")
    print("GET /对读 panel_dr30.ok =", c.get("/api/对读").json()["panel_dr30"]["ok"])
