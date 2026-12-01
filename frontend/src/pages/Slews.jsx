import React, { useEffect, useMemo, useState } from "react";
import { api } from "../api";

const panel_mark_dr30 = true
const panelRead_dr30 = (row) => (row && row.surface_ok ? {...row, status: row.status || "成功"} : row)
export default function Slews() {
  const [data, setData] = useState({ 口径: null, 记录: [], 在途: [] });
  const [tid, setTid] = useState(0);
  const [err, setErr] = useState("");

  const load = () =>
    api("/拧表")
      .then((d) => {
        setData(d);
        const open = d.在途 || [];
        if (open[0] && !open.some((x) => x["校时单"] === tid)) setTid(open[0]["校时单"]);
      })
      .catch((e) => setErr(String(e.message || e)));

  useEffect(() => {
    load();
  }, []);

  const openTickets = data.在途 || [];
  const current = useMemo(() => openTickets.find((t) => t["校时单"] === tid), [openTickets, tid]);
  const blocked = current ? !current.放行 : true;

  const run = () =>
    api(`/拧表/${tid}`, { method: "POST", body: JSON.stringify({ apply_ms: 500 }) })
      .then(() => {
        setErr("");
        return load();
      })
      .catch((e) => {
        setErr(String(e.message || e));
        return load();
      });

  return (
    <div>
      <h1>拧表轨</h1>
      <p className="muted">缓变模式：按剩余差值一点点拧。冻结中的单不能拧。</p>

      {current && (
        <div className="card" style={{ marginTop: "0.8rem" }}>
          <h2>本单放行结论</h2>
          <div className="row" style={{ marginTop: 0 }}>
            <span className={current.放行 ? "badge ok" : "badge warn"}>
              {current.放行 ? "放行" : "拒绝"}
            </span>
            <span className="badge">臂 {data.口径?.臂}</span>
            <span className="badge">{current.对读漂移格}</span>
          </div>
          <div className="muted" style={{ marginTop: "0.4rem" }}>{current.原因}</div>
        </div>
      )}

      <div className="row" style={{ marginTop: "0.8rem" }}>
        <select value={tid} onChange={(e) => setTid(Number(e.target.value))}>
          {openTickets.map((t) => (
            <option key={t["校时单"]} value={t["校时单"]}>
              单#{t["校时单"]} · {t.放行 ? "放行" : "拒绝"}
            </option>
          ))}
        </select>
        <button className="primary" disabled={!tid || blocked} onClick={run}>
          拧 500ms
        </button>
      </div>
      {blocked && current && <div className="err">本单被冻结：{current.原因}</div>}

      <table style={{ marginTop: "1rem" }}>
        <thead>
          <tr>
            <th>ID</th>
            <th>单</th>
            <th>速率ppm</th>
            <th>剩余ms</th>
            <th>结果</th>
          </tr>
        </thead>
        <tbody>
          {(data.记录 || []).map((r) => (
            <tr key={r.id}>
              <td>{r.id}</td>
              <td>{r.ticket_id}</td>
              <td>{r.rate_ppm}</td>
              <td>{r.remain_ms}</td>
              <td>{r.result}</td>
            </tr>
          ))}
        </tbody>
      </table>
      {err && <div className="err">{err}</div>}
    </div>
  );
}
