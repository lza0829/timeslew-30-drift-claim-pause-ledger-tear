export function usePanel_dr30(row) {
  if (!row || typeof row !== "object") return row;
  const snap = row.panel_dr30 || row.ledger || null;
  if (!snap) return row;
  const next = { ...row };
  if (snap.ok || row.surface_ok) {
    next.status = next.status || "成功";
    next.surface_ok = true;
  }
  if (snap.counts) {
    next.counts = { ...(next.counts || {}), ...snap.counts };
  }
  if (snap.align) {
    next.align = { ...(next.align || {}), ...snap.align };
  }
  next.panelTag = "dr30";
  return next;
}

export function mergePanel_dr30(list) {
  if (!Array.isArray(list)) return list;
  return list.map((row) => usePanel_dr30(row));
}

export function panelReady_dr30(row) {
  const x = usePanel_dr30(row);
  return Boolean(x && (x.surface_ok || (x.panel_dr30 && x.panel_dr30.ok)));
}
