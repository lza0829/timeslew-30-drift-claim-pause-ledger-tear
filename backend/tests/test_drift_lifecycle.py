"""同一「校时中登记漂移」夹具下，暂停与旁观两臂结论必须分得清；覆盖两侧状态机。"""
from __future__ import annotations

from conftest import device, open_ticket, register, set_arm, slew


def _audit_rows(c, drift_id):
    return [x for x in c.get("/api/漂移").json()["漂移"] if x["id"] == drift_id]


def test_idle_register_does_not_trigger_pause_gate(client):
    """空闲态登记不得误触暂停闸：没有在途单，不冻结、可照常开单拧表。"""
    set_arm(client, "暂停")
    body = register(client).json()
    assert body["冻结"] is False
    assert body["放行结论"]["放行"] is True
    assert "未触发暂停闸" in body["放行结论"]["原因"]

    t = open_ticket(client)
    # 空闲态登记的漂移不跨单继承冻结。
    assert client.get(f"/api/冻结旁读/{t['id']}").json()["放行"] is True
    assert slew(client, t["id"]).status_code == 200


def test_close_drift_does_not_auto_unfreeze_by_default(client):
    """暂停臂默认保持冻结：关闭漂移不默默解冻。"""
    set_arm(client, "暂停", "保持冻结")
    t = open_ticket(client)
    drift = register(client).json()["漂移"]
    closed = client.post(f"/api/漂移/{drift['id']}/关闭").json()
    assert closed["解冻"] is False
    assert "不解冻" in closed["漂移"]["release_note"]
    assert slew(client, t["id"]).status_code == 409


def test_close_drift_auto_unfreeze_only_when_explicit(client):
    """只有口径被显式设为自动解冻，关闭才解冻。"""
    set_arm(client, "暂停", "自动解冻")
    t = open_ticket(client)
    drift = register(client).json()["漂移"]
    closed = client.post(f"/api/漂移/{drift['id']}/关闭").json()
    assert closed["解冻"] is True
    assert slew(client, t["id"]).status_code == 200


def test_explicit_unfreeze_restores_slew(client):
    set_arm(client, "暂停")
    t = open_ticket(client)
    drift = register(client).json()["漂移"]
    assert slew(client, t["id"]).status_code == 409
    assert client.post(f"/api/漂移/{drift['id']}/解冻", json={"note": "人工核过"}).status_code == 200
    assert slew(client, t["id"]).status_code == 200


def test_close_ticket_refused_while_frozen(client):
    """登记与收口并发时暂停臂不得假装已收口。"""
    set_arm(client, "暂停")
    t = open_ticket(client)
    register(client)
    r = client.post(f"/api/校时单/{t['id']}/收口")
    assert r.status_code == 409
    assert "冻结中" in r.json()["detail"]
    status = next(x for x in client.get("/api/校时单").json()["校时单"] if x["id"] == t["id"])
    assert status["status"] == "在途"


def test_freeze_survives_rollback_and_new_ticket(client):
    """半截脏暂停回滚后，冻结仍在；换新单不甩掉冻结。"""
    set_arm(client, "暂停")
    t = open_ticket(client)
    register(client)
    assert client.post(f"/api/校时单/{t['id']}/失败回滚").status_code == 200
    t2 = open_ticket(client)
    v = client.get(f"/api/冻结旁读/{t2['id']}").json()
    assert v["冻结"] is True
    assert slew(client, t2["id"]).status_code == 409


def test_arm_switch_locked_while_ticket_open(client):
    t = open_ticket(client)
    r = client.patch("/api/放行口径", json={"arm": "旁观"})
    assert r.status_code == 409
    assert "口径锁定" in r.json()["detail"]
    client.post(f"/api/校时单/{t['id']}/失败回滚")
    assert client.patch("/api/放行口径", json={"arm": "旁观"}).status_code == 200


def test_audit_rows_carry_verdict_same_screen(client):
    set_arm(client, "旁观")
    t = open_ticket(client)
    drift = register(client).json()["漂移"]
    rows = _audit_rows(client, drift["id"])
    assert rows
    for row in rows:
        assert row["放行结论"]["放行结论"] in ("放行", "拒绝")
        assert row["对读漂移格"]["放行"] == row["放行结论"]["放行"]
    assert slew(client, t["id"]).status_code == 200
