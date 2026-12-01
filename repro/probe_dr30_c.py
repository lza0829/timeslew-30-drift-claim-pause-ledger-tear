"""DR-30 探针三：复现第三组并发后的真实库状态，定位 ticket/drift 被谁改动。"""
from __future__ import annotations
import os, sys, tempfile, threading, json

TMP = tempfile.mkdtemp(prefix="dr30_probe3_")
os.environ["TIMESLEW_DB"] = os.path.join(TMP, "p3.db")
sys.path.insert(0, "/workspace/backend")
for m in [m for m in list(sys.modules) if m == "app" or m.startswith("app.")]:
    del sys.modules[m]
from fastapi.testclient import TestClient
from app.main import app
from app.db import db


def dump(tag):
    with db(mode="read") as c:
        print(f"--- {tag} ---")
        for r in c.execute("SELECT id,device_id,status,frozen_by_drift_id,closed_at FROM sync_tickets ORDER BY id"):
            print(" ticket:", dict(r))
        for r in c.execute("SELECT id,device_id,ticket_id,status,frozen,note FROM drift_rows ORDER BY id"):
            print(" drift :", dict(r))
        for r in c.execute("SELECT id,name,sync_state FROM devices ORDER BY id"):
            print(" device:", dict(r))


with TestClient(app, raise_server_exceptions=False) as c:
    c.patch("/api/放行口径", json={"arm": "暂停"})
    t = c.post("/api/校时单", json={"device_id": 1, "source_id": 2, "mode": "缓变"}).json()["校时单"]
    print("ticket id", t["id"])
    res = {}
    def do_reg(): res["reg"] = c.post("/api/漂移", json={"device_id": 1, "gap_ms": 1500, "note": "并发登记"}).status_code
    def do_slew(): res["slew"] = c.post(f"/api/拧表/{t['id']}", json={"apply_ms": 200}).status_code
    ths = [threading.Thread(target=do_reg), threading.Thread(target=do_slew)]
    for x in ths: x.start()
    for x in ths: x.join()
    print("concurrent results:", res)
    dump("并发落定后")
    print("再拧一次:", c.post(f"/api/拧表/{t['id']}", json={"apply_ms": 100}).status_code)
    for n in range(3):
        r = c.post(f"/api/校时单/{t['id']}/收口")
        print(f"收口{n+1}:", r.status_code, r.json().get("detail", ""))
    dump("三次收口尝试后")

print("\n==== 全新库：空闲登记（设备2 无在途单）====")
TMP2 = tempfile.mkdtemp(prefix="dr30_probe3b_")
os.environ["TIMESLEW_DB"] = os.path.join(TMP2, "p3b.db")
for m in [m for m in list(sys.modules) if m == "app" or m.startswith("app.")]:
    del sys.modules[m]
from app.main import app as app2  # noqa
with TestClient(app2, raise_server_exceptions=False) as c2:
    c2.patch("/api/放行口径", json={"arm": "暂停"})
    r = c2.post("/api/漂移", json={"device_id": 2, "gap_ms": 33, "note": "无单误登"})
    print("idle register:", r.status_code)
    body = r.json()
    print("  回执漂移行:", json.dumps(body.get("漂移"), ensure_ascii=False))
    with db(mode="read") as cc:
        for row in cc.execute("SELECT id,device_id,ticket_id,status,frozen FROM drift_rows"):
            print("  真账 drift:", dict(row))
