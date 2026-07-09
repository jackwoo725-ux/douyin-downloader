"""
抖音下载助手 · 本地服务器
=========================

零第三方依赖，直接 `python3 backend/main.py` 就能跑。

提供 4 类接口：
  GET  /                     -> 网页前端（Mac 浏览器 / 安卓浏览器都能打开）
  POST /api/parse            -> 解析分享链接，返回无水印直链、封面、文案等
  GET  /api/download         -> 下载代理：把抖音 CDN 的文件转发给浏览器（带白名单）
  POST /api/transcribe       -> 【可选】语音识别，把视频里说的话转成文字（需 faster-whisper）

绑定 0.0.0.0，所以同一个 WiFi 下的安卓手机可以用 http://<你Mac的IP>:8000 访问。
"""

import os
import io
import re
import json
import mimetypes
import posixpath
import subprocess
import tempfile
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import douyin

HERE = os.path.dirname(os.path.abspath(__file__))
FRONTEND_DIR = os.path.abspath(os.path.join(HERE, "..", "frontend"))

HOST = os.environ.get("HOST", "0.0.0.0")
PORT = int(os.environ.get("PORT", "8000"))

# 下载代理只允许这些抖音/字节系域名，防止本服务被当成开放代理（SSRF 防护）
ALLOWED_SUFFIXES = (
    "douyin.com", "douyinvod.com", "douyinpic.com", "douyinstatic.com",
    "iesdouyin.com", "amemv.com", "snssdk.com", "byteimg.com", "pstatp.com",
    "bytecdn.cn", "bytedance.com", "bytednsdoc.com", "365yg.com", "ixigua.com",
    "zjcdn.com", "zijieapi.com", "ibyteimg.com", "toutiaovod.com",
)


def host_allowed(url):
    try:
        host = urllib.parse.urlparse(url).hostname or ""
    except Exception:
        return False
    host = host.lower()
    return any(host == s or host.endswith("." + s) for s in ALLOWED_SUFFIXES)


class Handler(BaseHTTPRequestHandler):
    server_version = "DouyinHelper/1.0"

    # ----- 通用回复工具 -----
    def _send_json(self, obj, status=200):
        body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Access-Control-Allow-Origin", "*")
        self.end_headers()
        self.wfile.write(body)

    def _send_bytes(self, data, content_type, status=200, extra=None):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Access-Control-Allow-Origin", "*")
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, fmt, *args):
        # 精简日志
        print("[%s] %s" % (self.address_string(), fmt % args))

    # ----- CORS 预检 -----
    def do_OPTIONS(self):
        self.send_response(204)
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.send_header("Access-Control-Allow-Headers", "Content-Type")
        self.end_headers()

    # ----- GET 路由 -----
    def do_GET(self):
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path
        if path == "/api/download":
            return self._handle_download(urllib.parse.parse_qs(parsed.query))
        if path == "/api/health":
            return self._send_json({"ok": True})
        return self._serve_static(path)

    # ----- POST 路由 -----
    def do_POST(self):
        parsed = urllib.parse.urlparse(self.path)
        if parsed.path == "/api/parse":
            return self._handle_parse()
        if parsed.path == "/api/transcribe":
            return self._handle_transcribe()
        self._send_json({"success": False, "error": "未知接口"}, 404)

    # ----- 静态文件 -----
    def _serve_static(self, path):
        if path == "/" or path == "":
            path = "/index.html"
        # 防目录穿越
        safe = posixpath.normpath(path).lstrip("/")
        if safe.startswith("..") or "/../" in ("/" + safe):
            return self._send_json({"error": "非法路径"}, 400)
        full = os.path.join(FRONTEND_DIR, safe)
        if not os.path.isfile(full):
            return self._send_json({"error": "not found"}, 404)
        ctype, _ = mimetypes.guess_type(full)
        if full.endswith(".webmanifest"):
            ctype = "application/manifest+json"
        with open(full, "rb") as f:
            data = f.read()
        self._send_bytes(data, ctype or "application/octet-stream")

    # ----- 解析 -----
    def _handle_parse(self):
        try:
            length = int(self.headers.get("Content-Length", "0"))
            raw = self.rfile.read(length) if length else b"{}"
            payload = json.loads(raw.decode("utf-8") or "{}")
        except Exception as e:
            return self._send_json({"success": False, "error": f"请求格式错误: {e}"}, 400)

        text = (payload.get("url") or payload.get("text") or "").strip()
        if not text:
            return self._send_json({"success": False, "error": "请粘贴抖音分享链接或文案"}, 400)

        try:
            result = douyin.parse(text)
            return self._send_json(result)
        except douyin.ParseError as e:
            return self._send_json({"success": False, "error": str(e)}, 200)
        except Exception as e:  # noqa: BLE001
            return self._send_json(
                {"success": False, "error": f"{type(e).__name__}: {e}"}, 200
            )

    # ----- 下载代理 -----
    def _handle_download(self, qs):
        url = (qs.get("url") or [""])[0]
        kind = (qs.get("kind") or ["file"])[0]
        filename = (qs.get("filename") or [""])[0]

        if not url:
            return self._send_json({"error": "缺少 url"}, 400)
        if not host_allowed(url):
            return self._send_json({"error": "该域名不在允许列表内"}, 403)

        headers = {
            "User-Agent": douyin.MOBILE_UA,
            # 视频 CDN 通常不能带 Referer，否则 403；图片则无所谓。这里统一不带。
            "Accept": "*/*",
        }
        req = urllib.request.Request(url, headers=headers)
        try:
            upstream = urllib.request.urlopen(req, timeout=30)
        except Exception as e:  # noqa: BLE001
            return self._send_json({"error": f"拉取失败: {e}"}, 502)

        up_ctype = upstream.headers.get("Content-Type", "application/octet-stream")
        up_len = upstream.headers.get("Content-Length")
        ext = _guess_ext(kind, up_ctype, url)
        if not filename:
            filename = f"douyin_{kind}{ext}"
        elif not os.path.splitext(filename)[1]:
            filename += ext
        disp_name = urllib.parse.quote(filename)

        self.send_response(200)
        self.send_header("Content-Type", up_ctype)
        if up_len:
            self.send_header("Content-Length", up_len)
        self.send_header(
            "Content-Disposition",
            f"attachment; filename*=UTF-8''{disp_name}",
        )
        self.send_header("Access-Control-Allow-Origin", "*")
        self.end_headers()

        try:
            while True:
                chunk = upstream.read(64 * 1024)
                if not chunk:
                    break
                self.wfile.write(chunk)
        except (BrokenPipeError, ConnectionResetError):
            pass  # 浏览器取消下载，正常
        finally:
            upstream.close()

    # ----- 语音识别（可选） -----
    def _handle_transcribe(self):
        try:
            length = int(self.headers.get("Content-Length", "0"))
            payload = json.loads(self.rfile.read(length).decode("utf-8") or "{}")
        except Exception as e:
            return self._send_json({"success": False, "error": f"请求格式错误: {e}"}, 400)

        url = (payload.get("url") or "").strip()
        if not url or not host_allowed(url):
            return self._send_json({"success": False, "error": "缺少合法的视频直链"}, 400)

        try:
            from faster_whisper import WhisperModel  # noqa: F401
        except Exception:
            return self._send_json({
                "success": False,
                "need_setup": True,
                "error": "未安装语音识别引擎。请运行：pip install faster-whisper，然后重启服务。",
            })

        try:
            text = _transcribe(url)
            return self._send_json({"success": True, "text": text})
        except Exception as e:  # noqa: BLE001
            return self._send_json({"success": False, "error": f"识别失败: {e}"})


def _guess_ext(kind, ctype, url):
    ctype = (ctype or "").lower()
    if "mp4" in ctype or kind == "video":
        return ".mp4"
    if "mpeg" in ctype or "mp3" in ctype or kind == "audio":
        return ".mp3"
    if "png" in ctype:
        return ".png"
    if "webp" in ctype:
        return ".webp"
    if "jpeg" in ctype or "jpg" in ctype or kind in ("cover", "image"):
        return ".jpg"
    m = re.search(r"\.(mp4|mp3|m4a|jpg|jpeg|png|webp)(\?|$)", url.lower())
    return "." + m.group(1) if m else ""


# 语音识别：下载视频 -> ffmpeg 抽音轨 -> whisper 转写
_WHISPER_MODEL = None


def _transcribe(video_url):
    from faster_whisper import WhisperModel
    global _WHISPER_MODEL

    with tempfile.TemporaryDirectory() as tmp:
        video_path = os.path.join(tmp, "v.mp4")
        wav_path = os.path.join(tmp, "a.wav")

        req = urllib.request.Request(video_url, headers={"User-Agent": douyin.MOBILE_UA})
        with urllib.request.urlopen(req, timeout=60) as up, open(video_path, "wb") as f:
            while True:
                chunk = up.read(256 * 1024)
                if not chunk:
                    break
                f.write(chunk)

        subprocess.run(
            ["ffmpeg", "-y", "-i", video_path, "-ac", "1", "-ar", "16000", wav_path],
            check=True, capture_output=True,
        )

        if _WHISPER_MODEL is None:
            size = os.environ.get("WHISPER_MODEL", "small")
            _WHISPER_MODEL = WhisperModel(size, device="cpu", compute_type="int8")

        segments, _info = _WHISPER_MODEL.transcribe(wav_path, language="zh", vad_filter=True)
        return "".join(seg.text for seg in segments).strip()


def main():
    mimetypes.add_type("application/javascript", ".js")
    server = ThreadingHTTPServer((HOST, PORT), Handler)
    lan = _lan_ip()
    print("=" * 56)
    print("  抖音下载助手已启动")
    print("  本机访问:   http://localhost:%d" % PORT)
    if lan:
        print("  手机访问:   http://%s:%d   (需与电脑同一 WiFi)" % (lan, PORT))
    print("  按 Ctrl+C 停止")
    print("=" * 56)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\n已停止。")


def _lan_ip():
    import socket
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("8.8.8.8", 80))
        ip = s.getsockname()[0]
        s.close()
        return ip
    except Exception:
        return None


if __name__ == "__main__":
    main()
