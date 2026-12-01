from __future__ import annotations

import importlib
import os
import sys

import pytest

BACKEND = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
if BACKEND not in sys.path:
    sys.path.insert(0, BACKEND)


@pytest.fixture()
def client(tmp_path, monkeypatch):
    """每个用例一份独立库：夹具完全隔离，两臂结论互不污染。"""
    db_path = tmp_path / "t.db"
    monkeypatch.setenv("TIMESLEW_DB", str(db_path))
    for mod in [m for m in list(sys.modules) if m == "app" or m.startswith("app.")]:
        del sys.modules[mod]
    from fastapi.testclient import TestClient

    main = importlib.import_module("app.main")
    with TestClient(main.app, raise_server_exceptions=False) as c:
        yield c


def open_ticket(c, device_id=1, source_id=2, mode="缓变"):
    # 源钟 2 偏移 40ms：目标与本地有差，拧表/拨表有可观测推进。
    r = c.post("/api/校时单", json={"device_id": device_id, "source_id": source_id, "mode": mode})
    assert r.status_code == 200, r.text
    return r.json()["校时单"]


def set_arm(c, arm, close_action=None):
    body = {"arm": arm}
    if close_action is not None:
        body["close_action"] = close_action
    r = c.patch("/api/放行口径", json=body)
    assert r.status_code == 200, r.text
    return r.json()


def register(c, device_id=1, gap=1200):
    r = c.post("/api/漂移", json={"device_id": device_id, "gap_ms": gap, "note": "巡检"})
    return r


def slew(c, ticket_id, ms=500):
    return c.post(f"/api/拧表/{ticket_id}", json={"apply_ms": ms})


def step(c, ticket_id):
    return c.post(f"/api/拨表/{ticket_id}")


def device(c, device_id=1):
    return c.get(f"/api/设备/{device_id}").json()


def align(c):
    return c.get("/api/对读").json()
