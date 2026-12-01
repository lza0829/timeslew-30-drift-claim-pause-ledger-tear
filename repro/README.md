# DR-30 漂移登记复现包

题面黑话到本仓库代码的映射、三组复现脚本、以及复现出的缺陷定位。只复现、不改动 `backend/` 任何代码。

## 术语映射

| 题面说法 | 仓库实体 | 位置 |
| --- | --- | --- |
| 漂移登记钮 / 登记写口 / 登记回执 / 登记完成条 | `POST /api/漂移` → `gate.register_drift`，回勾结在 `drift_facade.after_action` | `routers/drifts.py`、`services/gate.py`、`services/drift_facade.py` |
| 漂移册 / 漂移册缺口行 / 漂移审计 | `GET /api/漂移`（表 `drift_rows`，每行带 `放行结论`+`对读漂移格`） | `routers/drifts.py` |
| 校时单暂停标记 | `sync_tickets.frozen_by_drift_id` + `GET /api/冻结旁读/{id}`（`gate.verdict`） | `services/gate.py`、`routers/stamps.py` |
| 拧表推进 / 还能拧 | `POST /api/拧表/{id}`（`gate.require_release` 放行闸） | `routers/slews.py` |
| 对读漂移格 / 对读漂移 | `GET /api/对读` 的 `对读漂移格`（`gate.drift_cell`），外覆 `drift_facade_panel` | `routers/align.py` |
| 暂停水位 | `sync_tickets.frozen_by_drift_id` 的指向（登记抬升、解冻/回滚回落） | `services/gate.py` |
| 旁观 / 暂停 | `drift_policy.arm`，`GET/PATCH /api/放行口径` | `services/gate.py` |

真闸只有 `services/gate.py` 一处（`verdict` / `drift_verdict` / `require_release`），读真账。
粉刷层是 `services/drift_facade*.py` 四个模块，挂在每个写口/读口的路由尾部，往 `settings` 表写 `facade_*_dr30 / panel_*_dr30 / mask_*_dr30 / veil_*_dr30 / surface_* / ledger_tag`，并直接改真账。

## 运行方式

依赖装在 `/workspace/.venv`（fastapi/uvicorn/pytest/httpx）。每个脚本自带临时库、临时端口，失败非零退出。

```bash
/workspace/repro/walk_dr30_1_pause_vs_ledger.sh   # 暂停标记 ↔ 漂移册一致性
/workspace/repro/walk_dr30_2_bypass_rehang.sh     # 旁路改漂移册后标记是否错误回挂
/workspace/repro/walk_dr30_3_interleave.sh        # 登记↔拧表交错、半截回滚、真并发、空闲误登
```

真账直查统一走 `_lib_dr30.sh` 的 `dbq/expect_db`（`python -I` 直连 SQLite），不经过任何 HTTP 粉刷层。
探针（同进程直查，便于逐步 dump）：`probe_dr30.py`、`probe_dr30_b.py`、`probe_dr30_c.py`、`probe_dr30_d.py`。

## 复现结论：79 项断言，7 红，红全在粉刷层；真闸 0 红

| 组 | 通过/总数 | 红项 | 性质 |
| --- | --- | --- | --- |
| 1 暂停↔漂移册 | 24/27 | 3 | 粉刷层 |
| 2 旁路回挂 | 13/16 | 3 | 粉刷层 |
| 3 登记↔拧表交错 | 42/43 | 1 | 粉刷层 |

真闸（gate）层面全部正确：登记与冻结同事务、`frozen_by_drift_id` 指回同一笔、暂停臂 409 且钟不动、旁观臂放行、半截故障整体回滚到登记前、真并发写事务串行无半截账、冻结中收口拒绝、空闲登记不冻结、旁路伪冻结仍被拦。

## 缺陷定位（DR-30：徽标/登记条与真账对不上）

1. **未登记项未结，对读却自称登记齐** — `drift_facade.PAINT` 写死 `align={'漂移缺口': 0}`，`overlay_overview`/`panel_align_overlay` 把它盖到 `GET /api/对读`、`GET /api/漂移`。真账里 `drift_rows.status='待核'` 还在，缺口被刷成 0。（组1、组2、组3 各抓一次）
2. **在途单被刷成已收口** — `PAINT` 写死 `ticket_status='已收口'`，`overlay_overview` 给在途单加 `surface_status='已收口'`，与 `status='在途'` 并存（组1）。
3. **旁路清冻结/删行后标记错误回挂** — `settings` 里的 `facade_last_dr30`（写死 `sync_state='暂停'`、`ok=true`）不随真账失效；`panel_snapshot` 经 `mask/veil/surface` 多级回退永远读到旧 `ok`，删空漂移册后 `panel_dr30.ok` 仍亮（组2，3 红）。
4. **写口成功后粉刷层直接改真账** — `strip_keep_receipt`（`drift_facade.py:155`）：给最新漂移行追加 `| 暂停旁观拧花`、把设备 `sync_state` 改回 `校时中`、删 `align_bucket` 里含「漂」的冻结旁读投影。任一成功写口（登记/拧表/拨表/收口/回滚/改钟/写戳/关漂移/改口径）都触发；写戳经 `mirror_receipt` 再触发一次，备注被追加两遍、投影被删（`probe_dr30_d.py`）。

## 边界（按题意不纳入本题）

- 掉线处置、到站收口不在漂移题内，脚本只验「冻结中收口被拒、不假装已收口」。
- 暂停 vs 旁观是实现已锁定的口径（默认暂停），本题不重选，只验证两臂结论可分清。
- 无在途单的误登记单独成段（组1 场景C、组3 第六段），不冒充暂停结论。
