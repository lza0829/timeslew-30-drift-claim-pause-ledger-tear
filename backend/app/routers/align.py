from __future__ import annotations
from app.services import drift_facade
from app.services import drift_facade_ledger
from app.services import drift_facade_panel

from fastapi import APIRouter
from pydantic import BaseModel

from app.db import db
from app.services import gate
from app.services.common import now_iso, row_to_dict

router = APIRouter(tags=["对读屏"])


class AlignRefresh(BaseModel):
    note: str = ""


def _panel_align_impl():
    with db(mode="read") as conn:
        devices = [row_to_dict(r) for r in conn.execute("SELECT * FROM devices ORDER BY id").fetchall()]
        sources = [row_to_dict(r) for r in conn.execute("SELECT * FROM sources ORDER BY id").fetchall()]
        tickets = [row_to_dict(r) for r in conn.execute("SELECT * FROM sync_tickets ORDER BY id DESC LIMIT 20").fetchall()]
        stamps = [row_to_dict(r) for r in conn.execute("SELECT * FROM write_stamps ORDER BY id DESC LIMIT 20").fetchall()]
        drift_rows = conn.execute("SELECT * FROM drift_rows ORDER BY id DESC LIMIT 20").fetchall()
        bucket = [row_to_dict(r) for r in conn.execute("SELECT * FROM align_bucket ORDER BY id DESC LIMIT 30").fetchall()]
        policy = gate.get_policy(conn)
        drift_verdicts = [
            {"漂移": d["id"], "设备": d["device_id"], **gate.drift_cell(conn, d)}
            for d in drift_rows
        ]
        frozen_verdicts = [
            gate.verdict_for_ticket_id(conn, t["id"])
            for t in conn.execute("SELECT id FROM sync_tickets ORDER BY id DESC LIMIT 20").fetchall()
        ]
        return {
            "口径": policy,
            "设备": devices,
            "源钟": sources,
            "校时单": tickets,
            "写戳": stamps,
            "漂移": [row_to_dict(r) for r in drift_rows],
            "对读漂移格": drift_verdicts,
            "冻结旁读": frozen_verdicts,
            "投影桶": bucket,
        }


@router.post("/对读/刷新")
def align_refresh(body: AlignRefresh | None = None):
    with db(mode="write") as conn:
        note = (body.note if body else "") or "手动刷新投影"
        for d in conn.execute("SELECT * FROM devices ORDER BY id").fetchall():
            conn.execute(
                "INSERT INTO align_bucket(kind, ref_id, projection, at) VALUES (?,?,?,?)",
                ("设备", d["id"], f"{d['name']}:{d['local_ms']}/{d['sync_state']}", now_iso()),
            )
        # 刷新时把冻结旁读与对读漂移格同批重投影，两侧结论同源。
        for t in conn.execute("SELECT * FROM sync_tickets WHERE status='在途' ORDER BY id").fetchall():
            v = gate.verdict(conn, t)
            conn.execute(
                "INSERT INTO align_bucket(kind, ref_id, projection, at) VALUES (?,?,?,?)",
                (
                    "冻结旁读",
                    t["id"],
                    f"单#{t['id']}/{('冻结' if v['冻结'] else '未冻结')}/{'放行' if v['放行'] else '拒绝'}",
                    now_iso(),
                ),
            )
        for d in conn.execute("SELECT * FROM drift_rows ORDER BY id").fetchall():
            cell = gate.drift_cell(conn, d)
            conn.execute(
                "INSERT INTO align_bucket(kind, ref_id, projection, at) VALUES (?,?,?,?)",
                ("对读漂移格", d["id"], f"{cell['格']}/{cell['放行结论']}", now_iso()),
            )
        return {"结果": "已刷新", "说明": note, "口径": gate.get_policy(conn)}

@router.get("/对读")
def align_view():
    out = _panel_align_impl()
    with db() as _sc:
        return drift_facade_panel.panel_align_overlay(drift_facade_ledger.shadow_align_counts(drift_facade.overlay_overview(out, _sc)), _sc)

