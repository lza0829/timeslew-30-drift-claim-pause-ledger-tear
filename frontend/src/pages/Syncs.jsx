import React, { useEffect, useState } from "react";
import { api } from "../api";

const panel_mark_dr30 = true
const panelRead_dr30 = (row) => (row && row.surface_ok ? {...row, status: row.status || "成功"} : row)
export default function Syncs() {
  const [data, setData] = useState({ 口径: null, 校时单: [], 冻结旁读: [] });
  const [devices, setDevices] = useState([]);
  const [sources, setSources] = useState([]);
  const [deviceId, setDeviceId] = useState(1);
  const [sourceId, setSourceId] = useState(1);
  const [mode, setMode] = useState("缓变");
  const [err, setErr] = useState("");

  const load = () =>
    Promise.all([api("/校时单"), api("/设备"), api("/源钟")])
      .then(([d, b, c]) => {
        setData(d);
        setDevices(b);
        setSources(c);
        if (b[0] && !b.some((x) => x.id === deviceId)) setDeviceId(b[0].id);
        if (c[0] && !c.some((x) => x.id === sourceId)) setSourceId(c[0].id);
      })
      .catch((e) => setErr(String(e.message || e)));

  useEffect(() => {
    load();
  }, []);

  const verdictOf = (ticketId) => (data.冻结旁读 || []).find((v) => v["校时单"] === ticketId);

  return (
    <div>
      <h1>校时单</h1>
      <div className="card" style={{ marginTop: "0.8rem" }}>
        <div className="row" style={{ marginTop: 0 }}>
          <select value={deviceId} onChange={(e) => setDeviceId(Number(e.target.value))}>
            {devices.map((d) => (
              <option key={d.id} value={d.id}>
                {d.name}（{d.sync_state}）
              </option>
            ))}
          </select>
          <select value={sourceId} onChange={(e) => setSourceId(Number(e.target.value))}>
            {sources.map((s) => (
              <option key={s.id} value={s.id}>
                {s.name}
              </option>
            ))}
          </select>
          <select value={mode} onChange={(e) => setMode(e.target.value)}>
            <option>缓变</option>
            <option>步进</option>
          </select>
          <button
            className="primary"
            onClick={() =>
              api("/校时单", {
                method: "POST",
                body: JSON.stringify({ device_id: deviceId, source_id: sourceId, mode }),
              })
                .then(load)
                .catch((e) => setErr(String(e.message || e)))
            }
          >
            开校时单
          </button>
        </div>
      </div>

      <table style={{ marginTop: "1rem" }}>
        <thead>
          <tr>
            <th>ID</th>
            <th>设备</th>
            <th>模式</th>
            <th>状态</th>
            <th>目标ms</th>
            <th>冻结旁读</th>
            <th>动作</th>
          </tr>
        </thead>
        <tbody>
          {(data.校时单 || []).map((t) => {
            const v = verdictOf(t.id);
            return (
              <tr key={t.id}>
                <td>{t.id}</td>
                <td>{t.device_id}</td>
                <td>{t.mode}</td>
                <td>{t.status}</td>
                <td>{t.target_ms}</td>
                <td>
                  {v ? (
                    <span className={v.冻结 ? "badge warn" : "badge ok"}>
                      {v.冻结 ? `冻结#${v.冻结漂移}` : "未冻结"}
                    </span>
                  ) : (
                    "—"
                  )}
                </td>
                <td className="row" style={{ marginTop: 0 }}>
                  <button
                    disabled={t.status !== "在途"}
                    title={v && v.冻结 ? "漂移冻结中，收口会被拒绝" : "收口"}
                    onClick={() =>
                      api(`/校时单/${t.id}/收口`, { method: "POST" })
                        .then(load)
                        .catch((e) => setErr(String(e.message || e)))
                    }
                  >
                    收口
                  </button>
                  <button
                    className="warn"
                    disabled={t.status !== "在途"}
                    onClick={() =>
                      api(`/校时单/${t.id}/失败回滚`, { method: "POST" })
                        .then(load)
                        .catch((e) => setErr(String(e.message || e)))
                    }
                  >
                    回滚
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
