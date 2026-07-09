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

function triggerDownload(href) {
  const a = document.createElement("a");
  a.href = href;
  a.setAttribute("download", "");
  document.body.appendChild(a);
  a.click();
  a.remove();
}

function setStatus(kind, html) {
  const s = $("status");
  if (!kind) {
    s.hidden = true;
    return;
  }
  s.hidden = false;
  s.className = "status " + kind;
  s.innerHTML = html;
}

// ---------- 解析 ----------
async function parse() {
  const text = $("input").value.trim();
  if (!text) {
    toast("请先粘贴链接");
    return;
  }
  $("result").hidden = true;
  $("parseBtn").disabled = true;
  setStatus("loading", '<span class="spinner"></span>正在解析…');

  try {
    const resp = await fetch("/api/parse", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ url: text }),
    });
    const data = await resp.json();
    if (!data.success) {
      setStatus("error", "解析失败：\n" + (data.error || "未知错误"));
      return;
    }
    current = data;
    render(data);
    setStatus(null);
  } catch (e) {
    setStatus("error", "网络错误：" + e.message);
  } finally {
    $("parseBtn").disabled = false;
  }
}

function render(d) {
  const base = sanitize(d.author) + "_" + (d.aweme_id || "douyin");

  $("cover").src = d.cover || "/icon.svg";
  $("typeBadge").textContent = d.type === "images" ? "图集" : "视频";
  $("author").textContent = d.author ? "@" + d.author : "";
  $("desc").textContent = d.desc || "";

  const isVideo = d.type !== "images";
  $("videoActions").hidden = !isVideo;
  $("imageActions").hidden = isVideo;
  $("transcript").hidden = true;

  if (isVideo) {
    $("dlVideo").href = d.video_url ? dlUrl(d.video_url, "video", base + ".mp4") : "#";
    $("dlVideo").style.display = d.video_url ? "" : "none";
    $("dlCover").href = d.cover ? dlUrl(d.cover, "cover", base + ".jpg") : "#";
    $("dlAudio").href = d.music_url ? dlUrl(d.music_url, "audio", base + ".mp3") : "#";
    $("dlAudio").style.display = d.music_url ? "" : "none";
    $("transcribeBtn").disabled = !d.video_url;
  } else {
    $("dlCover2").href = d.cover ? dlUrl(d.cover, "cover", base + ".jpg") : "#";
    const grid = $("imageGrid");
    grid.innerHTML = "";
    (d.images || []).forEach((u, i) => {
      const a = document.createElement("a");
      a.href = dlUrl(u, "image", base + "_" + (i + 1) + ".jpg");
      a.setAttribute("download", "");
      const img = document.createElement("img");
      img.referrerPolicy = "no-referrer";
      img.src = u;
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
  const original = btn.textContent;
  btn.innerHTML = '<span class="spinner"></span>识别中…（首次需下载模型，可能要一两分钟）';
  try {
    const resp = await fetch("/api/transcribe", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ url: current.video_url }),
    });
    const data = await resp.json();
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
    toast("网络错误");
  } finally {
    btn.disabled = false;
    btn.textContent = original;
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

// video / cover / audio 下载走 <a href>，但要拦截空链接
for (const id of ["dlVideo", "dlCover", "dlAudio", "dlCover2"]) {
  $(id).addEventListener("click", (e) => {
    const href = e.currentTarget.getAttribute("href");
    if (!href || href === "#") {
      e.preventDefault();
      toast("该内容不可用");
    }
  });
}
