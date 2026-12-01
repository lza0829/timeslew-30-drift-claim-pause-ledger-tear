from __future__ import annotations

import os

from fastapi import HTTPException

from app.services.common import now_iso

# 互斥口径：登记漂移时，校时推进到底停不停。
# 「步骤与锁不写进臂内」——臂只回答放行与否，事务与锁是两侧共用的机制，不归任何一条臂。
ARMS = ("暂停", "旁观")
CLOSE_ACTIONS = ("保持冻结", "自动解冻")
DEFAULT_ARM = "暂停"
DEFAULT_CLOSE_ACTION = "保持冻结"


def _maybe_fault(point: str) -> None:
    """测试用故障注入：半截失败必须整体回滚，账回到登记前。"""
    if os.environ.get("TIMESLEW_FAULT") == point:
        raise RuntimeError(f"注入故障：{point}")


def get_policy(conn) -> dict:
    row = conn.execute("SELECT * FROM drift_policy WHERE id=1").fetchone()
    return {
        "臂": row["arm"],
        "口径": "登记漂移即暂停拧拨" if row["arm"] == "暂停" else "漂移只记账，不打断校时",
        "关闭漂移动作": row["close_action"],
        "解冻策略": (
            "关闭漂移不解冻，须显式解冻"
            if row["arm"] == "暂停" and row["close_action"] == "保持冻结"
            else "关闭漂移按口径自动解冻"
            if row["arm"] == "暂停"
            else "旁观臂不冻结，无解冻动作"
        ),
        "更新于": row["updated_at"],
    }


def set_policy(conn, arm: str | None = None, close_action: str | None = None) -> dict:
    row = conn.execute("SELECT * FROM drift_policy WHERE id=1").fetchone()
    new_arm = arm if arm is not None else row["arm"]
    new_close = close_action if close_action is not None else row["close_action"]
    if new_arm not in ARMS:
        raise HTTPException(400, f"臂只能是 {'/'.join(ARMS)}")
    if new_close not in CLOSE_ACTIONS:
        raise HTTPException(400, f"关闭漂移动作只能是 {'/'.join(CLOSE_ACTIONS)}")
    if arm is not None and arm != row["arm"]:
        open_n = conn.execute(
            "SELECT COUNT(*) AS c FROM sync_tickets WHERE status='在途'"
        ).fetchone()["c"]
        if open_n:
            # 口径只许一种：在途期间切口径会让同一夹具得出两种放行结论。
            raise HTTPException(409, "有在途校时单，放行口径锁定；先收口或回滚再切口径")
    conn.execute(
        "UPDATE drift_policy SET arm=?, close_action=?, updated_at=? WHERE id=1",
        (new_arm, new_close, now_iso()),
    )
    return get_policy(conn)


def open_ticket_for_device(conn, device_id: int):
    return conn.execute(
        "SELECT * FROM sync_tickets WHERE device_id=? AND status='在途' ORDER BY id DESC LIMIT 1",
        (device_id,),
    ).fetchone()


def _frozen_drifts_for_ticket(conn, ticket_id: int) -> list:
    return conn.execute(
        "SELECT * FROM drift_rows WHERE ticket_id=? AND frozen=1 ORDER BY id",
        (ticket_id,),
    ).fetchall()


def _frozen_drifts_for_device(conn, device_id: int) -> list:
    return conn.execute(
        "SELECT * FROM drift_rows WHERE device_id=? AND frozen=1 ORDER BY id",
        (device_id,),
    ).fetchall()


def pending_drifts_for_device(conn, device_id: int) -> list:
    return conn.execute(
        "SELECT * FROM drift_rows WHERE device_id=? AND status='待核' ORDER BY id",
        (device_id,),
    ).fetchall()


def _cell(arm: str, frozen: bool) -> str:
    if arm == "旁观":
        return "旁观记账/不打断校时/拧拨可走"
    return "暂停冻结/拧拨拒绝" if frozen else "未冻结/拧拨放行"


def verdict(conn, ticket) -> dict:
    """校时单层面的唯一放行口径。拧表、拨表、收口都只认这一处结论。"""
    policy = get_policy(conn)
    arm = policy["臂"]
    if ticket is None:
        return {
            "校时单": None,
            "设备": None,
            "口径": arm,
            "解冻策略": policy["解冻策略"],
            "放行": False,
            "原因": "无校时单",
            "冻结": False,
            "冻结漂移": None,
            "待核漂移": [],
            "对读漂移格": _cell(arm, False),
        }
    pending = [d["id"] for d in pending_drifts_for_device(conn, ticket["device_id"])]
    frozen_rows = _frozen_drifts_for_ticket(conn, ticket["id"]) if ticket["id"] else []
    if ticket["frozen_by_drift_id"] is not None:
        known = {d["id"] for d in frozen_rows}
        if ticket["frozen_by_drift_id"] not in known:
            row = conn.execute(
                "SELECT * FROM drift_rows WHERE id=?", (ticket["frozen_by_drift_id"],)
            ).fetchone()
            if row is not None:
                frozen_rows = list(frozen_rows) + [row]
    # 旁观臂没有冻结语义：旧臂遗留的 frozen 标记不得冒充冻结。
    frozen = bool(frozen_rows) and arm == "暂停"
    base = {
        "校时单": ticket["id"],
        "设备": ticket["device_id"],
        "模式": ticket["mode"],
        "口径": arm,
        "解冻策略": policy["解冻策略"],
        "冻结": frozen,
        "冻结漂移": frozen_rows[0]["id"] if frozen_rows else None,
        "待核漂移": pending,
        "对读漂移格": _cell(arm, frozen),
    }
    if ticket["status"] != "在途":
        base.update({"放行": False, "原因": f"校时单不在途（{ticket['status']}）"})
        return base
    if arm == "旁观":
        base.update(
            {
                "放行": True,
                "原因": (
                    "旁观口径：漂移只记账不打断校时，拧拨放行"
                    if pending
                    else "旁观口径：无待核漂移，拧拨放行"
                ),
            }
        )
        return base
    if frozen:
        base.update(
            {
                "放行": False,
                "原因": f"暂停臂：漂移#{frozen_rows[0]['id']} 冻结中，拧拨拒绝",
            }
        )
        return base
    base.update({"放行": True, "原因": "暂停臂：无冻结漂移，拧拨放行"})
    return base


def verdict_for_ticket_id(conn, ticket_id: int) -> dict:
    ticket = conn.execute("SELECT * FROM sync_tickets WHERE id=?", (ticket_id,)).fetchone()
    if ticket is None:
        raise HTTPException(404, "校时单不存在")
    return verdict(conn, ticket)


def require_release(conn, ticket) -> dict:
    v = verdict(conn, ticket)
    if not v["放行"]:
        raise HTTPException(409, v["原因"])
    return v


def drift_verdict(conn, drift) -> dict:
    """漂移行层面的放行结论：读侧复核「登记漂移后还能不能拧」。"""
    policy = get_policy(conn)
    arm = policy["臂"]
    if arm == "旁观":
        release, reason = True, "旁观口径：漂移只记账，不打断校时"
    elif drift["frozen"]:
        release, reason = False, f"暂停臂：漂移#{drift['id']} 冻结中，拧拨拒绝"
    elif drift["status"] == "待核":
        release, reason = True, "暂停臂：登记时无在途校时单，未触发暂停闸"
    else:
        release, reason = True, "暂停臂：未冻结，不阻断拧拨"
    return {
        "漂移": drift["id"],
        "设备": drift["device_id"],
        "校时单": drift["ticket_id"],
        "口径": arm,
        "冻结": bool(drift["frozen"]),
        "解冻策略": policy["解冻策略"],
        "放行": release,
        "放行结论": "放行" if release else "拒绝",
        "原因": reason,
        "对读漂移格": _cell(arm, bool(drift["frozen"])),
    }


def register_drift(conn, device_id: int, gap_ms: int, note: str) -> dict:
    """登记漂移：同一写事务内完成记账与冻结；任何一步失败整体回滚。"""
    policy = get_policy(conn)
    device = conn.execute("SELECT * FROM devices WHERE id=?", (device_id,)).fetchone()
    if not device:
        raise HTTPException(404, "设备不存在")
    ticket = open_ticket_for_device(conn, device_id)
    frozen = 0
    cur = conn.execute(
        "INSERT INTO drift_rows(device_id, ticket_id, status, gap_ms, at, note, frozen) VALUES (?,?,?,?,?,?,0)",
        (device_id, ticket["id"] if ticket else None, "待核", gap_ms, now_iso(), note),
    )
    drift_id = cur.lastrowid
    _maybe_fault("漂移插入后")
    # 空闲态登记不触发暂停闸：只有校时中、且在途单存在时才冻结。
    if policy["臂"] == "暂停" and ticket is not None and device["sync_state"] == "校时中":
        conn.execute("UPDATE drift_rows SET frozen=1 WHERE id=?", (drift_id,))
        conn.execute(
            "UPDATE sync_tickets SET frozen_by_drift_id=? WHERE id=?",
            (drift_id, ticket["id"]),
        )
        frozen = 1
        conn.execute(
            "INSERT INTO align_bucket(kind, ref_id, projection, at) VALUES (?,?,?,?)",
            ("冻结旁读", drift_id, f"暂停臂/设备{device_id}/单#{ticket['id']}/冻结", now_iso()),
        )
        _maybe_fault("冻结写入后")
    row = conn.execute("SELECT * FROM drift_rows WHERE id=?", (drift_id,)).fetchone()
    return {
        "漂移": dict(row),
        "冻结": bool(frozen),
        "口径": policy["臂"],
        "解冻策略": policy["解冻策略"],
        "放行结论": drift_verdict(conn, row),
        "校时单放行结论": verdict(conn, ticket) if ticket else None,
    }


def _clear_ticket_freeze_pointer(conn, drift) -> None:
    if drift["ticket_id"] is None:
        return
    ticket = conn.execute(
        "SELECT * FROM sync_tickets WHERE id=?", (drift["ticket_id"],)
    ).fetchone()
    if ticket is None:
        return
    if ticket["frozen_by_drift_id"] != drift["id"]:
        return
    remaining = conn.execute(
        "SELECT id FROM drift_rows WHERE ticket_id=? AND frozen=1 ORDER BY id DESC LIMIT 1",
        (drift["ticket_id"],),
    ).fetchone()
    conn.execute(
        "UPDATE sync_tickets SET frozen_by_drift_id=? WHERE id=?",
        (remaining["id"] if remaining else None, ticket["id"]),
    )


def unfreeze_drift(conn, drift, note: str) -> None:
    conn.execute(
        "UPDATE drift_rows SET frozen=0, released_at=?, release_note=? WHERE id=?",
        (now_iso(), note, drift["id"]),
    )
    _clear_ticket_freeze_pointer(conn, drift)


def close_drift(conn, drift_id: int) -> dict:
    policy = get_policy(conn)
    drift = conn.execute("SELECT * FROM drift_rows WHERE id=?", (drift_id,)).fetchone()
    if drift is None:
        raise HTTPException(404, "漂移行不存在")
    if drift["status"] != "待核":
        raise HTTPException(409, "漂移行已核，不可重复关闭")
    unfroze = False
    release_note = None
    # 关闭漂移绝不默默解冻：只有口径被显式设为「自动解冻」时才解冻。
    if drift["frozen"] and policy["臂"] == "暂停":
        if policy["关闭漂移动作"] == "自动解冻":
            unfroze = True
            release_note = "按显式口径自动解冻"
            unfreeze_drift(conn, drift, release_note)
        else:
            release_note = "关闭漂移不解冻（口径=保持冻结），须显式解冻"
    conn.execute(
        "UPDATE drift_rows SET status='已核', closed_at=?, release_note=? WHERE id=?",
        (now_iso(), release_note, drift_id),
    )
    row = conn.execute("SELECT * FROM drift_rows WHERE id=?", (drift_id,)).fetchone()
    return {
        "漂移": dict(row),
        "口径": policy["臂"],
        "解冻": unfroze,
        "解冻策略": policy["解冻策略"],
        "放行结论": drift_verdict(conn, row),
    }


def release_drift(conn, drift_id: int, note: str) -> dict:
    drift = conn.execute("SELECT * FROM drift_rows WHERE id=?", (drift_id,)).fetchone()
    if drift is None:
        raise HTTPException(404, "漂移行不存在")
    if not drift["frozen"]:
        raise HTTPException(409, "该漂移未冻结，无需解冻")
    unfreeze_drift(conn, drift, note or "显式解冻")
    row = conn.execute("SELECT * FROM drift_rows WHERE id=?", (drift_id,)).fetchone()
    return {
        "漂移": dict(row),
        "口径": get_policy(conn)["臂"],
        "解冻": True,
        "放行结论": drift_verdict(conn, row),
    }


def drift_cell(conn, drift) -> dict:
    """对读漂移格：与放行结论由同一函数产出，保证同屏对齐。"""
    dv = drift_verdict(conn, drift)
    return {
        "格": dv["对读漂移格"],
        "放行": dv["放行"],
        "放行结论": dv["放行结论"],
        "原因": dv["原因"],
    }
