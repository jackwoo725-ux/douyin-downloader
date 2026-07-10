# 抖音下载助手 · DouyinHelper

粘贴抖音分享链接 → 一键拿到**无水印视频、封面、文案、音频、图集**。
没有广告、没有会员、没有服务器，数据只在你自己的设备上处理。

> ⚠️ 仅供个人学习与备份**自己有权使用**的内容。请遵守抖音用户协议与相关法律，尊重原作者版权，切勿用于侵权、商用或二次分发。

提供三种形态，任选其一：

| 形态 | 平台 | 说明 |
|------|------|------|
| 📱 **原生 App** | 安卓 APK / Mac 应用 | 独立安装，不依赖电脑。见 [下载安装](#-下载安装原生-app) |
| 🌐 **网页版** | Mac / 安卓浏览器 | 电脑跑一个本地小服务，手机同 WiFi 访问。见 [网页版](#-网页版mac--安卓浏览器) |
| 🛠 **源码构建** | 全平台 | 自己编译。见 [从源码构建](#-从源码构建) |

---

## 一、原理：这些"去水印"工具是怎么实现的？

那些要看广告的小程序，技术上其实很简单，广告纯粹是它们的盈利手段：

| 功能 | 原理 |
|------|------|
| **去水印** | 抖音存的原片**本来就没水印**，水印是点官方"下载"时才现加的。取「播放地址」而非「下载地址」，拿到的自然是无水印原片。 |
| **下载视频** | 分享短链接跳转 → 拿到视频真实 ID → 请求抖音接口拿到一段 JSON → 里面就有播放地址。 |
| **提取封面** | 同一段 JSON 里的 `cover` / `origin_cover` 字段。 |
| **提取文案** | 同一段 JSON 里的 `desc` 字段（作者写的文字）。 |

唯一会随抖音改版而失效的，是接口的反爬签名（`a_bogus`/`X-Bogus`）。本项目把这块逻辑全部收敛在一个文件里（App 是 [`app/lib/douyin.dart`](app/lib/douyin.dart)，网页版是 [`backend/douyin.py`](backend/douyin.py)），坏了只改一处。本项目采用的**分享页解析**主策略不需要签名，稳定性较好。

## 二、📱 下载安装（原生 App）

到本仓库的 **[Releases](../../releases)** 页面下载：

### 安卓
1. 下载 `douyin-helper-android.apk` 到手机。
2. 点开安装，按提示允许「安装未知来源应用」。

### Mac
1. 下载 `douyin-helper-macos.dmg`，打开后把「抖音下载助手」拖进「应用程序」。
2. 因为没做苹果开发者签名，首次打开会提示"无法验证/已损坏"。解决办法二选一：
   - 在「访达」里找到 App，**右键 → 打开**，再点「打开」；或
   - 终端执行：`xattr -dr com.apple.quarantine "/Applications/抖音下载助手.app"`

> 安装包由 GitHub Actions 自动构建（见 [`.github/workflows/build.yml`](.github/workflows/build.yml)），源码可查、可自行编译，安全放心。

### 怎么用
抖音里点「分享 → 复制链接」，回到 App 点「粘贴」即可自动解析：
- 视频：下载无水印视频 / 保存封面 / 下载音频 / 复制文案与直链。安卓直接保存到手机：视频和图片进相册（`Movies/抖音下载助手`、`Pictures/抖音下载助手`），音频进 `Music/抖音下载助手`；Mac 保存到「下载」文件夹。
- 图集：逐张保存无水印图片。

## 三、🌐 网页版（Mac + 安卓浏览器）

不想装 App 时，可以在 Mac 上跑一个本地小服务，手机同 WiFi 直接用浏览器访问。**零第三方依赖，只要有 Python 3：**

```bash
cd 抖音视频下载
./run.sh          # 或 python3 backend/main.py
```

- Mac：浏览器打开终端提示的 `http://localhost:8000`。
- 安卓：手机连**同一个 WiFi**，浏览器打开终端提示的 `http://192.168.x.x:8000`，可「添加到主屏幕」当 App 用。

网页版还额外支持**语音转文字**（把视频里说的话转成文字），需先 `pip install faster-whisper`（已内置 ffmpeg 调用）。

## 四、🛠 从源码构建

### 原生 App（Flutter）
```bash
cd app
flutter pub get
flutter build apk --release      # 安卓：build/app/outputs/flutter-apk/app-release.apk
flutter build macos --release    # Mac：build/macos/Build/Products/Release/douyin_helper.app
```
需要 Flutter SDK。安卓还需 Android SDK + JDK 17；Mac 还需 Xcode。没有本地工具链也没关系——**推 tag 就能让 GitHub Actions 云端出包**：

```bash
git tag v1.0.0 && git push origin v1.0.0
```
构建完成后，安装包会自动出现在 Releases 页面。

### 验证解析逻辑（不装 Flutter 也能跑）
```bash
cd app
dart run tool/probe.dart '<抖音分享链接>'
```

## 五、解析失败了怎么办？

抖音接口经常改。按可靠性从低到高：
1. **改主策略**：解析逻辑都在 `app/lib/douyin.dart` / `backend/douyin.py`，结构清晰，跟着抖音新接口改即可。
2. **网页版加 Cookie**：`export DOUYIN_COOKIE="浏览器里复制的抖音 Cookie"` 再启动，成功率更高。
3. **网页版挂兜底引擎**：本地用 Docker 跑 [`Evil0ctal/Douyin_TikTok_Download_API`](https://github.com/Evil0ctal/Douyin_TikTok_Download_API)（内置签名算法），设 `export HYBRID_API_BASE="http://127.0.0.1:8080"`，解析失败时自动转发给它。

## 六、目录结构

```
.
├── app/                     # Flutter 原生 App（安卓 + Mac）
│   ├── lib/douyin.dart      #   解析核心（Dart 版）
│   ├── lib/main.dart        #   界面
│   └── tool/probe.dart      #   命令行验证脚本
├── backend/                 # 网页版后端（零依赖 Python）
│   ├── main.py              #   本地服务器 + 下载代理 + 语音识别
│   ├── douyin.py            #   解析核心（Python 版）
│   └── test_douyin.py       #   单元测试
├── frontend/                # 网页版前端（PWA）
├── .github/workflows/       # 云端自动构建安装包
├── run.sh
└── README.md
```

## 免责声明

本项目仅用于技术学习与研究，以及个人对**自己有权使用**内容的备份。使用者需自行承担合规责任，因滥用导致的任何后果由使用者负责，作者不承担任何责任。
