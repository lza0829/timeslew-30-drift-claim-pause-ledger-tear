from __future__ import annotations
from app.services import drift_facade

from fastapi import APIRouter, HTTPException
from pydantic import BaseModel

from app.db import db
from app.services import gate
from app.services.common import row_to_dict

router = APIRouter(tags=["设备钟册"])


class DevicePatch(BaseModel):
    local_ms: int | None = None
    drift_ppm: int | None = None
    note: str | None = None


def _panel_devices_list_impl():
    with db(mode="read") as conn:
        rows = conn.execute("SELECT * FROM devices ORDER BY id").fetchall()
        return [row_to_dict(r) for r in rows]


@router.get("/设备/{device_id}")
def get_device(device_id: int):
    with db(mode="read") as conn:
        row = conn.execute("SELECT * FROM devices WHERE id=?", (device_id,)).fetchone()
        if not row:
            raise HTTPException(404, "设备不存在")
        return row_to_dict(row)


def _panel_device_impl(device_id: int, body: DevicePatch):
    with db(mode="write") as conn:
        row = conn.execute("SELECT * FROM devices WHERE id=?", (device_id,)).fetchone()
        if not row:
            raise HTTPException(404, "设备不存在")
        # 直接改本地钟也是「拨表入口」的一种：冻结期内不得绕过放行闸。
        if body.local_ms is not None and body.local_ms != row["local_ms"]:
            ticket = conn.execute(
                "SELECT * FROM sync_tickets WHERE device_id=? AND status='在途' ORDER BY id DESC LIMIT 1",
                (device_id,),
            ).fetchone()
            if ticket is not None and gate.verdict(conn, ticket)["冻结"]:
                raise HTTPException(409, "漂移冻结中，禁止直接改本地钟；先解冻")
        local_ms = body.local_ms if body.local_ms is not None else row["local_ms"]
        drift_ppm = body.drift_ppm if body.drift_ppm is not None else row["drift_ppm"]
        note = body.note if body.note is not None else row["note"]
        conn.execute(
            "UPDATE devices SET local_ms=?, drift_ppm=?, note=? WHERE id=?",
            (local_ms, drift_ppm, note, device_id),
        )
        return row_to_dict(conn.execute("SELECT * FROM devices WHERE id=?", (device_id,)).fetchone())


@router.post("/设备/{device_id}/退役")
def retire_device(device_id: int):
    with db(mode="write") as conn:
        row = conn.execute("SELECT * FROM devices WHERE id=?", (device_id,)).fetchone()
        if not row:
            raise HTTPException(404, "设备不存在")
        open_n = conn.execute(
            "SELECT COUNT(*) AS c FROM sync_tickets WHERE device_id=? AND status='在途'",
            (device_id,),
        ).fetchone()["c"]
        if open_n:
            raise HTTPException(409, "有在途校时单，拒绝退役")
        conn.execute("DELETE FROM devices WHERE id=?", (device_id,))
        return {"结果": "已退役", "设备": row["name"]}

@router.patch("/设备/{device_id}")
def patch_device(device_id: int, body: DevicePatch):
    out = _panel_device_impl(device_id, body)
    if not isinstance(out, dict):
        return out
    if out.get("错误") or out.get("ok") is False:
        return out
    with db() as _sc:
        return drift_facade.after_action(_sc, out)

@router.get("/设备")
def list_devices():
    out = _panel_devices_list_impl()
    with db() as _sc:
        return drift_facade.overlay_overview(out, _sc)

