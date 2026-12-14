"""
抖音下载助手 · 本地服务器
=========================

零第三方依赖，直接 `python3 backend/main.py` 就能跑。

主要接口：
  GET/POST /api/config       -> 解析设置（仅本机可修改）
  POST /api/ingest           -> 接收浏览器扩展的作品
  GET  /api/ingested         -> 按序号读取最新推送
  GET  /                     -> 网页前端（Mac 浏览器 / 安卓浏览器都能打开）
  POST /api/parse            -> 解析分享链接，返回无水印直链、封面、文案等
  GET  /api/download         -> 下载代理：把抖音 CDN 的文件转发给浏览器（带白名单）
  POST /api/transcribe       -> 【可选】语音识别，把视频里说的话转成文字（需 faster-whisper）

绑定 0.0.0.0，所以同一个 WiFi 下的安卓手机可以用 http://<你Mac的IP>:8000 访问。
"""

from collections import deque
import itertools
import json
import mimetypes
import os
import posixpath
import re
import subprocess
import tempfile
import threading
import time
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
    "bytegecko.com", "bdxiguaimg.com", "bdxiguavod.com",
)


_ingested = deque(maxlen=20)
_ingest_lock = threading.Lock()
# 毫秒起点让已打开的页面在服务器重启后仍可继续接收推送。
_sequence = itertools.count(int(time.time() * 1000))


def host_allowed(url):
    if not isinstance(url, str) or not douyin.valid_url(url):
        return False
    parts = urllib.parse.urlsplit(url)
    if parts.port not in (None, 80, 443):
        return False
    host = parts.hostname
    return any(host == s or host.endswith("." + s) for s in ALLOWED_SUFFIXES)


class Handler(BaseHTTPRequestHandler):
    server_version = "DouyinHelper/1.1.0"

    # ----- 通用回复工具 -----
    def _send_json(self, obj, status=200):
        body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        if self.path.split("?")[0] == "/api/ingest":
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

    def log_request(self, code="-", size="-"):
        # 不记录媒体链接里的临时令牌，也不让正常轮询刷屏。
        path = self.path.partition("?")[0]
        if path != "/api/ingested" or code != 200:
            self.log_message("%s %s %s", self.command, path, code)

    # ----- CORS 预检 -----
    def do_OPTIONS(self):
        self.send_response(204)
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.send_header("Access-Control-Allow-Headers", "Content-Type")
        self.send_header("Access-Control-Allow-Private-Network", "true")
        self.end_headers()

    def _can_edit_config(self):
        # 服务也向局域网开放解析。只有本机同源页面或本机命令行可以修改 API 目标和凭据。
        host = self.headers.get("Host", "").lower()
        origin = self.headers.get("Origin")
        return (self.client_address[0] in ("127.0.0.1", "::1")
                and host.split(":")[0] in ("localhost", "127.0.0.1")
                and (origin is None or origin == "http://" + host))

    def do_GET(self):
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path
        if path == "/api/download":
            return self._handle_download(urllib.parse.parse_qs(parsed.query))
        if path == "/api/health":
            return self._send_json({"ok": True})
        if path == "/api/config":
            try:
                status = douyin.config_status()
            except (OSError, ValueError):
                return self._send_json({"success": False, "error": "请检查后端配置文件和环境变量"}, 500)
            return self._send_json({**status, "can_edit": self._can_edit_config()})
        if path == "/api/ingested":
            try:
                since = int(urllib.parse.parse_qs(parsed.query).get("since", ["0"])[0])
            except ValueError:
                return self._send_json({"success": False, "error": "since 必须是整数"}, 400)
            with _ingest_lock:
                items = [i for i in _ingested if i["seq"] > since]
                seq = _ingested[-1]["seq"] if _ingested else 0
            return self._send_json({"success": True, "seq": seq, "items": items})
        return self._serve_static(path)

    def _read_json(self):
        length = int(self.headers.get("Content-Length", "0"))
        if not 0 < length <= 8 * 1024 * 1024:
            raise ValueError
        payload = json.loads(self.rfile.read(length))
        if not isinstance(payload, dict):
            raise ValueError
        return payload

    def do_POST(self):
        path = urllib.parse.urlparse(self.path).path
        origin = self.headers.get("Origin")
        if path != "/api/ingest" and origin and origin != "http://" + self.headers.get("Host", ""):
            return self._send_json({"success": False, "error": "仅推送接口允许跨站提交"}, 403)
        if path == "/api/config" and not self._can_edit_config():
            return self._send_json({"success": False, "error": "请在服务器本机打开 localhost 修改设置"}, 403)
        try:
            payload = self._read_json()
        except (ValueError, RecursionError):
            return self._send_json({"success": False, "error": "请提交 8 MB 以内的 JSON 对象"}, 400)

        if path == "/api/config":
            try:
                return self._send_json(douyin.update_config(payload))
            except (OSError, ValueError):
                return self._send_json({"success": False, "error": "无法保存，请检查 API 地址、设置格式及文件权限"}, 400)
        if path == "/api/ingest":
            try:
                item = douyin.normalize_item(payload)
            except (douyin.ParseError, RecursionError):
                return self._send_json({"success": False, "error": "未找到可下载的作品数据"}, 400)
            item["strategy"] = "ingest"
            with _ingest_lock:
                seq = next(_sequence)
                _ingested.append({"seq": seq, **item})
            return self._send_json({"success": True, "seq": seq, "item": item})
        if path == "/api/parse":
            return self._handle_parse(payload)
        if path == "/api/transcribe":
            return self._handle_transcribe(payload)
        self._send_json({"success": False, "error": "未知接口"}, 404)

    # ----- 静态文件 -----
    def _serve_static(self, path):
        if path == "/" or path == "":
            path = "/index.html"
        # 防目录穿越
        safe = posixpath.normpath(path).lstrip("/")
        if safe.startswith("..") or "\\" in safe or ":" in safe:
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
    def _handle_parse(self, payload):
        text = payload.get("url") or payload.get("text")
        if not isinstance(text, str) or not text.strip():
            return self._send_json({"success": False, "error": "请粘贴抖音分享链接或文案"}, 400)

        try:
            result = douyin.parse(text)
            return self._send_json(result)
        except douyin.ParseError as e:
            return self._send_json({"success": False, "error": str(e)}, 200)
        except Exception:  # noqa: BLE001
            return self._send_json(
                {"success": False, "error": "解析失败，请检查链接和解析 API 设置"}, 200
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
            "User-Agent": douyin.USER_AGENT,
            # 视频 CDN 通常不能带 Referer，否则 403；图片则无所谓。这里统一不带。
            "Accept": "*/*",
        }
        req = urllib.request.Request(url, headers=headers)
        try:
            upstream = urllib.request.build_opener(douyin.CheckedRedirect(host_allowed)).open(req, timeout=30)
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
    def _handle_transcribe(self, payload):
        url = payload.get("url")
        if not host_allowed(url):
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

        req = urllib.request.Request(video_url, headers={"User-Agent": douyin.USER_AGENT})
        opener = urllib.request.build_opener(douyin.CheckedRedirect(host_allowed))
        with opener.open(req, timeout=60) as up, open(video_path, "wb") as f:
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
