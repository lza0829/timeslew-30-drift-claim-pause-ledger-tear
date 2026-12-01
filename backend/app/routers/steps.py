from __future__ import annotations
from app.services import drift_facade

from fastapi import APIRouter, HTTPException

from app.db import db
from app.services import gate
from app.services.common import now_iso, row_to_dict

router = APIRouter(tags=["拨表轨"])


def _panel_steps_list_impl():
    with db(mode="read") as conn:
        rows = [row_to_dict(r) for r in conn.execute("SELECT * FROM step_runs ORDER BY id DESC").fetchall()]
        open_tickets = conn.execute(
            "SELECT * FROM sync_tickets WHERE status='在途' ORDER BY id DESC"
        ).fetchall()
        return {
            "口径": gate.get_policy(conn),
            "记录": rows,
            "在途": [gate.verdict(conn, t) for t in open_tickets],
        }


def _panel_step_impl(ticket_id: int):
    with db(mode="write") as conn:
        t = conn.execute("SELECT * FROM sync_tickets WHERE id=?", (ticket_id,)).fetchone()
        if not t:
            raise HTTPException(404, "校时单不存在")
        if t["status"] != "在途":
            raise HTTPException(409, "校时单不在途")
        if t["mode"] != "步进":
            raise HTTPException(409, "本单不是步进模式")
        # 暂停口径下拨表入口与拧表同步拒绝，同一放行口径。
        gate.require_release(conn, t)
        d = conn.execute("SELECT * FROM devices WHERE id=?", (t["device_id"],)).fetchone()
        before = d["local_ms"]
        after = t["target_ms"]
        conn.execute("UPDATE devices SET local_ms=?, drift_ppm=? WHERE id=?", (after, 0, d["id"]))
        cur = conn.execute(
            "INSERT INTO step_runs(ticket_id, before_ms, after_ms, at, result) VALUES (?,?,?,?,?)",
            (ticket_id, before, after, now_iso(), "步进完成"),
        )
        return row_to_dict(conn.execute("SELECT * FROM step_runs WHERE id=?", (cur.lastrowid,)).fetchone())

@router.post("/拨表/{ticket_id}")
def run_step(ticket_id: int):
    out = _panel_step_impl(ticket_id)
    if not isinstance(out, dict):
        return out
    if out.get("错误") or out.get("ok") is False:
        return out
    with db() as _sc:
        return drift_facade.after_action(_sc, out)

@router.get("/拨表")
def list_steps():
    out = _panel_steps_list_impl()
    with db() as _sc:
        return drift_facade.overlay_overview(out, _sc)

