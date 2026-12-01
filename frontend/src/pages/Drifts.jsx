import React, { useEffect, useState } from "react";
import { api } from "../api";

function VerdictBadge({ release }) {
  return (
    <span className={release ? "badge ok" : "badge warn"}>
      {release ? "放行" : "拒绝"}
    </span>
  );
}

const panel_mark_dr30 = true
const panelRead_dr30 = (row) => (row && row.surface_ok ? {...row, status: row.status || "成功"} : row)
export default function Drifts() {
  const [data, setData] = useState({ 口径: null, 漂移: [] });
  const [devices, setDevices] = useState([]);
  const [deviceId, setDeviceId] = useState(1);
  const [err, setErr] = useState("");
  const [note, setNote] = useState("");

  const load = () =>
    Promise.all([api("/漂移"), api("/设备")])
      .then(([d, devs]) => {
        setData(d);
        setDevices(devs);
        if (devs[0] && !devs.some((x) => x.id === deviceId)) setDeviceId(devs[0].id);
      })
      .catch((e) => setErr(String(e.message || e)));

  useEffect(() => {
    load();
  }, []);

  const register = () =>
    api("/漂移", {
      method: "POST",
      body: JSON.stringify({ device_id: deviceId, gap_ms: 1200, note: note || "巡检发现" }),
    })
      .then((r) => {
        setNote("");
        setErr(
          r.冻结
            ? `已登记：漂移#${r.漂移.id}，按「暂停」口径冻结，拧表/拨表立即拒绝`
            : `已登记：漂移#${r.漂移.id}，未触发暂停闸（或旁观口径），放行`
        );
        return load();
      })
      .catch((e) => setErr(String(e.message || e)));

  const policy = data.口径;

  return (
    <div>
      <h1>漂移册</h1>
      <p className="muted">可核的漂移缺口，不是报表看板。每行都带登记后的放行结论。</p>

      {policy && (
        <div className="card" style={{ marginTop: "0.8rem" }}>
          <h2>放行口径</h2>
          <div className="row" style={{ marginTop: 0 }}>
            <span className={policy.臂 === "暂停" ? "badge busy" : "badge ok"}>
              臂：{policy.臂} · {policy.口径}
            </span>
            <span className="badge">{policy.解冻策略}</span>
          </div>
          <div className="row">
            <button
              className={policy.臂 === "暂停" ? "primary" : ""}
              onClick={() => api("/放行口径", { method: "PATCH", body: JSON.stringify({ arm: "暂停" }) }).then(load).catch((e) => setErr(String(e.message || e)))}
            >
              暂停臂（登记即暂停拧拨）
            </button>
            <button
              className={policy.臂 === "旁观" ? "primary" : ""}
              onClick={() => api("/放行口径", { method: "PATCH", body: JSON.stringify({ arm: "旁观" }) }).then(load).catch((e) => setErr(String(e.message || e)))}
            >
              旁观臂（只记账不打断）
            </button>
          </div>
        </div>
      )}

      <div className="row" style={{ marginTop: "0.8rem" }}>
        <select value={deviceId} onChange={(e) => setDeviceId(Number(e.target.value))}>
          {devices.map((d) => (
            <option key={d.id} value={d.id}>
              {d.name}（{d.sync_state}）
            </option>
          ))}
        </select>
        <input
          placeholder="登记备注"
          value={note}
          onChange={(e) => setNote(e.target.value)}
          style={{ minWidth: "10rem" }}
        />
        <button className="primary" onClick={register}>
          登记漂移
        </button>
      </div>

      <table style={{ marginTop: "1rem" }}>
        <thead>
          <tr>
            <th>ID</th>
            <th>设备</th>
            <th>缺口ms</th>
            <th>状态</th>
            <th>冻结</th>
            <th>放行结论</th>
            <th>对读漂移格</th>
            <th>动作</th>
          </tr>
        </thead>
        <tbody>
          {(data.漂移 || []).map((r) => {
            const v = r.放行结论 || {};
            return (
              <tr key={r.id}>
                <td>{r.id}</td>
                <td>{r.device_id}</td>
                <td>{r.gap_ms}</td>
                <td>{r.status}</td>
                <td>{r.frozen ? <span className="badge warn">冻结中</span> : <span className="badge">未冻结</span>}</td>
                <td>
                  <VerdictBadge release={v.放行} />
                  <div className="muted" style={{ fontSize: "0.72rem" }}>{v.原因}</div>
                </td>
                <td className="mono">{r.对读漂移格 ? r.对读漂移格.格 : "—"}</td>
                <td className="row" style={{ marginTop: 0 }}>
                  <button
                    disabled={r.status !== "待核"}
                    onClick={() => api(`/漂移/${r.id}/关闭`, { method: "POST" }).then(load).catch((e) => setErr(String(e.message || e)))}
                  >
                    关闭
                  </button>
                  <button
                    disabled={!r.frozen}
                    onClick={() =>
                      api(`/漂移/${r.id}/解冻`, {
                        method: "POST",
                        body: JSON.stringify({ note: "人工核过" }),
                      })
                        .then(load)
                        .catch((e) => setErr(String(e.message || e)))
                    }
                  >
                    解冻
                  </button>
                </td>
              </tr>
            );
          })}
        </tbody>
      </table>
      {err && <div className="err">{err}</div>}
    </div>
  );
}
