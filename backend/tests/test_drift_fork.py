"""漂移介入分叉：同一「校时中登记漂移」夹具下，暂停臂与旁观臂结论相反。"""
from __future__ import annotations

from conftest import align, device, open_ticket, register, set_arm, slew, step


def test_pause_arm_blocks_slew_right_after_register(client):
    set_arm(client, "暂停")
    open_ticket(client)
    before = device(client)["local_ms"]
    r = register(client)
    assert r.status_code == 200
    body = r.json()
    assert body["冻结"] is True
    assert body["放行结论"]["放行"] is False
    assert body["放行结论"]["放行结论"] == "拒绝"

    # 登记后立刻点拧表：必须失败，且钟没动。
    r = slew(client, 1)
    assert r.status_code == 409, r.text
    assert device(client)["local_ms"] == before


def test_watch_arm_still_slews_right_after_register(client):
    set_arm(client, "旁观")
    open_ticket(client)
    before = device(client)["local_ms"]
    r = register(client)
    assert r.status_code == 200
    body = r.json()
    assert body["冻结"] is False
    assert body["放行结论"]["放行"] is True
    assert body["放行结论"]["放行结论"] == "放行"

    # 同一夹具下旁观臂：登记后拧表必须仍可推进。
    r = slew(client, 1)
    assert r.status_code == 200, r.text
    assert device(client)["local_ms"] != before


def test_two_arms_opposite_on_same_fixture(client):
    """同一夹具、同一动作，两臂验收量相反且分得清。"""
    def run(arm):
        set_arm(client, arm)
        t = open_ticket(client)
        register(client)
        return t["id"], slew(client, t["id"]).status_code

    pause_id, pause_code = run("暂停")
    # 清空在途单才能切口径；暂停臂下须先回滚再放行。
    assert client.post(f"/api/校时单/{pause_id}/失败回滚").status_code == 200
    _, watch_code = run("旁观")
    assert pause_code == 409
    assert watch_code == 200


def test_pause_arm_blocks_step_too(client):
    set_arm(client, "暂停")
    open_ticket(client, mode="步进")
    register(client)
    r = step(client, 1)
    assert r.status_code == 409, r.text


def test_watch_arm_step_still_runs(client):
    set_arm(client, "旁观")
    open_ticket(client, mode="步进")
    register(client)
    assert step(client, 1).status_code == 200


def test_align_cell_matches_verdict_on_both_arms(client):
    for arm in ("暂停", "旁观"):
        set_arm(client, arm)
        t = open_ticket(client)
        body = register(client).json()
        data = align(client)
        cell = next(x for x in data["对读漂移格"] if x["漂移"] == body["漂移"]["id"])
        frozen = next(v for v in data["冻结旁读"] if v["校时单"] == t["id"])
        assert cell["放行"] == body["放行结论"]["放行"]
        assert cell["格"] == body["放行结论"]["对读漂移格"]
        assert frozen["放行"] == body["放行结论"]["放行"]
        assert frozen["对读漂移格"] == body["放行结论"]["对读漂移格"]
        client.post(f"/api/校时单/{t['id']}/失败回滚")


def test_open_ticket_returns_verdict(client):
    t = open_ticket(client)
    body = client.get("/api/校时单").json()
    v = next(x for x in body["冻结旁读"] if x["校时单"] == t["id"])
    assert v["放行"] is True
