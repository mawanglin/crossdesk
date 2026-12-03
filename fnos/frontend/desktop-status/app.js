"use strict";
const $ = (id) => document.getElementById(id);
const FIELDS = ["CDD_SERVER", "CDD_SIZE", "CDD_HOST", "CDD_PORT", "CDD_TOKEN"];
const STATE = { running: "运行中", stopped: "已停止" };
let original = {}, editing = false;

function toggleCustom() {
  document.querySelectorAll(".custom").forEach((el) => (el.hidden = $("CDD_SERVER").value !== "custom"));
}

async function load() {
  let info;
  try {
    const r = await fetch("api/info", { cache: "no-store" });
    info = await r.json();
    if (!r.ok) throw new Error(info.error || r.statusText);
  } catch {
    $("badge").textContent = "无法连接（可能正在重启）"; $("badge").className = "badge warn"; return;
  }
  const s = info.settings || {}, c = info.console || {};
  original = s;
  if (!editing) { for (const f of FIELDS) $(f).value = s[f] ?? ""; $("CDD_CA").value = ""; toggleCustom(); }
  $("ca-state").textContent = s.CDD_CA_SET === "true" ? "已设置额外根证书（粘贴新的会替换；清空并保存“-”可删除）" : "未设置额外根证书";
  document.querySelectorAll(".admin").forEach((el) => (el.hidden = !info.isAdmin));
  $("form").querySelectorAll("input,select,textarea,button").forEach((el) => (el.disabled = !info.isAdmin));
  $("admin-only").hidden = !!info.isAdmin;
  $("cid").textContent = c.id || "等待分配";
  $("cpwd").textContent = info.isAdmin ? (c.password || "等待分配") : "仅管理员可见";
  $("server-line").textContent = "当前服务器：" + (s.CDD_SERVER === "custom" ? `${s.CDD_HOST}:${s.CDD_PORT}` : "官方服务器");
  const st = info.state || "stopped";
  $("btn-reregister").hidden = !info.isAdmin || s.CDD_SERVER !== "custom" || st !== "running" || c.online;
  $("state").textContent = "桌面：" + (st.startsWith("failed:") ? `异常退出（退出码 ${st.slice(7)}）` : STATE[st] || st);
  const b = $("badge");
  if (st.startsWith("failed:")) { b.textContent = "异常"; b.className = "badge bad"; }
  else if (st === "running" && c.online) { b.textContent = "在线"; b.className = "badge ok"; }
  else if (st === "running") { b.textContent = c.known ? "未连接服务器" : "启动中"; b.className = "badge warn"; }
  else { b.textContent = "已停止"; b.className = "badge"; }
  $("log").textContent = (info.logTail || []).join("\n");
}

async function post(path, body) {
  let r;
  try {
    r = await fetch(path, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) });
  } catch { return { ok: "已提交，正在重启" }; }
  const j = await r.json().catch(() => ({}));
  if (!r.ok) throw new Error(j.error || r.statusText);
  return j;
}
function act(fn) { return async () => { try { toast((await fn()).ok || "已提交"); setTimeout(load, 3000); } catch (e) { toast(e.message, true); } }; }

$("CDD_SERVER").addEventListener("change", toggleCustom);
$("form").addEventListener("focusin", () => (editing = true));
$("form").addEventListener("submit", async (e) => {
  e.preventDefault();
  const upd = {};
  for (const f of FIELDS) { const v = $(f).value.trim(); if (v !== (original[f] ?? "")) upd[f] = v; }
  const ca = $("CDD_CA").value.trim();
  if (ca === "-") upd.CDD_CA = ""; else if (ca) upd.CDD_CA = ca;
  if (!Object.keys(upd).length) return toast("没有修改");
  try { toast((await post("api/settings", upd)).ok); editing = false; setTimeout(load, 5000); }
  catch (err) { toast("保存失败：" + err.message, true); }
});
$("btn-random").addEventListener("click", act(() => post("api/password", { random: true })));
$("btn-setpwd").addEventListener("click", act(() => post("api/password", { password: $("newpwd").value.trim() })));
for (const a of ["start", "stop", "restart"]) {
  $("btn-" + a).addEventListener("click", act(() => {
    if (a === "stop" && !confirm("停止后本页面也会关闭，之后需要在飞牛应用中心里重新启动本应用。确定停止？")) return Promise.resolve({ ok: "已取消" });
    return post("api/action", { action: a });
  }));
}
$("btn-reregister").addEventListener("click", act(() => {
  if (!confirm("是否清除当前自建服务器的本机设备身份并重新注册？设备 ID 和连接密码可能会变化。")) {
    return Promise.resolve({ ok: "已取消" });
  }
  return post("api/action", { action: "reregister" });
}));
$("copy").addEventListener("click", async () => {
  const text = `设备 ID：${$("cid").textContent}  密码：${$("cpwd").textContent}`;
  try { await navigator.clipboard.writeText(text); toast("已复制"); } catch { toast("复制失败，请手动复制", true); }
});
let tt;
function toast(msg, bad) { const t = $("toast"); t.textContent = msg; t.className = bad ? "bad" : "ok"; t.hidden = false; clearTimeout(tt); tt = setTimeout(() => (t.hidden = true), 4000); }
load();
setInterval(load, 5000);
