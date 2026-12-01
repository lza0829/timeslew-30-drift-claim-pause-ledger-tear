"""真并发：登记与拧表同时打进来，写事务串行，账不得半截。"""
from __future__ import annotations

import threading

from conftest import device, open_ticket, register, set_arm, slew


def test_concurrent_register_and_slew_are_serialized(client):
    set_arm(client, "暂停")
    t = open_ticket(client)
    start_before = device(client)["local_ms"]
    results = {}

    def do_register():
        r = register(client, gap=1500)
        results["register"] = r.status_code

    def do_slew():
        r = slew(client, t["id"], ms=200)
        results["slew"] = r.status_code

    threads = [threading.Thread(target=do_register), threading.Thread(target=do_slew)]
    for th in threads:
        th.start()
    for th in threads:
        th.join()

    assert results["register"] == 200
    assert results["slew"] in (200, 409)

    runs = client.get("/api/拧表").json()["记录"]
    mine = [r for r in runs if r["ticket_id"] == t["id"]]
    # 拧表要么完整推进一格，要么完全没写：不允许半截账。
    assert len(mine) in (0, 1)
    target = next(
        x["target_ms"] for x in client.get("/api/校时单").json()["校时单"] if x["id"] == t["id"]
    )
    local = device(client)["local_ms"]
    if results["slew"] == 200:
        # 推进量受剩余差值夹紧，账上 remain 必须与设备钟一致。
        assert local == target - mine[0]["remain_ms"]
    else:
        assert local == start_before

    # 冻结后最终态必须拒绝后续拧表（无论那次并发拧表是否跑在冻结前）。
    assert slew(client, t["id"]).status_code == 409
