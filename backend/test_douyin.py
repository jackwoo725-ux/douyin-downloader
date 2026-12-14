"""离线解析测试和本机 HTTP 集成测试。运行 python backend/test_douyin.py。"""
from http.client import HTTPConnection
from http.server import ThreadingHTTPServer
import json
import os
from pathlib import Path
import tempfile
import threading
import unittest
from unittest.mock import patch
from urllib.parse import quote

import douyin
import main as server


# 一个贴近真实的作品对象
ITEM = {
    "aweme_id": "7324602766213598501",
    "desc": "这是一段视频文案 #测试 @某人",
    "author": {"nickname": "测试作者"},
    "video": {
        "play_addr": {
            "url_list": [
                "http://v3-web.douyinvod.com/playwm/abc/?a=1",
                "https://v3-web.douyinvod.com/playwm/abc/?a=1",
            ],
            "uri": "v0300fg10000abc",
        },
        "cover": {"url_list": ["https://p1.douyinpic.com/cover.jpg"]},
        "origin_cover": {"url_list": ["https://p1.douyinpic.com/origin.jpg"]},
    },
    "music": {"play_url": {"url_list": ["https://sf.douyinstatic.com/music.mp3"]}},
}

# 模拟分享页里的 _ROUTER_DATA（对象字面量形态）
ROUTER = {
    "loaderData": {
        "video_(id)/page": {"videoInfoRes": {"item_list": [ITEM]}}
    },
    "other": {"noise": True},
}

# 图集作品
IMG_ITEM = {
    "aweme_id": "7300000000000000000",
    "desc": "图集文案",
    "author": {"nickname": "作者"},
    "images": [
        {"url_list": ["https://p1.douyinpic.com/1.jpg", "http://p1.douyinpic.com/1.jpg"]},
        {"url_list": ["https://p1.douyinpic.com/2.jpg"]},
    ],
}


def check(name, cond):
    print(("  OK " if cond else "  FAIL ") + name)
    assert cond, "FAILED: " + name


def original_checks():
    print("1) 链接与 ID 提取")
    share_text = "7.68 复制打开抖音，看看【作者的作品】 https://v.douyin.com/iRxAbcd/ 很有意思，，"
    url = douyin.extract_url(share_text)
    check("从分享文案提取到链接", url == "https://v.douyin.com/iRxAbcd/")
    check("链接末尾的中文标点被正确排除", "，" not in url)
    check("从 /video/ 长链抠 id", douyin._id_from_string("https://www.douyin.com/video/7324602766213598501") == "7324602766213598501")
    check("从 modal_id 抠 id", douyin._id_from_string("https://www.douyin.com/?modal_id=7324602766213598501") == "7324602766213598501")
    check("纯数字 id 直接识别", douyin.extract_url("7324602766213598501") == "7324602766213598501")

    print("2) _ROUTER_DATA 解析（对象字面量）")
    html_obj = "<script>window._ROUTER_DATA = " + json.dumps(ROUTER, ensure_ascii=False) + ";</script>"
    data = douyin.extract_router_data(html_obj)
    check("对象字面量能解析", data is not None)
    item = douyin._find_item(data)
    check("深度搜索命中作品对象", item is not None and item.get("aweme_id") == ITEM["aweme_id"])

    print("3) _ROUTER_DATA 解析（字符串字面量，双重编码）")
    inner = json.dumps(ROUTER, ensure_ascii=False)
    html_str = "<script>window._ROUTER_DATA = " + json.dumps(inner) + ";</script>"
    data2 = douyin.extract_router_data(html_str)
    check("字符串字面量也能解析", data2 is not None and douyin._find_item(data2) is not None)

    print("4) 字段抠取 + 去水印")
    out = douyin._extract_item(item, ITEM["aweme_id"])
    check("类型为 video", out["type"] == "video")
    check("文案正确", out["desc"] == "这是一段视频文案 #测试 @某人")
    check("作者正确", out["author"] == "测试作者")
    check("封面取 origin_cover", out["cover"] == "https://p1.douyinpic.com/origin.jpg")
    check("视频直链已去水印(playwm→play)", "playwm" not in out["video_url"] and "/play/" in out["video_url"])
    check("视频直链优先 https", out["video_url"].startswith("https"))
    check("音乐链接正确", out["music_url"] == "https://sf.douyinstatic.com/music.mp3")

    print("5) 图集抠取")
    out2 = douyin._extract_item(IMG_ITEM, IMG_ITEM["aweme_id"])
    check("类型为 images", out2["type"] == "images")
    check("图片数量为 2", len(out2["images"]) == 2)
    check("图片优先 https", all(u.startswith("https") for u in out2["images"]))
    check("图集无 video_url", out2["video_url"] is None)

    print("6) 下载代理域名白名单")
    check("允许 douyinvod.com", server.host_allowed("https://v3-web.douyinvod.com/x.mp4"))
    check("允许子域 p1.douyinpic.com", server.host_allowed("https://p1.douyinpic.com/a.jpg"))
    check("拒绝 evil.com", not server.host_allowed("https://evil.com/x"))
    check("拒绝伪装 douyin.com.evil.com", not server.host_allowed("https://douyin.com.evil.com/x"))


class ConfigTestCase(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name) / ".douyin_config.json"
        for p in (patch.object(douyin, "CONFIG_PATH", self.path),
                  patch.dict(os.environ, {k.upper(): "" for k in douyin._DEFAULTS})):
            p.start()
            self.addCleanup(p.stop)


class ParserTests(ConfigTestCase):
    def test_existing_six_groups(self):
        original_checks()

    def test_allowed_urls(self):
        for suffix in server.ALLOWED_SUFFIXES:
            self.assertTrue(server.host_allowed(f"https://a.{suffix}/video.mp4"))
        for url in ("file://douyin.com/etc", "https://evil.com@douyin.com/",
                    "https://douyin.com:1234/", "http://localhost/", "https://notdouyin.com/"):
            self.assertFalse(server.host_allowed(url))
        with self.assertRaises(douyin.ParseError):
            douyin.CheckedRedirect(server.host_allowed).redirect_request(
                None, None, 302, "", {}, "http://127.0.0.1/")
        with patch.object(douyin, "http_get") as get, self.assertRaises(douyin.ParseError):
            douyin.parse("http://localhost/")
        get.assert_not_called()

    def test_known_restrictions(self):
        for page in ("抱歉出错了 请尝试在抖音内观看", "window._ROUTER_DATA = {\"loaderData\":{}}"):
            with patch.object(douyin, "http_get", return_value=("", page.encode())):
                with self.assertRaisesRegex(douyin.ParseError, "抖音已限制匿名分享页直出"):
                    douyin._strategy_share_page(ITEM["aweme_id"])
        with patch.object(douyin, "http_get", return_value=("", b"")):
            with self.assertRaisesRegex(douyin.ParseError, "iteminfo 接口返回空响应"):
                douyin._strategy_iteminfo_api(ITEM["aweme_id"])
            with self.assertRaisesRegex(douyin.ParseError, "Chrome/Edge.*解析 API 设置"):
                douyin.parse(ITEM["aweme_id"])

    def test_json_never_calls_network(self):
        with patch.object(douyin, "http_get") as get:
            for raw in ({"aweme_detail": ITEM}, {"_ROUTER_DATA": ROUTER},
                        {"RENDER_DATA": quote(json.dumps(ROUTER))}, {"item_list": [ITEM]}):
                out = douyin.parse("  \n" + json.dumps(raw))
                self.assertEqual(out["video_url"], "https://v3-web.douyinvod.com/play/abc/?a=1")
                self.assertEqual(out["author"], "测试作者")
            with self.assertRaises(douyin.ParseError):
                douyin.parse('{"unfinished":"https://www.douyin.com/"')
            get.assert_not_called()

    def test_hybrid_shapes(self):
        douyin.update_config({"hybrid_api_base": "http://localhost:8080/"})
        url = "https://v3.douyinvod.com/abc.mp4"
        for data in ({"video_url": url}, {"nwm_video_url": [{"url": url}]},
                     {"video_url": {"url_list": [url]}},
                     {"video_data": {"nwm_video_url_HQ": {"url": url}}},
                     {"aweme_detail": ITEM}, ITEM):
            body = json.dumps({"data": data}).encode()
            with patch.object(douyin, "http_get", return_value=("", body)) as get:
                result = douyin._strategy_hybrid("https://v.douyin.com/abcd/", ITEM["aweme_id"])
                self.assertIn(result["video_url"], (url, "https://v3-web.douyinvod.com/play/abc/?a=1"))
                self.assertIn("/api/hybrid/video_data?url=https%3A%2F%2Fv.douyin.com", get.call_args.args[0])
        gallery = {"data": {"image_data": {"no_watermark_image_list": IMG_ITEM["images"]}}}
        self.assertEqual(len(douyin.normalize_item(gallery)["images"]), 2)

    def test_requested_work_wins_over_recommendations(self):
        items = {"item_list": [IMG_ITEM, ITEM]}
        self.assertEqual(douyin.normalize_item(items, ITEM["aweme_id"])["type"], "video")
        with self.assertRaises(douyin.ParseError):
            douyin.normalize_item(items, "999")

    def test_tikhub_fallback_and_priority(self):
        douyin.update_config({"tikhub_api_key": "test-key", "hybrid_api_base": "http://localhost:8080"})
        responses = [("", "抱歉出错了".encode()), ("", b""),
                     ("", json.dumps({"data": {"aweme_detail": ITEM}}).encode())]
        with patch.object(douyin, "http_get", side_effect=responses) as get:
            result = douyin.parse(ITEM["aweme_id"])
            self.assertEqual(result["strategy"], "tikhub")
            self.assertIn("/play/", result["video_url"])
            for channel, call in zip(("web", "app/v3"), get.call_args_list[1:]):
                self.assertEqual(call.args[0], f"https://api.tikhub.io/api/v1/douyin/{channel}/fetch_one_video?aweme_id={ITEM['aweme_id']}")
                self.assertEqual(call.kwargs["extra_headers"]["Authorization"], "Bearer test-key")


class EndpointTests(ConfigTestCase):
    @classmethod
    def setUpClass(cls):
        class LocalHandler(server.Handler):
            def log_message(self, *args):
                pass

            def do_GET(self):
                if self.path.startswith("/api/v1/"):
                    return self._send_json({"data": {"aweme_detail": ITEM},
                                            "request_headers": dict(self.headers)})
                super().do_GET()

        cls.httpd = ThreadingHTTPServer(("127.0.0.1", 0), LocalHandler)
        cls.worker = threading.Thread(target=cls.httpd.serve_forever, daemon=True)
        cls.worker.start()
        cls.base = "http://%s:%d" % cls.httpd.server_address

    @classmethod
    def tearDownClass(cls):
        cls.httpd.shutdown()
        cls.httpd.server_close()
        cls.worker.join()

    def request(self, path, data=None, method=None, origin=None, expected=200):
        conn = HTTPConnection(*self.httpd.server_address, timeout=3)
        try:
            headers = {"Content-Type": "application/json"}
            if origin:
                headers["Origin"] = origin
            conn.request(method or ("POST" if data is not None else "GET"), path,
                         json.dumps(data).encode() if data is not None else None, headers)
            response = conn.getresponse()
            raw = response.read()
            self.assertEqual(response.status, expected, raw)
            if path == "/api/ingest":
                self.assertEqual(response.headers["Access-Control-Allow-Origin"], "*")
                if method == "OPTIONS":
                    self.assertEqual(response.headers["Access-Control-Allow-Private-Network"], "true")
                    self.assertIn("Content-Type", response.headers["Access-Control-Allow-Headers"])
            return json.loads(raw) if raw else None
        finally:
            conn.close()

    def test_config(self):
        os.environ["TIKHUB_API_KEY"] = "env-secret"
        cfg = self.request("/api/config")
        self.assertTrue(cfg["has_tikhub_key"])
        self.assertNotIn("env-secret", str(cfg))
        self.request("/api/config", {"hybrid_api_base": self.base + "/"})
        self.assertNotIn("env-secret", self.path.read_text())
        data = {"tikhub_api_key": "saved-secret", "douyin_cookie": "private=123",
                "tikhub_api_base": self.base}
        for status in (self.request("/api/config", data, origin=self.base), self.request("/api/config")):
            self.assertNotIn("saved-secret", str(status))
            self.assertNotIn("private=123", str(status))
            self.assertTrue(status["has_douyin_cookie"])
            self.assertEqual(status["hybrid_api_base"], self.base)
        self.request("/api/config", {"tikhub_api_key": "", "douyin_cookie": status["douyin_cookie_masked"]})
        self.assertEqual(json.loads(self.path.read_text())["tikhub_api_key"], "saved-secret")
        self.assertEqual(douyin.get_config()["douyin_cookie"], "private=123")
        self.request("/api/config", {"tikhub_api_base": "https://other.test"}, origin="https://other.test", expected=403)
        self.request("/api/config", {"hybrid_api_base": "file:///tmp"}, expected=400)
        self.assertEqual(douyin.get_config()["tikhub_api_base"], self.base)
        cleared = self.request("/api/config", {"clear_tikhub_api_key": True, "clear_douyin_cookie": True})
        self.assertFalse(cleared["has_douyin_cookie"] or cleared["has_tikhub_key"])

    def test_external_http_headers(self):
        douyin.update_config({"douyin_cookie": "private=123"})
        _, raw = douyin.http_get(self.base + "/api/v1/test", external=True,
                                 extra_headers={"Authorization": "Bearer test"})
        headers = json.loads(raw)["request_headers"]
        self.assertNotIn("Cookie", headers)
        self.assertEqual(headers["Authorization"], "Bearer test")

    def test_ingest_and_poll(self):
        for origin in ("https://www.douyin.com", "chrome-extension://example"):
            self.request("/api/ingest", method="OPTIONS", origin=origin, expected=204)
        first = self.request("/api/ingest", {"aweme_detail": ITEM}, origin="https://www.douyin.com")
        self.assertIn("/play/", first["item"]["video_url"])
        second = self.request("/api/ingest", {"images": ["https://p.douyinpic.com/a.jpg"], "author": "Alice"})
        poll = self.request(f"/api/ingested?since={first['seq']}")
        self.assertEqual(poll["seq"], second["seq"])
        self.assertEqual([i["author"] for i in poll["items"]], ["Alice"])
        self.assertFalse(self.request(f"/api/ingested?since={poll['seq']}")["items"])
        self.request("/api/ingest", {"video_url": "javascript:alert(1)"}, expected=400)
        self.request("/api/ingested?since=oops", expected=400)
        for _ in range(21):
            self.request("/api/ingest", first["item"])
        self.assertEqual(len(self.request("/api/ingested")["items"]), 20)
        self.assertEqual(self.request("/api/parse", {"url": json.dumps(first["item"])})["author"],
                         first["item"]["author"])


if __name__ == "__main__":
    unittest.main(verbosity=2)
