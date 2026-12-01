"""登记漂移后立刻点拧表 / 拨表入口，对照冻结旁读与对读漂移格；覆盖拨表入口与直接改钟入口。"""
from __future__ import annotations

from conftest import align, device, open_ticket, register, set_arm, slew, step


def _freeze(c, mode="缓变"):
    t = open_ticket(c, mode=mode)
    body = register(c).json()
    return t, body


def test_step_entry_also_gated_on_pause_arm(client):
    set_arm(client, "暂停")
    t, _ = _freeze(client, mode="步进")
    r = step(client, t["id"])
    assert r.status_code == 409
    # 拨表未写半截账
    assert client.get("/api/拨表").json()["记录"] == []


def test_direct_clock_patch_blocked_while_frozen(client):
    """直接改本地钟也是拨表入口：冻结中必须同步拒绝。"""
    set_arm(client, "暂停")
    t, _ = _freeze(client)
    before = device(client)["local_ms"]
    r = client.patch("/api/设备/1", json={"local_ms": before - 500})
    assert r.status_code == 409
    assert device(client)["local_ms"] == before


def test_watch_arm_direct_clock_patch_allowed(client):
    set_arm(client, "旁观")
    _freeze(client)
    before = device(client)["local_ms"]
    r = client.patch("/api/设备/1", json={"local_ms": before - 500})
    assert r.status_code == 200
    assert device(client)["local_ms"] == before - 500


def test_step_side_read_matches_align_grid(client):
    set_arm(client, "暂停")
    t, body = _freeze(client, mode="步进")
    side = client.get(f"/api/冻结旁读/{t['id']}").json()
    cell = next(x for x in align(client)["对读漂移格"] if x["漂移"] == body["漂移"]["id"])
    assert side["放行"] is False
    assert cell["放行"] is False
    assert side["对读漂移格"] == cell["格"]
