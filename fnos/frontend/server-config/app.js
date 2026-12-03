"use strict";
const $ = (id) => document.getElementById(id);
const FIELDS = ["CD_PUBLIC_HOST", "CD_INTERNAL_IP", "CD_SIGNAL_PORT", "CD_TURN_PORT", "CD_MIN_PORT", "CD_MAX_PORT",
  "CD_CERT_SOURCE", "CD_FNOS_CERT", "CD_ADMIN_USER", "CD_ADMIN_PASS",
  "CD_ALLOW_TOKENLESS", "CD_TURN_SESSION_MBPS", "CD_TURN_TOTAL_MBPS", "CD_TURN_DEVICE_QUOTA",
  "CD_TURN_TOTAL_QUOTA", "CD_MAX_CONNECTIONS", "CD_CONN_PER_IP_PER_MIN"];
const STATE_TEXT = { running: "运行中", stopped: "已停止", skipped: "未启动（配置未就绪）" };
const NAMES = { crossdesk_server: "信令服务", turnserver: "STUN/TURN 中继" };
let original = {};
let editing = false;   // 用户正在编辑表单时，定时刷新不覆盖输入

function stateText(s) {
  if (s && s.startsWith("failed:")) return "异常退出（退出码 " + s.slice(7) + "）";
  return STATE_TEXT[s] || s || "未知";
}

function getField(f) { const el = $(f); return el.type === "checkbox" ? (el.checked ? "1" : "0") : el.value.trim(); }
function setField(f, v) { const el = $(f); if (el.type === "checkbox") el.checked = v === "1"; else el.value = v; }

async function load() {
  let info;
  try {
    const r = await fetch("api/info", { cache: "no-store" });
    info = await r.json();
    if (!r.ok) throw new Error(info.error || r.statusText);
  } catch (err) {
    $("status-badge").textContent = "无法连接（服务可能正在重启）";
    $("status-badge").className = "badge warn";
    return;
  }
  const s = info.settings || {};
  original = s;
  if (!editing) {
    for (const f of FIELDS) if ($(f) && f !== "CD_FNOS_CERT") setField(f, s[f] ?? "");
    $("CD_ADMIN_PASS").value = "";
    const sel = $("CD_FNOS_CERT");
    sel.replaceChildren(new Option("（不使用）", ""), ...(info.certs || []).map((c) => new Option(c, c)));
    sel.value = s.CD_FNOS_CERT || "";
  }
  $("CD_ADMIN_PASS").placeholder = s.CD_ADMIN_PASS_SET === "true" ? "已设置，留空表示不修改" : "未设置";
  $("form").querySelectorAll("input,select,button").forEach((el) => (el.disabled = !info.isAdmin));
  ["btn-start", "btn-stop", "btn-restart"].forEach((id) => ($(id).disabled = !info.isAdmin));
  $("admin-only").hidden = !!info.isAdmin;

  const hint = info.clientHint || {};
  $("hint-host").textContent = hint.host || "（请先填写公网地址）";
  $("hint-port").textContent = hint.port || "—";
  $("rootca").hidden = s.CD_CERT_SOURCE !== "selfsigned" || !hint.host;
  const adminOn = !!s.CD_ADMIN_USER;
  $("admin-link").classList.toggle("disabled", !adminOn);
  $("admin-off").hidden = adminOn;

  const st = info.status || {};
  $("status").replaceChildren(...Object.entries(st).map(([k, v]) => {
    const d = document.createElement("div");
    d.textContent = (NAMES[k] || k) + "：" + stateText(v);
    d.className = v === "running" ? "ok" : (v || "").startsWith("failed:") ? "bad" : "muted";
    return d;
  }));
  const vals = Object.values(st);
  const badge = $("status-badge");
  if (!hint.host) { badge.textContent = "待配置"; badge.className = "badge warn"; }
  else if (vals.some((v) => (v || "").startsWith("failed:"))) { badge.textContent = "异常"; badge.className = "badge bad"; }
  else if (vals.length && vals.every((v) => v === "running")) { badge.textContent = "运行中"; badge.className = "badge ok"; }
  else { badge.textContent = "未完全启动"; badge.className = "badge warn"; }
  $("log").textContent = (info.logTail || []).join("\n");
  loadTokens(!!info.isAdmin, s, hint);
}

async function tokensApi(path, body) {
  const init = body === undefined ? { cache: "no-store" }
    : { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) };
  const r = await fetch("api/tokens" + path, init);
  const j = await r.json().catch(() => ({}));
  if (!r.ok) throw new Error(j.message || j.error || r.statusText);
  return j;
}

function fmtTime(s) { return s ? new Date(s * 1000).toLocaleString() : "从未"; }

async function loadTokens(isAdminUser, settings, hint) {
  $("tokens-admin-only").hidden = isAdminUser;
  $("tokens-form").hidden = !isAdminUser;
  const banner = $("tokens-banner");
  if (!isAdminUser) { $("tokens-rows").replaceChildren(); banner.hidden = true; return; }
  let data;
  try { data = await tokensApi(""); }
  catch (err) { banner.textContent = "读取令牌失败：" + err.message; banner.hidden = false; return; }
  const active = data.tokens.filter((t) => !t.revoked);
  if (settings.CD_ALLOW_TOKENLESS === "1") {
    banner.textContent = "当前允许不带令牌的客户端连接，任何人都能使用本服务器。建议在下面的设置里关闭。";
    banner.hidden = false;
  } else if (!active.length) {
    banner.textContent = "还没有有效的访问令牌，所有客户端都会被拒绝。请先新建一个。";
    banner.hidden = false;
  } else banner.hidden = true;
  const r = data.rejected_24h;
  $("tokens-rejected").textContent = `${r.missing + r.invalid + r.banned} 次（未带令牌 ${r.missing}，令牌无效 ${r.invalid}，封禁中 ${r.banned}）`;
  const sample = active[0] ? active[0].token : "<令牌>";
  $("tokens-example").textContent = hint.host ? `${hint.host}/?token=${sample}` : "（请先填写公网地址）";
  $("tokens-rows").replaceChildren(...data.tokens.map((t) => {
    const tr = document.createElement("tr");
    const td = (text) => { const c = document.createElement("td"); c.textContent = text; tr.append(c); return c; };
    td(t.name);
    const tok = td(t.token.slice(0, 8) + "…"); tok.className = "mono";
    td(t.revoked ? "已吊销" : "有效");
    td(fmtTime(t.last_used_at) + (t.last_used_ip ? " " + t.last_used_ip : ""));
    const dev = td(String(t.device_count));
    const ops = td("");
    const btn = (label, fn) => { const b = document.createElement("button"); b.type = "button"; b.className = "secondary small"; b.textContent = label; b.onclick = fn; ops.append(b); };
    btn("显示", () => (tok.textContent = t.token));
    btn("复制", async () => { try { await navigator.clipboard.writeText(t.token); toast("已复制"); } catch { toast("复制失败，请点“显示”后手动复制", true); } });
    btn("设备", async () => {
      try {
        const d = await tokensApi(`/${t.id}/devices`);
        dev.textContent = d.devices.length ? d.devices.map((x) => `${x.device_id}${x.online ? "（在线）" : ""}`).join("、") : "无";
      } catch (err) { toast(err.message, true); }
    });
    btn("改名", async () => { const n = prompt("新名称", t.name); if (n && n.trim() !== t.name) await tokenAction(`/${t.id}/rename`, { name: n.trim() }); });
    btn(t.revoked ? "恢复" : "吊销", () => tokenAction(`/${t.id}/${t.revoked ? "restore" : "revoke"}`, {}));
    btn("删除", async () => { if (confirm(`删除令牌“${t.name}”？用它的设备会立即断开。`)) await tokenAction(`/${t.id}/delete`, {}); });
    return tr;
  }));
}

async function tokenAction(path, body) {
  try { await tokensApi(path, body); toast("已完成"); load(); }
  catch (err) { toast(err.message, true); }
}

$("tokens-form").addEventListener("submit", async (e) => {
  e.preventDefault();
  const name = $("tokens-name").value.trim();
  if (!name) return toast("请填写名称", true);
  try { const t = await tokensApi("", { name }); $("tokens-name").value = ""; toast("已创建：" + t.name); load(); }
  catch (err) { toast(err.message, true); }
});

async function post(path, body) {
  let r;
  try {
    r = await fetch(path, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) });
  } catch (err) {
    // 重启会把本页面的后端也一起重启，请求可能在响应前被断开，按“已提交”处理
    return { ok: "已提交，服务正在重启" };
  }
  const j = await r.json().catch(() => ({}));
  if (!r.ok) throw new Error(j.error || r.statusText);
  return j;
}

$("form").addEventListener("focusin", () => (editing = true));
$("form").addEventListener("submit", async (e) => {
  e.preventDefault();
  const upd = {};
  for (const f of FIELDS) {
    const v = getField(f);
    if (f === "CD_ADMIN_PASS" && v === "") continue;   // 留空表示不改密码
    if (v !== (original[f] ?? "")) upd[f] = v;
  }
  // 清空用户名表示关闭管理后台，密码也要一起清空
  if (upd.CD_ADMIN_USER === "") upd.CD_ADMIN_PASS = "";
  if (!Object.keys(upd).length) return toast("没有修改");
  if (upd.CD_ALLOW_TOKENLESS === "1" && !confirm("打开后任何人都能使用本服务器的信令和中继。确定打开？")) return;
  try {
    const j = await post("api/settings", upd);
    toast(j.ok || "已保存");
    editing = false;
    setTimeout(load, 3000);
  } catch (err) {
    toast("保存失败：" + err.message, true);
  }
});

for (const a of ["start", "stop", "restart"]) {
  $("btn-" + a).addEventListener("click", async () => {
    if (a === "stop" && !confirm("停止后本配置页也会关闭，之后需要在飞牛应用中心里重新启动本应用。确定停止？")) return;
    try { toast((await post("api/action", { action: a })).ok || "已提交"); setTimeout(load, 3000); }
    catch (err) { toast(err.message, true); }
  });
}

$("copy").addEventListener("click", async () => {
  const text = $("hint-host").textContent + ":" + $("hint-port").textContent;
  try { await navigator.clipboard.writeText(text); toast("已复制 " + text); }
  catch { toast("复制失败，请手动复制", true); }
});

let toastTimer;
function toast(msg, bad) {
  const t = $("toast");
  t.textContent = msg;
  t.className = bad ? "bad" : "ok";
  t.hidden = false;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => (t.hidden = true), 4000);
}

load();
setInterval(load, 10000);
