"""抖音分享链接、用户粘贴的 JSON 和可选 API 共用的作品解析逻辑。"""

import gzip
import http.client
import json
import os
from pathlib import Path
import re
import tempfile
import threading
import urllib.error
import urllib.parse
import urllib.request
import zlib


USER_AGENT = "DouyinHelper/1.1.0"
CONFIG_PATH = Path(__file__).with_name(".douyin_config.json")
_DEFAULTS = {
    "hybrid_api_base": "",
    "tikhub_api_base": "https://api.tikhub.io",
    "tikhub_api_key": "",
    "douyin_cookie": "",
}
_CONFIG_LOCK = threading.Lock()
_SECRETS = ("tikhub_api_key", "douyin_cookie")


def _read_file():
    try:
        data = json.loads(Path(CONFIG_PATH).read_text(encoding="utf-8-sig"))
    except FileNotFoundError:
        return {}
    if not isinstance(data, dict):
        raise ValueError("配置文件必须是 JSON 对象")
    return {k: v.strip() for k, v in data.items() if k in _DEFAULTS and isinstance(v, str)}


def valid_url(url):
    try:
        parts = urllib.parse.urlsplit(url)
        return (parts.scheme in ("http", "https") and bool(parts.hostname)
                and "%" not in parts.netloc
                and parts.username is None and "\\" not in url and parts.port != 0
                and not re.search(r"[\s\x00-\x1f]", url))
    except (ValueError, TypeError):
        return False


def _base_url(value):
    value = value.rstrip("/")
    if value and (not valid_url(value) or "?" in value or "#" in value):
        raise ValueError("API Base 必须是 HTTP(S) 地址，不能含用户名、密码、查询参数或片段")
    return value


def get_config():
    # 每次读取文件以支持运行时修改。显式清空的值也优先于环境变量。
    values = _read_file()
    config = {}
    for key, default in _DEFAULTS.items():
        value = values.get(key, os.environ.get(key.upper(), default).strip())
        if key.endswith("_base"):
            value = _base_url(value) or default
        config[key] = value
    return config


def config_status():
    config = get_config()
    return {
        "success": True,
        "hybrid_api_base": config["hybrid_api_base"],
        "tikhub_api_base": config["tikhub_api_base"],
        "has_tikhub_key": bool(config["tikhub_api_key"]),
        "tikhub_api_key_masked": "***" if config["tikhub_api_key"] else "",
        "has_douyin_cookie": bool(config["douyin_cookie"]),
        "douyin_cookie_masked": "***" if config["douyin_cookie"] else "",
    }


def update_config(changes):
    # 只写用户提交的配置，避免把环境变量中的密钥复制到磁盘。
    with _CONFIG_LOCK:
        saved = _read_file()
        for key in _DEFAULTS:
            if key in _SECRETS and changes.get("clear_" + key) is True:
                saved[key] = ""
                continue
            if key not in changes:
                continue
            value = changes[key]
            if not isinstance(value, str) or re.search(r"[\r\n\x00]", value):
                raise ValueError("设置项必须是单行文本")
            value = value.strip()
            if key in _SECRETS:
                if not value or "***" in value or "•••" in value:
                    continue
            else:
                value = _base_url(value)
            saved[key] = value
        path = Path(CONFIG_PATH)
        tmp = tempfile.NamedTemporaryFile(
            mode="w", dir=path.parent, encoding="utf-8", delete=False
        )
        try:
            with tmp:
                json.dump(saved, tmp, ensure_ascii=False, indent=2)
            os.replace(tmp.name, path)
        finally:
            Path(tmp.name).unlink(missing_ok=True)
        return config_status()


_URL_RE = re.compile(r"https?://[^\s，,、；;）)】\]\"'》]+")

# 从各种形态的 URL 里抠 aweme_id
_ID_PATTERNS = [
    re.compile(r"[?&]modal_id=(\d+)"),
    re.compile(r"/video/(\d+)"),
    re.compile(r"/note/(\d+)"),
    re.compile(r"/share/video/(\d+)"),
    re.compile(r"/share/slides/(\d+)"),
    re.compile(r"/share/note/(\d+)"),
    re.compile(r"[?&]aweme_id=(\d+)"),
    re.compile(r"[?&]item_ids=(\d+)"),
]


class ParseError(Exception):
    """可以直接展示给用户的解析错误。"""


def is_douyin_url(url):
    if not valid_url(url):
        return False
    parts = urllib.parse.urlsplit(url)
    return parts.port in (None, 80, 443) and any(
        parts.hostname == domain or parts.hostname.endswith("." + domain)
        for domain in ("douyin.com", "iesdouyin.com")
    )


class CheckedRedirect(urllib.request.HTTPRedirectHandler):
    """每次重定向都重新校验目标，禁止从可信域名跳向其他服务。"""

    def __init__(self, allowed):
        self.allowed = allowed

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if not self.allowed(newurl):
            raise ParseError("重定向地址不在允许范围内")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def http_get(url, extra_headers=None, timeout=12, *, external=False):
    headers = {
        "User-Agent": USER_AGENT,
        "Accept": "text/html,application/json,*/*",
        "Accept-Encoding": "gzip, deflate",
    }
    if extra_headers:
        headers.update(extra_headers)
    if external:
        origin = urllib.parse.urlsplit(url)[:2]

        def allowed(target):
            return valid_url(target) and urllib.parse.urlsplit(target)[:2] == origin
    else:
        allowed = is_douyin_url
    if not allowed(url):
        raise ParseError("请求地址不在允许范围内")
    req = urllib.request.Request(url, headers=headers)
    if not external and url.startswith("https://"):
        cookie = get_config()["douyin_cookie"]
        if cookie:
            req.add_unredirected_header("Cookie", cookie)
    opener = urllib.request.build_opener(CheckedRedirect(allowed))
    with opener.open(req, timeout=timeout) as resp:
        final_url = resp.geturl()
        raw = resp.read()
        enc = (resp.headers.get("Content-Encoding") or "").lower()
    if enc == "gzip":
        raw = gzip.decompress(raw)
    elif enc == "deflate":
        try:
            raw = zlib.decompress(raw)
        except zlib.error:
            raw = zlib.decompress(raw, -zlib.MAX_WBITS)
    return final_url, raw


def extract_url(text):
    """从一大段分享文案里挑出那个 http 链接。"""
    if not text:
        return None
    text = text.strip()
    m = _URL_RE.search(text)
    if m:
        return m.group(0)
    # 用户可能直接粘了纯数字 id
    if text.isdigit() and len(text) >= 15:
        return text
    return None


def _id_from_string(s):
    for pat in _ID_PATTERNS:
        m = pat.search(s)
        if m:
            return m.group(1)
    return None


def resolve_aweme_id(url_or_text):
    """
    输入分享文案 / 短链 / 长链 / 纯 id，返回 (aweme_id, 最终URL)。
    短链接会跟踪 302 跳转拿到真实地址。
    """
    url = extract_url(url_or_text)
    if not url:
        raise ParseError("没找到链接。请粘贴抖音分享的文字或链接。")

    # 纯数字 id
    if url.isdigit():
        return url, url

    if not is_douyin_url(url):
        raise ParseError("请使用 douyin.com 或 iesdouyin.com 的分享链接")
    direct = _id_from_string(url)
    if direct:
        return direct, url
    try:
        final_url, _ = http_get(url, timeout=8)
    except urllib.error.HTTPError as e:
        final_url = e.url
    except (OSError, ValueError, http.client.HTTPException) as e:
        raise ParseError("无法打开抖音短链接，请重试或使用完整作品链接") from e
    aweme_id = _id_from_string(final_url)
    if not aweme_id:
        raise ParseError("无法从链接中识别作品 ID")
    return aweme_id, final_url


# JSON 提取小工具
# --------------------------------------------------------------------------- #
def _scan_balanced(text, start, open_ch, close_ch):
    """从 text[start]（应为 open_ch）开始，返回配对闭合后的子串（尊重字符串与转义）。"""
    depth = 0
    in_str = False
    esc = False
    for i in range(start, len(text)):
        c = text[i]
        if in_str:
            if esc:
                esc = False
            elif c == "\\":
                esc = True
            elif c == '"':
                in_str = False
        else:
            if c == '"':
                in_str = True
            elif c == open_ch:
                depth += 1
            elif c == close_ch:
                depth -= 1
                if depth == 0:
                    return text[start:i + 1]
    return None


def extract_router_data(html):
    """抠出页面里的 window._ROUTER_DATA = {...} 或 = "..."（两种形态都兼容）。"""
    idx = html.find("_ROUTER_DATA")
    if idx == -1:
        return None
    # 找到 '=' 之后第一个有意义的字符
    eq = html.find("=", idx)
    if eq == -1:
        return None
    j = eq + 1
    while j < len(html) and html[j] in " \t\r\n":
        j += 1
    if j >= len(html):
        return None

    if html[j] == "{":
        raw = _scan_balanced(html, j, "{", "}")
        return json.loads(raw) if raw else None
    if html[j] == '"':
        literal = _scan_balanced_string(html, j)
        if not literal:
            return None
        inner = json.loads(literal)      # 得到内层 JSON 字符串
        return json.loads(inner)         # 再解析一次
    return None


def _scan_balanced_string(text, start):
    """从 text[start]（应为引号）开始，返回包含两端引号的字符串字面量。"""
    esc = False
    for i in range(start + 1, len(text)):
        c = text[i]
        if esc:
            esc = False
        elif c == "\\":
            esc = True
        elif c == '"':
            return text[start:i + 1]
    return None


_CONTAINERS = ("aweme_detail", "aweme_info", "item_list", "aweme_list", "aweme",
               "videoInfoRes", "_ROUTER_DATA", "RENDER_DATA", "data")
_VIDEO_KEYS = ("nwm_video_url_HQ", "nwm_video_url", "video_url")


def _candidates(obj):
    """优先查找明确的作品容器，也支持内嵌或 URL 编码的页面 JSON。"""
    if isinstance(obj, dict):
        for key in _CONTAINERS:
            if key not in obj:
                continue
            child = obj[key]
            if isinstance(child, str) and key in ("RENDER_DATA", "_ROUTER_DATA"):
                try:
                    if child.lstrip().startswith("%"):
                        child = urllib.parse.unquote(child)
                    child = json.loads(child)
                except ValueError:
                    continue
            yield from _candidates(child)
        if any(obj.get(k) for k in (*_VIDEO_KEYS, "video", "images", "video_data",
                                    "image_data", "no_watermark_image_list")):
            yield obj
            return
        children = (v for k, v in obj.items() if k not in _CONTAINERS)
    elif isinstance(obj, list):
        children = obj
    else:
        return
    for child in children:
        yield from _candidates(child)


def _find_item(obj, aweme_id=None):
    """已知目标 ID 时忽略列表里的其他作品，保留无 ID 的 Hybrid 简版数据。"""
    fallback = None
    for item in _candidates(obj):
        item_id = str(item.get("aweme_id") or "")
        if not aweme_id or item_id == str(aweme_id):
            return item
        if not item_id and fallback is None:
            fallback = item
    return fallback


def _first_url(node):
    """兼容字符串、URL 列表和多个版本的 Hybrid 地址对象。"""
    if isinstance(node, str):
        return node if valid_url(node) else None
    if isinstance(node, list):
        fallback = None
        for value in node:
            url = _first_url(value)
            if url and url.startswith("https://"):
                return url
            fallback = fallback or url
        return fallback
    if isinstance(node, dict):
        for key in (*_VIDEO_KEYS, "url_list", "url", "uri", "play_addr",
                    "play_addr_h264", "play_url", "HQ", "hd", "src"):
            url = _first_url(node.get(key))
            if url:
                return url
    return None


def _dewatermark(url):
    if not url:
        return None
    parts = urllib.parse.urlsplit(url)
    return parts._replace(path=parts.path.replace("/playwm/", "/play/")).geturl()


def _as_dict(value):
    return value if isinstance(value, dict) else {}


def _extract_item(item, aweme_id=None):
    """原始作品和已提取直链使用同一个输出格式。"""
    video = _as_dict(item.get("video"))
    music = _as_dict(item.get("music"))
    author = item.get("author")
    if isinstance(author, dict):
        author = author.get("nickname")
    cover_data = _as_dict(item.get("cover_data"))
    cover = (
        _first_url(video.get("origin_cover"))
        or _first_url(video.get("cover"))
        or _first_url(video.get("dynamic_cover"))
        or _first_url(cover_data.get("origin_cover"))
        or _first_url(cover_data.get("cover"))
        or _first_url(item.get("cover"))
    )
    video_url = (
        _first_url(video.get("play_addr"))
        or _first_url(video.get("play_addr_h264"))
        or _first_url(item.get("nwm_video_url_HQ"))
        or _first_url(item.get("nwm_video_url"))
        or _first_url(item.get("video_data"))
        or _first_url(item.get("video_url"))
        or _first_url(item.get("video"))
        or _first_url(video.get("download_addr"))
    )
    uri = _as_dict(video.get("play_addr")).get("uri")
    if not video_url and isinstance(uri, str) and re.fullmatch(r"[\w-]+", uri):
        video_url = f"https://www.iesdouyin.com/aweme/v1/play/?video_id={uri}&ratio=1080p&line=0"

    images = (item.get("no_watermark_image_list")
              or _as_dict(item.get("image_data")).get("no_watermark_image_list")
              or item.get("images") or [])
    image_list = list(filter(None, map(_first_url, images))) if isinstance(images, list) else []
    return {
        "success": True,
        "type": "images" if image_list else "video",
        "aweme_id": str(item.get("aweme_id") or aweme_id or ""),
        "desc": str(item.get("desc") or item.get("title") or "").strip(),
        "author": str(author or ""),
        "cover": cover or (image_list[0] if image_list else None),
        "video_url": None if image_list else _dewatermark(video_url),
        "music_url": _first_url(music.get("play_url")) or _first_url(item.get("music_url")),
        "images": image_list,
        "create_time": item.get("create_time"),
    }


def normalize_item(payload, aweme_id=None):
    item = _find_item(payload, aweme_id)
    if not item:
        raise ParseError("JSON 中没有找到作品数据")
    result = _extract_item(item, aweme_id)
    if not (result["images"] or result["video_url"]):
        raise ParseError("作品中没有可用的视频或图片地址")
    return result


_REQUEST_ERRORS = (OSError, ValueError, zlib.error, http.client.HTTPException)
_RESTRICTED = "抖音已限制匿名分享页直出（提示：请尝试在抖音内观看）"
_GUIDANCE = ("请使用 Chrome/Edge 浏览器扩展（browser-extension/）打开作品并推送，"
             "或在「解析 API 设置」中配置 TikHub / Hybrid。")


def _has_video_info(value):
    if isinstance(value, dict):
        return "videoInfoRes" in value or any(map(_has_video_info, value.values()))
    return isinstance(value, list) and any(map(_has_video_info, value))


def _strategy_share_page(aweme_id):
    for path in ("share/video", "share/slides", "share/note"):
        url = f"https://www.iesdouyin.com/{path}/{aweme_id}/"
        try:
            _, body = http_get(url, timeout=5)
        except OSError:
            continue
        html = body.decode("utf-8", "ignore")
        if "请尝试在抖音内观看" in html or "抱歉出错了" in html:
            raise ParseError(_RESTRICTED)
        if "_ROUTER_DATA" not in html:
            continue
        data = extract_router_data(html)
        if not _has_video_info(data):
            raise ParseError(_RESTRICTED)
        if data:
            return normalize_item(data, aweme_id)
    raise ParseError("分享页未返回作品数据")


def _strategy_iteminfo_api(aweme_id):
    url = f"https://www.iesdouyin.com/web/api/v2/aweme/iteminfo/?item_ids={aweme_id}"
    _, body = http_get(url, extra_headers={"Accept": "application/json"}, timeout=5)
    if not body.strip():
        raise ParseError("iteminfo 接口返回空响应（需前端签名验证）")
    return normalize_item(json.loads(body), aweme_id)


def _strategy_hybrid(original_url, aweme_id=None):
    base = get_config()["hybrid_api_base"]
    if not base:
        raise ParseError("未配置 Hybrid API")
    if original_url.isdigit():
        original_url = f"https://www.douyin.com/video/{original_url}"
    query = urllib.parse.urlencode({"url": original_url, "minimal": "false"})
    _, body = http_get(f"{base}/api/hybrid/video_data?{query}",
                       extra_headers={"Accept": "application/json"}, external=True)
    return normalize_item(json.loads(body), aweme_id)


def _strategy_tikhub(aweme_id, original_url):
    config = get_config()
    key = config["tikhub_api_key"]
    if not key:
        raise ParseError("未配置 TikHub API Key")
    base = config["tikhub_api_base"]
    headers = {"Accept": "application/json", "Authorization": f"Bearer {key}"}
    for channel in ("web", "app/v3"):
        url = f"{base}/api/v1/douyin/{channel}/fetch_one_video?aweme_id={aweme_id}"
        try:
            _, body = http_get(url, extra_headers=headers, external=True)
            return normalize_item(json.loads(body), aweme_id)
        except (*_REQUEST_ERRORS, ParseError):
            continue
    raise ParseError("TikHub 未返回可用作品，请检查地址、密钥和额度")


def parse(url_or_text):
    """粘贴的 JSON 只在本地解析，不会交给外部 API。"""
    if url_or_text.lstrip().startswith("{"):
        try:
            result = normalize_item(json.loads(url_or_text))
        except ValueError as e:
            raise ParseError("JSON 格式错误，请粘贴完整的作品数据") from e
        result["strategy"] = "json"
        return result

    config = get_config()
    original_url = extract_url(url_or_text)
    try:
        aweme_id, _ = resolve_aweme_id(url_or_text)
    except ParseError as e:
        if not original_url or not is_douyin_url(original_url):
            raise
        if config["hybrid_api_base"]:
            try:
                result = _strategy_hybrid(original_url)
                result["strategy"] = "hybrid"
                return result
            except (*_REQUEST_ERRORS, ParseError):
                pass
        raise ParseError(f"{e}。{_GUIDANCE}") from e

    strategies = [("share_page", _strategy_share_page, (aweme_id,))]
    if config["tikhub_api_key"]:
        strategies.append(("tikhub", _strategy_tikhub, (aweme_id, original_url)))
    if config["hybrid_api_base"]:
        strategies.append(("hybrid", _strategy_hybrid, (original_url, aweme_id)))
    strategies.append(("iteminfo_api", _strategy_iteminfo_api, (aweme_id,)))

    errors = []
    for name, fn, args in strategies:
        try:
            result = fn(*args)
            result["strategy"] = name
            return result
        except ParseError as e:
            errors.append(str(e))
        except _REQUEST_ERRORS:
            # 不向前端回显第三方返回的报错、URL 或认证信息。
            errors.append(f"{name} 请求失败")
    raise ParseError("。".join(errors) + "。\n" + _GUIDANCE)


if __name__ == "__main__":
    import sys
    if len(sys.argv) < 2:
        print("用法: python3 douyin.py '<抖音分享文案或链接>'")
        sys.exit(1)
    try:
        out = parse(sys.argv[1])
        print(json.dumps(out, ensure_ascii=False, indent=2))
    except ParseError as e:
        print("解析失败:", e)
        sys.exit(2)
