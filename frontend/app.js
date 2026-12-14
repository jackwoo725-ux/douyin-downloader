"use strict";

const $ = (id) => document.getElementById(id);
let current = null; // 当前解析结果

// ---------- 小工具 ----------
function toast(msg) {
  let t = document.querySelector(".toast");
  if (!t) {
    t = document.createElement("div");
    t.className = "toast";
    document.body.appendChild(t);
  }
  t.textContent = msg;
  t.classList.add("show");
  clearTimeout(t._timer);
  t._timer = setTimeout(() => t.classList.remove("show"), 1600);
}

async function copyText(text) {
  if (!text) return;
  try {
    await navigator.clipboard.writeText(text);
    toast("已复制");
  } catch {
    // 兜底：老浏览器
    const ta = document.createElement("textarea");
    ta.value = text;
    document.body.appendChild(ta);
    ta.select();
    document.execCommand("copy");
    ta.remove();
    toast("已复制");
  }
}

function sanitize(name) {
  return (name || "").replace(/[\\/:*?"<>|\s]+/g, "_").slice(0, 40);
}

// 构造下载代理链接
function dlUrl(url, kind, filename) {
  const q = new URLSearchParams({ url, kind, filename });
  return "/api/download?" + q.toString();
}

function setStatus(kind, message = "") {
  const status = $("status");
  status.hidden = !kind;
  status.className = "status " + (kind || "");
  status.textContent = message;
  if (kind === "loading") {
    const spinner = document.createElement("span");
    spinner.className = "spinner";
    status.prepend(spinner);
  }
}

async function request(path, data) {
  const response = await fetch(path, data ? {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(data),
  } : { cache: "no-store" });
  const result = await response.json();
  if (!response.ok || !result.success) throw new Error(result.error || "请求失败");
  return result;
}

// ---------- 解析设置 ----------
const settings = $("settings");
function showChannels(config) {
  const channels = [];
  if (config.has_tikhub_key) channels.push("TikHub");
  if (config.hybrid_api_base) channels.push("Hybrid");
  $("channel").classList.toggle("enabled", channels.length > 0);
  $("channel").textContent = (channels.length
    ? "已配置 " + channels.join(" / ") + " API"
    : "未配置外部 API · 可用浏览器扩展提取") + (config.has_douyin_cookie ? " · Cookie" : "");
}

function configError(message) {
  $("configError").textContent = message;
  $("configError").hidden = !message;
}

const secrets = [
  ["tikhubApiKey", "clearKey", "has_tikhub_key"],
  ["douyinCookie", "clearCookie", "has_douyin_cookie"],
];
for (const [id, clear] of secrets) {
  $(clear).onchange = () => { $(id).disabled = $(clear).checked; };
}

$("openSettings").onclick = async () => {
  $("configFields").disabled = true;
  $("saveSettings").disabled = true;
  configError("");
  settings.showModal();
  try {
    const cfg = await request("/api/config");
    showChannels(cfg);
    $("hybridApiBase").value = cfg.hybrid_api_base;
    $("tikhubApiBase").value = cfg.tikhub_api_base;
    for (const [id, clear, has] of secrets) {
      $(id).disabled = false;
      $(id).placeholder = cfg[has] ? "已设置 · 留空保留" : "未设置";
      $(clear).parentElement.hidden = !cfg[has];
    }
    $("configFields").disabled = $("saveSettings").disabled = !cfg.can_edit;
    if (!cfg.can_edit) configError("请在运行服务的电脑上打开 localhost 修改设置。");
  } catch (err) {
    configError(err.message);
  }
};
$("cancelSettings").onclick = () => settings.close();
settings.onclose = () => $("configForm").reset();
$("configForm").onsubmit = async (event) => {
  event.preventDefault();
  if ($("saveSettings").disabled) return;
  $("saveSettings").disabled = true;
  try {
    const cfg = await request("/api/config", {
      tikhub_api_base: $("tikhubApiBase").value.trim(),
      tikhub_api_key: $("tikhubApiKey").value.trim(),
      hybrid_api_base: $("hybridApiBase").value.trim(),
      douyin_cookie: $("douyinCookie").value.trim(),
      clear_tikhub_api_key: $("clearKey").checked,
      clear_douyin_cookie: $("clearCookie").checked,
    });
    showChannels(cfg);
    settings.close();
    toast("设置已保存");
  } catch (err) {
    configError(err.message);
  } finally {
    $("saveSettings").disabled = false;
  }
};
request("/api/config").then(showChannels).catch(() => {
  $("channel").textContent = "无法读取解析设置";
});

// ---------- 扩展推送 ----------
let since = 0;
let polling = false;
let recent = [];

async function poll() {
  if (document.hidden || polling) return;
  polling = true;
  try {
    const data = await request("/api/ingested?since=" + since);
    since = data.seq;
    if (!data.items.length) return;
    recent = [...data.items.reverse(), ...recent].slice(0, 20);
    const options = recent.map((item) => {
      const label = [item.author, item.desc || item.aweme_id].filter(Boolean).join(" · ");
      return new Option(label.slice(0, 52) || "未命名作品", item.seq);
    });
    $("recent").replaceChildren(...options);
    $("inbox").hidden = false;
    render(recent[0]);
    toast("已收到推送");
  } catch {
    // 本地服务重启时等待下次轮询，保留当前结果。
  } finally {
    polling = false;
  }
}

$("recent").onchange = () => render(recent[$("recent").selectedIndex]);
document.addEventListener("visibilitychange", poll);
setInterval(poll, 2000);

// ---------- 解析 ----------
let revision = 0;
async function parse() {
  const text = $("input").value.trim();
  if (!text) {
    toast("请先粘贴分享链接或 JSON");
    return;
  }
  const version = ++revision;
  current = null;
  $("result").hidden = true;
  $("parseBtn").disabled = true;
  setStatus("loading", "正在解析…");
  try {
    const data = await request("/api/parse", { url: text });
    if (version === revision) render(data);
  } catch (err) {
    if (version === revision) setStatus("error", err.message);
  } finally {
    if (version === revision) $("parseBtn").disabled = false;
  }
}

const transcribeLabel = $("transcribeBtn").textContent;
function render(d) {
  revision++;
  current = d;
  $("parseBtn").disabled = false;
  $("transcribeBtn").textContent = transcribeLabel;
  $("recent").value = d.seq || "";
  setStatus(null);
  const base = sanitize(d.author) + "_" + sanitize(d.aweme_id || "douyin");
  const sources = {
    ingest: "浏览器推送", json: "作品 JSON", hybrid: "Hybrid", tikhub: "TikHub",
    share_page: "分享页", iteminfo_api: "作品接口",
  };
  $("source").textContent = sources[d.strategy] || "";
  // 预览也经过白名单代理，避免任意推送触发浏览器直接访问第三方 URL。
  $("cover").src = d.cover ? dlUrl(d.cover, "cover", base) : "/icon.svg";
  $("typeBadge").textContent = d.type === "images" ? "图集" : "视频";
  $("author").textContent = d.author ? "@" + d.author : "";
  $("desc").textContent = d.desc || "";

  const isVideo = d.type !== "images";
  $("videoActions").hidden = !isVideo;
  $("imageActions").hidden = isVideo;
  $("transcript").hidden = true;

  for (const id of ["dlCover", "dlCover2"]) {
    $(id).hidden = !d.cover;
    if (d.cover) $(id).href = dlUrl(d.cover, "cover", base + ".jpg");
  }
  for (const id of ["dlAudio", "dlAudio2"]) {
    $(id).hidden = !d.music_url;
    if (d.music_url) $(id).href = dlUrl(d.music_url, "audio", base + ".mp3");
  }
  if (isVideo) {
    $("dlVideo").href = dlUrl(d.video_url, "video", base + ".mp4");
    $("transcribeBtn").disabled = false;
  } else {
    const grid = $("imageGrid");
    grid.innerHTML = "";
    (d.images || []).forEach((u, i) => {
      const a = document.createElement("a");
      a.href = dlUrl(u, "image", base + "_" + (i + 1) + ".jpg");
      a.setAttribute("download", "");
      const img = document.createElement("img");
      img.referrerPolicy = "no-referrer";
      img.src = a.href;
      img.loading = "lazy";
      img.alt = "图片 " + (i + 1);
      a.appendChild(img);
      grid.appendChild(a);
    });
  }

  $("result").hidden = false;
}

// ---------- 语音识别 ----------
async function transcribe() {
  if (!current || !current.video_url) return;
  const btn = $("transcribeBtn");
  btn.disabled = true;
  const version = revision;
  btn.innerHTML = '<span class="spinner"></span>识别中…（首次需下载模型，可能要一两分钟）';
  try {
    const resp = await fetch("/api/transcribe", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ url: current.video_url }),
    });
    const data = await resp.json();
    if (version !== revision) return;
    if (data.success) {
      $("transcript").hidden = false;
      $("transcriptText").textContent = data.text || "（未识别到语音）";
    } else if (data.need_setup) {
      toast("需先安装识别引擎");
      $("transcript").hidden = false;
      $("transcriptText").textContent = data.error;
    } else {
      toast("识别失败");
      $("transcript").hidden = false;
      $("transcriptText").textContent = data.error || "未知错误";
    }
  } catch (e) {
    if (version === revision) toast("网络错误");
  } finally {
    if (version === revision) {
      btn.disabled = false;
      btn.textContent = transcribeLabel;
    }
  }
}

// ---------- 事件绑定 ----------
$("parseBtn").addEventListener("click", parse);
$("input").addEventListener("keydown", (e) => {
  if ((e.metaKey || e.ctrlKey) && e.key === "Enter") parse();
});
$("pasteBtn").addEventListener("click", async () => {
  try {
    const t = await navigator.clipboard.readText();
    if (t) {
      $("input").value = t;
      parse();
    } else {
      $("input").focus();
    }
  } catch {
    $("input").focus();
    toast("请手动长按粘贴");
  }
});
$("copyDesc").addEventListener("click", () => copyText(current && current.desc));
$("copyUrl").addEventListener("click", () => copyText(current && current.video_url));
$("copyTranscript").addEventListener("click", () => copyText($("transcriptText").textContent));
$("transcribeBtn").addEventListener("click", transcribe);

$("cover").onerror = () => {
  if ($("cover").getAttribute("src") !== "/icon.svg") $("cover").src = "/icon.svg";
};
poll();
