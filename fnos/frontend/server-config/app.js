"use strict";
const $ = (id) => document.getElementById(id);
const FIELDS = ["CD_PUBLIC_HOST", "CD_INTERNAL_IP", "CD_SIGNAL_PORT", "CD_TURN_PORT", "CD_MIN_PORT", "CD_MAX_PORT",
  "CD_CERT_SOURCE", "CD_FNOS_CERT", "CD_ADMIN_USER", "CD_ADMIN_PASS"];
const STATE_TEXT = { running: "运行中", stopped: "已停止", skipped: "未启动（配置未就绪）" };
const NAMES = { crossdesk_server: "信令服务", turnserver: "STUN/TURN 中继" };
let original = {};
let editing = false;   // 用户正在编辑表单时，定时刷新不覆盖输入

function stateText(s) {
  if (s && s.startsWith("failed:")) return "异常退出（退出码 " + s.slice(7) + "）";
  return STATE_TEXT[s] || s || "未知";
}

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
    for (const f of FIELDS) if ($(f) && f !== "CD_FNOS_CERT") $(f).value = s[f] ?? "";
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
}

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
    const v = $(f).value.trim();
    if (f === "CD_ADMIN_PASS" && v === "") continue;   // 留空表示不改密码
    if (v !== (original[f] ?? "")) upd[f] = v;
  }
  // 清空用户名表示关闭管理后台，密码也要一起清空
  if (upd.CD_ADMIN_USER === "") upd.CD_ADMIN_PASS = "";
  if (!Object.keys(upd).length) return toast("没有修改");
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
