"""登记与拧表交错半截、登记与收口并发：半截失败必须整体回滚到登记前。"""
from __future__ import annotations

import os

import pytest

from conftest import device, open_ticket, register, set_arm, slew


def _drift_count(c):
    return len(c.get("/api/漂移").json()["漂移"])


def test_half_register_rolls_back_fully(client, monkeypatch):
    set_arm(client, "暂停")
    t = open_ticket(client)
    before_dev = device(client)
    before_n = _drift_count(client)

    monkeypatch.setenv("TIMESLEW_FAULT", "冻结写入后")
    r = register(client)
    assert r.status_code == 500, r.text
    monkeypatch.delenv("TIMESLEW_FAULT")

    # 账回到登记前：没有漂移行、没有冻结、钟未动、单仍在途可推。
    assert _drift_count(client) == before_n
    assert device(client)["local_ms"] == before_dev["local_ms"]
    v = client.get(f"/api/冻结旁读/{t['id']}").json()
    assert v["冻结"] is False
    assert slew(client, t["id"]).status_code == 200


def test_half_register_after_insert_rolls_back(client, monkeypatch):
    set_arm(client, "暂停")
    t = open_ticket(client)
    before_n = _drift_count(client)
    monkeypatch.setenv("TIMESLEW_FAULT", "漂移插入后")
    assert register(client).status_code == 500
    monkeypatch.delenv("TIMESLEW_FAULT")
    assert _drift_count(client) == before_n
    assert client.get(f"/api/冻结旁读/{t['id']}").json()["放行"] is True


def test_interleave_register_and_slew_many_rounds(client):
    """登记与拧表交替多轮：每轮只允许「冻结前放行、冻结后拒绝」这一种次序。"""
    set_arm(client, "暂停")
    t = open_ticket(client)
    for i in range(5):
        # 未登记前可推进
        assert slew(client, t["id"]).status_code == 200
        r = register(client, gap=100 + i)
        assert r.status_code == 200
        if r.json()["冻结"]:
            assert slew(client, t["id"]).status_code == 409
            drift = r.json()["漂移"]
            client.post(f"/api/漂移/{drift['id']}/解冻", json={"note": "轮次解冻"})
        assert slew(client, t["id"]).status_code == 200


def test_register_and_close_race_does_not_fake_closed(client):
    """登记与收口并发：收口在冻结后必须拒绝，单保持真实在途。"""
    set_arm(client, "暂停")
    t = open_ticket(client)
    register(client)
    for _ in range(3):
        assert client.post(f"/api/校时单/{t['id']}/收口").status_code == 409
    status = next(x for x in client.get("/api/校时单").json()["校时单"] if x["id"] == t["id"])
    assert status["status"] == "在途"
    assert status["closed_at"] is None
