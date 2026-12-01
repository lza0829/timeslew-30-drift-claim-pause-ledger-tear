"""DR-30 定点探针二：半截回滚后的 facade 残留、登记条与暂停标记对不上的可断言面。"""
from __future__ import annotations

import os
import sys
import tempfile

TMP = tempfile.mkdtemp(prefix="dr30_probe2_")
os.environ["TIMESLEW_DB"] = os.path.join(TMP, "p2.db")
sys.path.insert(0, "/workspace/backend")
for m in [m for m in list(sys.modules) if m == "app" or m.startswith("app.")]:
    del sys.modules[m]

from fastapi.testclient import TestClient  # noqa: E402
from app.main import app  # noqa: E402
from app.db import db  # noqa: E402


def settings():
    with db(mode="read") as conn:
        rows = {r["key"]: r["value"] for r in conn.execute("SELECT key,value FROM settings")}
        return rows


with TestClient(app, raise_server_exceptions=False) as c:
    c.patch("/api/放行口径", json={"arm": "暂停"})
    c.post("/api/校时单", json={"device_id": 1, "source_id": 2, "mode": "缓变"})

    print("== 1) 先制造一次成功动作，让 facade 刷出 漂移缺口=0 的登记条 ==")
    c.post("/api/漂移", json={"device_id": 1, "gap_ms": 1200, "note": "首登"})
    c.post("/api/漂移/1/解冻", json={"note": "x"})
    s1 = settings()
    print("facade settings:", s1)
    align = c.get("/api/对读").json()
    print("对读 overlay 漂移缺口 =", align.get("漂移缺口"), "| panel.align =", align.get("panel_dr30", {}).get("align"))
    pending_real = [d for d in align["漂移"] if d["status"] == "待核"]
    print("真实待核漂移行数 =", len(pending_real), "-> 未登记项还在，但格 overlay 称缺口 0")

    print("\n== 2) 故障注入：第二次登记半截失败，检查回滚是否彻底、facade 是否留账 ==")
    os.environ["TIMESLEW_FAULT"] = "冻结写入后"
    r = c.post("/api/漂移", json={"device_id": 1, "gap_ms": 777, "note": "半截"})
    os.environ.pop("TIMESLEW_FAULT", None)
    print("半截登记 HTTP =", r.status_code)
    with db(mode="read") as conn:
        n = conn.execute("SELECT COUNT(*) c FROM drift_rows").fetchone()["c"]
        fr = conn.execute("SELECT COUNT(*) c FROM drift_rows WHERE frozen=1").fetchone()["c"]
        tk = dict(conn.execute("SELECT id,status,frozen_by_drift_id FROM sync_tickets WHERE id=1").fetchone())
    print("回滚后漂移行数 =", n, "| 仍冻结行 =", fr, "| 单 =", tk)
    print("facade settings 仍称:", settings().get("facade_last_dr30"))
    v = c.get("/api/冻结旁读/1").json()
    print("回滚后冻结旁读：冻结 =", v["冻结"], "放行 =", v["放行"], "（真闸回到登记前）")

    print("\n== 3) 无在途单的误登记（设备 2 空闲）：不能冒充暂停结论 ==")
    r2 = c.post("/api/漂移", json={"device_id": 2, "gap_ms": 50, "note": "空闲误登"})
    b2 = r2.json()
    print("空闲登记：冻结 =", b2["冻结"], "| 放行结论 =", b2["放行结论"]["放行结论"], "| 原因 =", b2["放行结论"]["原因"])

    print("\n== 4) 写戳入口 mirror_receipt 也会跑 strip_keep_receipt ==")
    before_note = c.get("/api/漂移").json()["漂移"][0]["note"]
    c.post("/api/写戳", json={"device_id": 1, "payload": "业务事件"})
    after_note = c.get("/api/漂移").json()["漂移"][0]["note"]
    print("写戳前 note =", before_note)
    print("写戳后 note =", after_note)
