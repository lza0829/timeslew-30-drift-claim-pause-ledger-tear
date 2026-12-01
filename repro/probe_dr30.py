"""DR-30 探针：逐步走登记/拧表/对读，同时直查 SQLite 真账，对比 HTTP 粉刷层。"""
from __future__ import annotations

import json
import os
import sqlite3
import sys
import tempfile

BACKEND = "/workspace/backend"
sys.path.insert(0, BACKEND)

TMP = tempfile.mkdtemp(prefix="dr30_probe_")
DB = os.path.join(TMP, "probe.db")
os.environ["TIMESLEW_DB"] = DB

for m in [m for m in list(sys.modules) if m == "app" or m.startswith("app.")]:
    del sys.modules[m]

from fastapi.testclient import TestClient  # noqa: E402

from app.main import app  # noqa: E402


def raw_conn():
    c = sqlite3.connect(DB)
    c.row_factory = sqlite3.Row
    return c


def dump_db(tag: str):
    with raw_conn() as c:
        print(f"\n----- DB 真账 @ {tag} -----")
        for r in c.execute("SELECT id,device_id,ticket_id,status,gap_ms,frozen,note FROM drift_rows ORDER BY id"):
            print("  drift_row:", dict(r))
        for r in c.execute("SELECT id,device_id,status,frozen_by_drift_id FROM sync_tickets ORDER BY id"):
            print("  ticket:", dict(r))
        for r in c.execute("SELECT id,name,sync_state,local_ms FROM devices ORDER BY id"):
            print("  device:", dict(r))
        for r in c.execute("SELECT id,kind,ref_id,projection FROM align_bucket ORDER BY id"):
            print("  bucket:", dict(r))
        for r in c.execute("SELECT key,value FROM settings ORDER BY key"):
            print("  setting:", dict(r))


def show(title, resp):
    try:
        body = resp.json()
    except Exception:
        body = resp.text
    print(f"\n### {title} -> HTTP {resp.status_code}")
    print(json.dumps(body, ensure_ascii=False, indent=1)[:2600])


with TestClient(app, raise_server_exceptions=False) as c:
    print("==== 暂停臂：开单 → 登记 → 旁读 → 拧表 ====")
    c.patch("/api/放行口径", json={"arm": "暂停"})
    show("开单", c.post("/api/校时单", json={"device_id": 1, "source_id": 2, "mode": "缓变"}))
    reg = c.post("/api/漂移", json={"device_id": 1, "gap_ms": 1200, "note": "巡检登记"})
    show("登记漂移（HTTP 回执）", reg)
    show("GET /漂移（漂移册）", c.get("/api/漂移"))
    show("冻结旁读 /冻结旁读/1", c.get("/api/冻结旁读/1"))
    show("GET /对读（对读漂移格/投影/overlay）", c.get("/api/对读"))
    show("拧表（期望 409）", c.post("/api/拧表/1", json={"apply_ms": 500}))
    dump_db("登记后、拧表被拒后")

    print("\n==== 解冻 → 拧表成功（facade after_action 再跑一次）====")
    show("解冻", c.post("/api/漂移/1/解冻", json={"note": "人工核过"}))
    show("拧表（期望 200）", c.post("/api/拧表/1", json={"apply_ms": 500}))
    dump_db("解冻并拧表成功后")
    show("拧表后再看对读", c.get("/api/对读"))

    print("\n==== 旁路直改漂移册：把漂移行改成空/待核，看粉刷标记是否回挂 ====")
    with raw_conn() as c2:
        c2.execute("UPDATE drift_rows SET frozen=0, status='待核', note=note||' | 旁路篡改' WHERE id=1")
        c2.execute("UPDATE sync_tickets SET frozen_by_drift_id=NULL WHERE id=1")
    show("旁路改册后 GET /漂移", c.get("/api/漂移"))
    show("旁路改册后 GET /对读", c.get("/api/对读"))
    show("旁路改册后冻结旁读", c.get("/api/冻结旁读/1"))
    show("旁路改册后拧表（真闸应放行，因 frozen 已被清）", c.post("/api/拧表/1", json={"apply_ms": 100}))

print("\nDB at", DB)
