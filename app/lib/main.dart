import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'douyin.dart';

void main() => runApp(const DouyinApp());

const _brand = Color(0xFFFE2C55);

class DouyinApp extends StatelessWidget {
  const DouyinApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '抖音下载助手',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorSchemeSeed: _brand,
        brightness: Brightness.light,
        useMaterial3: true,
      ),
      darkTheme: ThemeData(
        colorSchemeSeed: _brand,
        brightness: Brightness.dark,
        useMaterial3: true,
      ),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _controller = TextEditingController();
  bool _loading = false;
  String? _error;
  Aweme? _result;
  String? _busyLabel; // 正在下载的项

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _parse() async {
    final text = _controller.text.trim();
    if (text.isEmpty) {
      _snack('请先粘贴抖音分享链接');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _loading = true;
      _error = null;
      _result = null;
    });
    try {
      final r = await DouyinApi.parse(text);
      if (mounted) setState(() => _result = r);
    } on ParseException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final t = data?.text?.trim();
    if (t != null && t.isNotEmpty) {
      _controller.text = t;
      await _parse();
    } else {
      _snack('剪贴板是空的');
    }
  }

  String _sanitize(String s) => s.replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '_');

  static const _mediaStore = MethodChannel('douyin_helper/media_store');

  String _mimeOf(String filename) {
    if (filename.endsWith('.mp4')) return 'video/mp4';
    if (filename.endsWith('.mp3')) return 'audio/mpeg';
    if (filename.endsWith('.jpg') || filename.endsWith('.jpeg')) {
      return 'image/jpeg';
    }
    if (filename.endsWith('.png')) return 'image/png';
    return 'application/octet-stream';
  }

  Future<File> _downloadToFile(String url, String filename) async {
    final client = HttpClient()..userAgent = mobileUA;
    try {
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set(HttpHeaders.userAgentHeader, mobileUA);
      final resp = await req.close();
      if (resp.statusCode >= 400) {
        throw '下载失败（HTTP ${resp.statusCode}）';
      }
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/$filename');
      final sink = file.openWrite();
      await resp.pipe(sink);
      return file;
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _saveOrShare(
    String? url,
    String kind,
    String filename, {
    String? text,
  }) async {
    if (url == null || url.isEmpty) {
      _snack('该内容不可用');
      return;
    }
    setState(() => _busyLabel = kind);
    try {
      final file = await _downloadToFile(url, filename);
      if (Platform.isAndroid) {
        // 直接写入系统媒体库：视频/图片进相册，音频进 Music，无需选择应用
        try {
          final where = await _mediaStore.invokeMethod<String>('saveFile', {
            'path': file.path,
            'name': filename,
            'mime': _mimeOf(filename),
          });
          _snack('已保存到 $where');
          await file.delete();
        } on PlatformException catch (e) {
          // 直接保存失败时回退到系统分享面板，至少还能手动存
          _snack('直接保存失败（${e.message}），已打开分享面板');
          await SharePlus.instance.share(
            ShareParams(files: [XFile(file.path)], text: text),
          );
        }
      } else if (Platform.isIOS) {
        await SharePlus.instance.share(
          ShareParams(files: [XFile(file.path)], text: text),
        );
      } else {
        final downloads = await getDownloadsDirectory();
        if (downloads != null) {
          final dest = File('${downloads.path}/$filename');
          await file.copy(dest.path);
          _snack('已保存到「下载」文件夹：$filename');
        } else {
          await SharePlus.instance.share(
            ShareParams(files: [XFile(file.path)]),
          );
        }
      }
    } catch (e) {
      _snack('保存失败：$e');
    } finally {
      if (mounted) setState(() => _busyLabel = null);
    }
  }

  Future<void> _copy(String? text, String label) async {
    if (text == null || text.isEmpty) {
      _snack('没有可复制的$label');
      return;
    }
    await Clipboard.setData(ClipboardData(text: text));
    _snack('$label已复制');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      body: SafeArea(
        child: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(child: _header()),
            SliverPadding(
              padding: const EdgeInsets.all(16),
              sliver: SliverList(
                delegate: SliverChildListDelegate([
                  _inputCard(scheme),
                  const SizedBox(height: 16),
                  if (_loading) _loadingCard(),
                  if (_error != null) _errorCard(scheme),
                  if (_result != null) _resultCard(scheme),
                  const SizedBox(height: 24),
                  _howCard(scheme),
                  const SizedBox(height: 24),
                  Center(
                    child: Text(
                      '仅供个人学习与备份自己有权使用的内容',
                      style: TextStyle(
                          fontSize: 12, color: scheme.onSurfaceVariant),
                    ),
                  ),
                  const SizedBox(height: 16),
                ]),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _header() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(20, 24, 20, 24),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [_brand, Color(0xFF25F4EE)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: const Row(
        children: [
          Icon(Icons.download_rounded, color: Colors.white, size: 34),
          SizedBox(width: 12),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('抖音下载助手',
                  style: TextStyle(
                      color: Colors.white,
                      fontSize: 22,
                      fontWeight: FontWeight.bold)),
              Text('无水印视频 · 封面 · 文案 · 音频 · 图集',
                  style: TextStyle(color: Colors.white70, fontSize: 13)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _inputCard(ColorScheme scheme) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _controller,
              maxLines: 3,
              minLines: 2,
              decoration: const InputDecoration(
                hintText: '粘贴抖音分享内容，例如：\n7.68 复制打开抖音… https://v.douyin.com/xxxx/',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                OutlinedButton.icon(
                  onPressed: _loading ? null : _paste,
                  icon: const Icon(Icons.content_paste),
                  label: const Text('粘贴'),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    onPressed: _loading ? null : _parse,
                    child: const Text('解析'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text('抖音里点「分享 → 复制链接」，整段粘进来即可。',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
          ],
        ),
      ),
    );
  }

  Widget _loadingCard() {
    return const Card(
      child: Padding(
        padding: EdgeInsets.all(24),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2)),
            SizedBox(width: 12),
            Text('正在解析…'),
          ],
        ),
      ),
    );
  }

  Widget _errorCard(ColorScheme scheme) {
    return Card(
      color: scheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.error_outline, color: scheme.onErrorContainer),
            const SizedBox(width: 12),
            Expanded(
              child: SelectableText(
                _error!,
                style: TextStyle(color: scheme.onErrorContainer, fontSize: 13),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _resultCard(ColorScheme scheme) {
    final d = _result!;
    final base = '${_sanitize(d.author)}_${d.awemeId}';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: d.cover != null
                      ? Image.network(
                          d.cover!,
                          width: 96,
                          height: 128,
                          fit: BoxFit.cover,
                          headers: const {'User-Agent': mobileUA},
                          errorBuilder: (_, __, ___) => _coverFallback(scheme),
                        )
                      : _coverFallback(scheme),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: scheme.secondaryContainer,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(d.isImages ? '图集' : '视频',
                            style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                                color: scheme.onSecondaryContainer)),
                      ),
                      const SizedBox(height: 8),
                      if (d.author.isNotEmpty)
                        Text('@${d.author}',
                            style:
                                const TextStyle(fontWeight: FontWeight.w600)),
                      const SizedBox(height: 6),
                      SelectableText(
                        d.desc.isEmpty ? '（无文案）' : d.desc,
                        style: const TextStyle(fontSize: 13),
                      ),
                      const SizedBox(height: 6),
                      TextButton.icon(
                        style: TextButton.styleFrom(
                            padding: EdgeInsets.zero,
                            minimumSize: const Size(0, 32),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                        onPressed: () => _copy(d.desc, '文案'),
                        icon: const Icon(Icons.copy, size: 16),
                        label: const Text('复制文案'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            if (!d.isImages) ..._videoActions(d, base),
            if (d.isImages) ..._imageActions(d, base),
          ],
        ),
      ),
    );
  }

  Widget _coverFallback(ColorScheme scheme) => Container(
        width: 96,
        height: 128,
        color: scheme.surfaceContainerHighest,
        child: Icon(Icons.image, color: scheme.onSurfaceVariant),
      );

  List<Widget> _videoActions(Aweme d, String base) {
    final busy = _busyLabel;
    return [
      FilledButton.icon(
        onPressed: busy != null
            ? null
            : () => _saveOrShare(d.videoUrl, 'video', '$base.mp4', text: d.desc),
        icon: busy == 'video'
            ? const _MiniSpinner()
            : const Icon(Icons.download_rounded),
        label: Text(Platform.isAndroid ? '下载无水印视频' : '保存无水印视频'),
      ),
      const SizedBox(height: 10),
      Row(
        children: [
          Expanded(
            child: OutlinedButton.icon(
              onPressed: busy != null
                  ? null
                  : () => _saveOrShare(d.cover, 'cover', '$base.jpg'),
              icon: const Icon(Icons.image, size: 18),
              label: const Text('封面'),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: OutlinedButton.icon(
              onPressed: busy != null || d.musicUrl == null
                  ? null
                  : () => _saveOrShare(d.musicUrl, 'audio', '$base.mp3'),
              icon: const Icon(Icons.music_note, size: 18),
              label: const Text('音频'),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: OutlinedButton.icon(
              onPressed: () => _copy(d.videoUrl, '直链'),
              icon: const Icon(Icons.link, size: 18),
              label: const Text('直链'),
            ),
          ),
        ],
      ),
    ];
  }

  List<Widget> _imageActions(Aweme d, String base) {
    return [
      OutlinedButton.icon(
        onPressed: _busyLabel != null
            ? null
            : () => _saveOrShare(d.cover, 'cover', '$base.jpg'),
        icon: const Icon(Icons.image, size: 18),
        label: const Text('保存封面'),
      ),
      const SizedBox(height: 12),
      GridView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        itemCount: d.images.length,
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 3,
          crossAxisSpacing: 8,
          mainAxisSpacing: 8,
          childAspectRatio: 0.75,
        ),
        itemBuilder: (_, i) {
          return GestureDetector(
            onTap: () =>
                _saveOrShare(d.images[i], 'image', '${base}_${i + 1}.jpg'),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Image.network(d.images[i],
                      fit: BoxFit.cover,
                      headers: const {'User-Agent': mobileUA},
                      errorBuilder: (_, __, ___) =>
                          const ColoredBox(color: Colors.black12)),
                  const Positioned(
                    right: 6,
                    bottom: 6,
                    child: CircleAvatar(
                      radius: 12,
                      backgroundColor: Colors.black54,
                      child:
                          Icon(Icons.download, size: 14, color: Colors.white),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    ];
  }

  Widget _howCard(ColorScheme scheme) {
    return Card(
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          title: const Text('这些"去水印"工具的原理是什么？',
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          children: [
            Text(
              '1. 抖音存的原片本来就没有水印，水印是点官方"下载"时才现加的。\n'
              '2. 分享短链接跳转后能拿到视频的真实 ID。\n'
              '3. 用这个 ID 请求抖音接口，返回的 JSON 里就有播放地址、封面、文案、音乐。\n'
              '4. 取其中的「播放地址」（而非下载地址）就是无水印原片；文案就是 desc 字段。\n'
              '5. 那些小程序技术上和这一样，广告纯粹是它们的盈利手段。',
              style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}

class _MiniSpinner extends StatelessWidget {
  const _MiniSpinner();
  @override
  Widget build(BuildContext context) {
    return const SizedBox(
      width: 16,
      height: 16,
      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
    );
  }
}
