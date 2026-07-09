"""
纯函数单元测试（不联网）。
验证解析骨架：链接提取、ID 识别、_ROUTER_DATA 解析、字段抠取、去水印。
运行:  python3 backend/test_douyin.py
"""
import json
import douyin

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
    print(("  ✓ " if cond else "  ✗ ") + name)
    assert cond, "FAILED: " + name


def main():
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
    import main as server
    check("允许 douyinvod.com", server.host_allowed("https://v3-web.douyinvod.com/x.mp4"))
    check("允许子域 p1.douyinpic.com", server.host_allowed("https://p1.douyinpic.com/a.jpg"))
    check("拒绝 evil.com", not server.host_allowed("https://evil.com/x"))
    check("拒绝伪装 douyin.com.evil.com", not server.host_allowed("https://douyin.com.evil.com/x"))

    print("\n全部通过 ✅")


if __name__ == "__main__":
    main()
