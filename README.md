# 抖音下载助手 · DouyinHelper v1.1.0

保存视频、封面、音频和图集，复制文案与播放地址。Android 和 macOS 可以独立使用原生 App。电脑也可以用 Chrome / Edge 扩展搭配本地网页，或单独用扩展下载。

仅用于个人学习与备份自己有权使用的作品。请遵守平台规则，尊重原作者的版权和隐私。

## 选择提取方式

匿名分享页有时只显示「请尝试在抖音内观看」，旧的 iteminfo 接口也可能返回空响应。遇到这种情况，可以从以下两条途径获取作品。

| 途径 | 原生 App | 电脑浏览器 |
| --- | --- | --- |
| 在可见页面提取 | 点「内置网页提取」，在抖音官网打开作品 | 用 [Chrome / Edge 扩展](browser-extension/) 读取当前标签页的作品 |
| 配置解析服务 | 设置中填写自建 DouyinHelper 后端、TikHub 或 Hybrid | 在本机网页的「解析 API 设置」中填写 TikHub 或 Hybrid |

网页提取只读取你正常打开的作品页面已经加载的响应、页面数据和可见媒体。**如需登录或验证，请在抖音页面自行完成。** 助手不会自动操作验证界面、生成反爬签名或伪装浏览器。视频优先使用作品的播放地址，无法去除已经嵌入画面的水印。若页面只提供临时 `blob:` 地址且没有可读的作品数据，请打开作品详情后重试。

## 原生 App

从 [Releases](../../releases) 下载 Android 安装包 `douyin-helper-android.apk` 或 macOS 磁盘映像 `douyin-helper-macos.dmg`。Mac 版拖入「应用程序」即可安装。构建产物未做 Apple 开发者签名和公证，请确认来源可信后使用。

1. 在抖音点「分享 → 复制链接」。回到 App 点「粘贴并解析」，也可以输入作品 ID 或完整的作品 JSON。
2. 可直接点「内置网页提取」，也可以在解析失败后点「打开内置网页提取该视频」。等待页面加载。若没有自动返回，播放视频或打开图集后点「提取当前作品」。
3. 在作品卡片上保存视频、音频或封面，点图集缩略图逐张保存。右上角齿轮可随时更改服务地址。

**Android** 保留了 MediaStore 直存。视频和图片会出现在系统相册，音频进入音乐库。对应目录为 `Movies/抖音下载助手`、`Pictures/抖音下载助手`、`Music/抖音下载助手`。Android 9 及以下按需申请写入权限，保存失败时回退到系统分享面板。**macOS** 默认保存到「下载」文件夹。

## 本地网页版

在仓库根目录运行，解析、接收推送和下载代理只依赖 Python 3 标准库。

```sh
python backend/main.py
# macOS / Linux 也可使用 python3 backend/main.py 或 ./run.sh
```

打开 [本机助手](http://localhost:8000)。默认监听 `0.0.0.0:8000`，可通过环境变量 `HOST` 和 `PORT` 修改。如果只在本机使用，建议设置 `HOST=127.0.0.1`。同一可信局域网内的手机可打开电脑的局域网地址，例如 `http://192.168.1.8:8000`，或把该地址填入 App 的「自建后端地址」。

局域网访问没有账号隔离。能访问服务的设备可以查看最近推送、下载作品和使用已配置的解析额度，请勿将端口暴露到公网。只有在服务器本机通过 localhost 或 127.0.0.1 打开的页面可以修改解析设置。

**语音转文字** 是可选功能。将 `ffmpeg` 安装到系统 PATH，运行 `python -m pip install faster-whisper`，然后在视频卡片上点「提取语音文案」。首次使用会下载模型，默认模型为 `small`，可通过 `WHISPER_MODEL` 修改。

### Chrome / Edge 浏览器扩展

1. 下载并解压仓库源码，进入 `chrome://extensions` 或 `edge://extensions`，开启「开发者模式」。
2. 选择「加载已解压的扩展程序」，选中包含 `manifest.json` 的 [browser-extension/](browser-extension/) 文件夹。
3. 打开或刷新抖音官网的作品页。等视频或图集正常加载，点击扩展，在弹窗中核对作者、文案和类型。切换作品后可点「重新读取」。
4. 选择「一键推送到本地下载助手」。默认推送至 `http://127.0.0.1:8000`，其他端口可在「助手地址」里设置。切回已打开的助手网页即可看到作品，也可点击「打开助手」。

网页显示期间约每 2 秒检查一次新推送，切回标签页时立即检查。最近 20 条保存在服务内存中，重启即清空。推送只在点击按钮后发生。浏览器若提示本地网络权限，由你决定是否允许。

无需运行 Python 服务也可「复制作品 JSON」或「直接下载无水印视频 / 图集」。直接下载时扩展会申请可选的下载权限。复制和推送无需此权限。

### 手动粘贴 JSON

把完整的 `aweme_detail`、`item_list`、`_ROUTER_DATA`、`RENDER_DATA` 响应或扩展复制的 JSON 粘贴到网页或 App 输入框。解析 JSON 不调用外部解析服务。示例中的地址只用于展示格式。

```json
{
  "aweme_id": "7324602766213598501",
  "desc": "示例作品",
  "author": "示例作者",
  "video_url": "https://v3.douyinvod.com/example.mp4",
  "images": []
}
```

图集填写 `images` 地址列表。还可提供 `cover` 和 `music_url`。请勿把 Cookie、请求头或密钥粘贴进作品输入框。媒体地址可能过期，过期后重新打开作品提取。

## 解析 API 设置

外部服务默认关闭。链接解析顺序为 App 自建后端（如有）→ 分享页 → TikHub Web / App v3 → Hybrid → iteminfo。未配置的服务会跳过。第三方服务会收到作品 ID 或链接，可能按请求计费。请使用可信地址，向外部服务发送密钥时优先使用 HTTPS。

| 后端配置文件字段 | 环境变量 | 用途 |
| --- | --- | --- |
| `tikhub_api_base` | `TIKHUB_API_BASE` | 默认 `https://api.tikhub.io` |
| `tikhub_api_key` | `TIKHUB_API_KEY` | 填写密钥后启用 TikHub [Web](https://docs.tikhub.io/186826141e0) 和 [App v3](https://docs.tikhub.io/186826219e0) 单作品接口 |
| `hybrid_api_base` | `HYBRID_API_BASE` | [Douyin_TikTok_Download_API](https://github.com/Evil0ctal/Douyin_TikTok_Download_API) 实例地址，如 `http://127.0.0.1:8080` |
| `douyin_cookie` | `DOUYIN_COOKIE` | 可选。仅用于抖音官网 HTTPS 请求，不发送到外部 API |

只填写服务根地址，无需附加接口路径。App 和网页设置彼此独立。App 把 JSON 保存在应用支持目录。网页保存到已被 Git 忽略的 `backend/.douyin_config.json`，改动即时生效。文件中存在的字段优先于环境变量。密钥和 Cookie 留空保留原值，勾选清除会保存空值并停用对应环境变量。删除该字段可恢复环境变量。两端的设置文件均为本地明文，请妥善保管。

| 本地接口 | 用法 |
| --- | --- |
| `POST /api/parse` | 提交 `{"url":"分享链接或 JSON 文本"}`，返回标准化作品 |
| `GET /api/config`、`POST /api/config` | 读取脱敏状态或按上表字段保存。清除标记为 `clear_tikhub_api_key`、`clear_douyin_cookie` |
| `POST /api/ingest` | 提交原始作品 JSON 或标准化作品，返回 `seq` 和 `item` |
| `GET /api/ingested?since=0` | 返回序号大于 `since` 的 `items`。下一次请求使用上次返回的 `seq` |

## 测试和构建

```sh
python backend/test_douyin.py
node --test browser-extension/tests/observer.test.cjs
cd app
flutter pub get
flutter test
flutter build apk --release
# 在安装了 Xcode 的 Mac 上运行
flutter build macos --release
```

[GitHub Actions](.github/workflows/build.yml) 使用 Flutter 3.44.9 stable，Android 使用 JDK 17 和 Android SDK。合并到 main 时运行测试并构建两端应用。推送 `v*` 标签后，测试与构建均通过才会发布 APK 和 DMG。
