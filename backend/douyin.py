"""
抖音视频解析核心模块
====================

把整个项目里"最容易随抖音改版而失效"的逻辑全部收敛到这一个文件。
如果哪天解析失败了，99% 的情况只需要改这里，不用动服务器和前端。

解析流程（对应你问的"这些功能如何实现"）：
  1. 从分享文案里提取短链接           -> extract_url()
  2. 跟踪短链接跳转，拿到真实 aweme_id  -> resolve_aweme_id()
  3. 用 id 请求抖音接口拿到那段 JSON    -> _strategy_*()
  4. 从 JSON 里抠出：无水印视频直链 / 封面 / 文案 / 音乐 / 图集 -> _extract_item()

"去水印"的真相：抖音原片本来就没水印，水印是点"下载"时才加的。
我们取的是【播放地址 play_addr】而不是【下载地址 download_addr】，
再顺手把历史遗留的 playwm 替换成 play，拿到的自然就是无水印原片。
"""

import os
import re
import json
import gzip
import zlib
import urllib.request
import urllib.error

# 手机 UA 很关键：很多接口只对移动端返回完整数据
MOBILE_UA = (
    "Mozilla/5.0 (iPhone; CPU iPhone OS 16_6 like Mac OS X) "
    "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.6 Mobile/15E148 Safari/604.1"
)

# 可选：登录后的 Cookie（环境变量 DOUYIN_COOKIE）。填了成功率更高，尤其是新接口。
COOKIE = os.environ.get("DOUYIN_COOKIE", "").strip()

# 可选：一个正在运行的 Evil0ctal/Douyin_TikTok_Download_API 实例地址，作为兜底。
# 例如 http://127.0.0.1:8080 。留空则不启用。
HYBRID_API_BASE = os.environ.get("HYBRID_API_BASE", "").strip().rstrip("/")

# 匹配分享文案里的第一个 http(s) 链接（在 CJK 标点处停下）
_URL_RE = re.compile(r"https?://[^\s，,、；;）)】\]\"'》]+")

# 从各种形态的 URL 里抠 aweme_id
_ID_PATTERNS = [
    re.compile(r"/video/(\d+)"),
    re.compile(r"/note/(\d+)"),
    re.compile(r"/share/video/(\d+)"),
    re.compile(r"/share/slides/(\d+)"),
    re.compile(r"/share/note/(\d+)"),
    re.compile(r"[?&]modal_id=(\d+)"),
    re.compile(r"[?&]aweme_id=(\d+)"),
    re.compile(r"[?&]item_ids=(\d+)"),
]


class ParseError(Exception):
    """解析失败，message 里带上每个策略的失败原因，方便排查。"""


# --------------------------------------------------------------------------- #
# 底层 HTTP（只用标准库，零第三方依赖）
# --------------------------------------------------------------------------- #
def http_get(url, extra_headers=None, timeout=15):
    """发一个 GET，返回 (最终URL, 解压后的bytes)。自动处理 gzip/deflate 和跳转。"""
    headers = {
        "User-Agent": MOBILE_UA,
        "Accept": "text/html,application/json,*/*",
        "Accept-Encoding": "gzip, deflate",
        "Accept-Language": "zh-CN,zh;q=0.9",
        "Referer": "https://www.douyin.com/",
    }
    if COOKIE:
        headers["Cookie"] = COOKIE
    if extra_headers:
        headers.update(extra_headers)

    req = urllib.request.Request(url, headers=headers)
    with urllib.request.urlopen(req, timeout=timeout) as resp:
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


# --------------------------------------------------------------------------- #
# 第 1、2 步：链接 -> aweme_id
# --------------------------------------------------------------------------- #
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

    # 先直接从原始链接里试着抠 id（长链接常常直接带）
    direct = _id_from_string(url)

    final_url = url
    try:
        final_url, _ = http_get(url, timeout=12)
    except urllib.error.HTTPError as e:
        # 有些短链会 302 到一个会报错的页面，但 e.url 已是最终地址
        final_url = getattr(e, "url", url) or url
    except Exception:
        # 网络问题就退回用原始链接里抠到的 id
        if direct:
            return direct, url
        raise

    aweme_id = _id_from_string(final_url) or direct
    if not aweme_id:
        raise ParseError(f"无法从链接中识别视频 ID。最终地址：{final_url}")
    return aweme_id, final_url


# --------------------------------------------------------------------------- #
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


def _find_item(obj):
    """
    在任意嵌套结构里深度优先找出"作品对象"：
    带有 aweme_id 且带有 video 或 images 的那个 dict。
    这样即使抖音改了外层的 key 名，也能照样命中。
    """
    if isinstance(obj, dict):
        # 优先命中 item_list 这种明确容器
        for key in ("item_list", "aweme_list", "aweme_detail", "aweme"):
            if key in obj:
                got = _find_item(obj[key])
                if got:
                    return got
        if "aweme_id" in obj and ("video" in obj or "images" in obj or "desc" in obj):
            return obj
        for v in obj.values():
            got = _find_item(v)
            if got:
                return got
    elif isinstance(obj, list):
        for v in obj:
            got = _find_item(v)
            if got:
                return got
    return None


def _first_url(node):
    """node 形如 {"url_list": [...]} 或直接是 url 字符串，取第一个可用 http 链接。"""
    if not node:
        return None
    if isinstance(node, str):
        return node if node.startswith("http") else None
    if isinstance(node, dict):
        lst = node.get("url_list") or []
        # 优先 https
        for u in sorted(lst, key=lambda x: 0 if x.startswith("https") else 1):
            if u.startswith("http"):
                return u
        uri = node.get("uri")
        if uri and uri.startswith("http"):
            return uri
    return None


def _dewatermark(url):
    """把播放地址里的水印标记去掉。"""
    if not url:
        return url
    return url.replace("playwm", "play").replace("/playwm/", "/play/")


# --------------------------------------------------------------------------- #
# 第 4 步：从作品对象里抠出我们要的字段
# --------------------------------------------------------------------------- #
def _extract_item(item, aweme_id):
    video = item.get("video") or {}
    images = item.get("images") or []
    author = item.get("author") or {}
    music = item.get("music") or {}

    # ---- 封面（origin_cover 最干净）----
    cover = (
        _first_url(video.get("origin_cover"))
        or _first_url(video.get("cover"))
        or _first_url(video.get("dynamic_cover"))
    )

    # ---- 无水印视频直链 ----
    video_url = _dewatermark(
        _first_url(video.get("play_addr"))
        or _first_url(video.get("play_addr_h264"))
        or _first_url(video.get("download_addr"))
    )
    # 兜底：用 uri 拼播放接口
    if not video_url:
        pa = video.get("play_addr") or {}
        uri = pa.get("uri")
        if uri:
            video_url = f"https://www.iesdouyin.com/aweme/v1/play/?video_id={uri}&ratio=1080p&line=0"

    # ---- 图集（无水印图片）----
    image_list = []
    for img in images:
        u = _first_url(img)
        if u:
            image_list.append(u)

    result = {
        "success": True,
        "type": "images" if image_list else "video",
        "aweme_id": str(item.get("aweme_id") or aweme_id or ""),
        "desc": (item.get("desc") or "").strip(),
        "author": author.get("nickname") or "",
        "cover": cover,
        "video_url": video_url if not image_list else None,
        "music_url": _first_url(music.get("play_url")),
        "images": image_list,
        "create_time": item.get("create_time"),
    }
    return result


# --------------------------------------------------------------------------- #
# 各解析策略
# --------------------------------------------------------------------------- #
def _strategy_share_page(aweme_id):
    """策略 A：抓移动端分享页，解析 _ROUTER_DATA。无需签名，最常用。"""
    for path in ("share/video", "share/slides", "share/note"):
        url = f"https://www.iesdouyin.com/{path}/{aweme_id}/"
        try:
            _, body = http_get(url)
        except Exception:
            continue
        html = body.decode("utf-8", "ignore")
        data = extract_router_data(html)
        if not data:
            continue
        item = _find_item(data)
        if item:
            return _extract_item(item, aweme_id)
    raise ParseError("分享页未返回作品数据")


def _strategy_iteminfo_api(aweme_id):
    """策略 B：老的 iteminfo JSON 接口。有时仍可用，作为补充。"""
    url = f"https://www.iesdouyin.com/web/api/v2/aweme/iteminfo/?item_ids={aweme_id}"
    _, body = http_get(url, extra_headers={"Accept": "application/json"})
    data = json.loads(body.decode("utf-8", "ignore"))
    item = _find_item(data)
    if not item:
        raise ParseError("iteminfo 接口无数据（可能已需要 a_bogus 签名）")
    return _extract_item(item, aweme_id)


def _strategy_hybrid(original_url):
    """策略 C：兜底转发给自建的 Douyin_TikTok_Download_API 实例（它自带签名算法）。"""
    if not HYBRID_API_BASE:
        raise ParseError("未配置 HYBRID_API_BASE，跳过兜底")
    import urllib.parse
    api = f"{HYBRID_API_BASE}/api/hybrid/video_data?url={urllib.parse.quote(original_url, safe='')}&minimal=false"
    _, body = http_get(api, extra_headers={"Accept": "application/json"})
    payload = json.loads(body.decode("utf-8", "ignore"))
    data = payload.get("data") or payload
    # 该项目字段命名较散，尽量兼容
    video_url = (
        data.get("nwm_video_url_HQ")
        or data.get("nwm_video_url")
        or (data.get("video_data") or {}).get("nwm_video_url_HQ")
    )
    images = data.get("no_watermark_image_list") or data.get("images") or []
    if isinstance(images, list):
        images = [i.get("url") if isinstance(i, dict) else i for i in images]
    return {
        "success": True,
        "type": "images" if images else "video",
        "aweme_id": str(data.get("aweme_id") or ""),
        "desc": (data.get("desc") or "").strip(),
        "author": ((data.get("author") or {}).get("nickname")) or "",
        "cover": (data.get("cover_data") or {}).get("cover", {}).get("url_list", [None])[0]
        if isinstance(data.get("cover_data"), dict) else data.get("cover"),
        "video_url": video_url,
        "music_url": (data.get("music") or {}).get("play_url", {}).get("uri")
        if isinstance(data.get("music"), dict) else None,
        "images": [u for u in images if u],
        "create_time": data.get("create_time"),
    }


# --------------------------------------------------------------------------- #
# 对外统一入口
# --------------------------------------------------------------------------- #
def parse(url_or_text):
    """主入口：粘什么进来都行，返回标准化的作品信息 dict。"""
    aweme_id, final_url = resolve_aweme_id(url_or_text)

    errors = []
    for name, fn, arg in (
        ("share_page", _strategy_share_page, aweme_id),
        ("iteminfo_api", _strategy_iteminfo_api, aweme_id),
        ("hybrid", _strategy_hybrid, final_url),
    ):
        try:
            result = fn(arg)
            if result and (result.get("video_url") or result.get("images")):
                result["strategy"] = name
                return result
            errors.append(f"{name}: 无有效直链")
        except ParseError as e:
            errors.append(f"{name}: {e}")
        except Exception as e:  # noqa: BLE001
            errors.append(f"{name}: {type(e).__name__}: {e}")

    raise ParseError(
        "所有解析策略均失败（抖音可能又改版了，改 backend/douyin.py 即可）：\n  "
        + "\n  ".join(errors)
    )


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
