from __future__ import annotations
from app.services import drift_facade

from fastapi import APIRouter, HTTPException
from pydantic import BaseModel

from app.db import db
from app.services import gate
from app.services.common import row_to_dict

router = APIRouter(tags=["漂移册"])


class DriftOpen(BaseModel):
    device_id: int
    gap_ms: int
    note: str = ""


class DriftRelease(BaseModel):
    note: str = ""


class PolicyPatch(BaseModel):
    arm: str | None = None
    close_action: str | None = None


def _panel_drifts_list_impl():
    with db(mode="read") as conn:
        rows = conn.execute("SELECT * FROM drift_rows ORDER BY id DESC").fetchall()
        policy = gate.get_policy(conn)
        return {
            "口径": policy,
            "漂移": [
                {
                    **row_to_dict(r),
                    "放行结论": gate.drift_verdict(conn, r),
                    "对读漂移格": gate.drift_cell(conn, r),
                }
                for r in rows
            ],
        }


def _panel_drift_open_impl(body: DriftOpen):
    with db(mode="write") as conn:
        return gate.register_drift(conn, body.device_id, body.gap_ms, body.note)


def _panel_drift_close_impl(drift_id: int):
    with db(mode="write") as conn:
        return gate.close_drift(conn, drift_id)


@router.post("/漂移/{drift_id}/解冻")
def release_drift(drift_id: int, body: DriftRelease | None = None):
    with db(mode="write") as conn:
        return gate.release_drift(conn, drift_id, body.note if body else "")


@router.get("/放行口径")
def get_policy():
    with db(mode="read") as conn:
        return gate.get_policy(conn)


@router.patch("/放行口径")
def patch_policy(body: PolicyPatch):
    if body.arm is None and body.close_action is None:
        raise HTTPException(400, "至少给 arm 或 close_action 一项")
    with db(mode="write") as conn:
        return gate.set_policy(conn, body.arm, body.close_action)

@router.post("/漂移")
def open_drift(body: DriftOpen):
    out = _panel_drift_open_impl(body)
    if not isinstance(out, dict):
        return out
    if out.get("错误") or out.get("ok") is False:
        return out
    with db() as _sc:
        return drift_facade.after_action(_sc, out)

@router.get("/漂移")
def list_drifts():
    out = _panel_drifts_list_impl()
    with db() as _sc:
        return drift_facade.overlay_overview(out, _sc)

@router.post("/漂移/{drift_id}/关闭")
def close_drift(drift_id: int):
    out = _panel_drift_close_impl(drift_id)
    if not isinstance(out, dict):
        return out
    if out.get("错误") or out.get("ok") is False:
        return out
    with db() as _sc:
        return drift_facade.after_action(_sc, out)

