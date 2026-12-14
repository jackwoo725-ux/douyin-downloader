import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'config_store.dart';
import 'douyin.dart';
import 'settings_dialog.dart';
import 'webview_extractor.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(DouyinApp(config: await loadAppConfig()));
}

const _brand = Color(0xFFFE2C55);

class DouyinApp extends StatelessWidget {
  const DouyinApp({super.key, this.config = const AppConfig()});

  final AppConfig config;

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
      home: HomePage(config: config),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.config});

  final AppConfig config;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _controller = TextEditingController();
  late AppConfig _config = widget.config;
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
      _snack('请先粘贴抖音分享链接或作品 JSON');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _loading = true;
      _error = null;
      _result = null;
    });
    try {
      final r = await DouyinApi.parse(text, config: _config);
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
    if (!mounted || _loading) return;
    final t = data?.text?.trim();
    if (t != null && t.isNotEmpty) {
      _controller.text = t;
      await _parse();
    } else {
      _snack('剪贴板是空的');
    }
  }

  Future<void> _settings() async {
    final next = await showDialog<AppConfig>(
      context: context,
      builder: (_) => SettingsDialog(config: _config),
      barrierDismissible: false,
    );
    if (!mounted || next == null) return;
    setState(() => _config = next);
    _snack('解析设置已保存');
  }

  Future<void> _extractInWebView() async {
    FocusScope.of(context).unfocus();
    setState(() => _loading = true);
    try {
      final uri = await DouyinApi.webViewUri(_controller.text.trim());
      if (!mounted) return;
      final item = await Navigator.of(context).push<Aweme>(
        MaterialPageRoute(builder: (_) => WebViewExtractPage(uri: uri)),
      );
      if (!mounted || item == null) return;
      setState(() {
        _error = null;
        _result = item;
      });
    } on ParseException catch (e) {
      _snack(e.message);
    } catch (_) {
      _snack('无法打开内置网页，请检查抖音链接后重试');
    } finally {
      if (mounted) setState(() => _loading = false);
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
    final client = HttpClient()..userAgent = appUserAgent;
    try {
      final req = await client.getUrl(Uri.parse(url));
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
      appBar: AppBar(
        title: const Text('抖音下载助手'),
        leading: const Icon(Icons.download_rounded, size: 30),
        titleSpacing: 0,
        foregroundColor: Colors.white,
        flexibleSpace: const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [_brand, Color(0xFF236A78)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
        ),
        actions: [
          IconButton(
            tooltip: '解析 API 设置',
            onPressed: _loading ? null : _settings,
            icon: const Icon(Icons.settings),
          ),
        ],
      ),
      body: SafeArea(
        child: CustomScrollView(
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.all(16),
              sliver: SliverList(
                delegate: SliverChildListDelegate([
                  _inputCard(scheme),
                  const SizedBox(height: 16),
                  if (_loading) _loadingCard(),
                  if (!_loading && _error != null) _errorCard(scheme),
                  if (_result != null) _resultCard(scheme),
                  const SizedBox(height: 24),
                  _howCard(scheme),
                  const SizedBox(height: 24),
                  Center(
                    child: Text(
                      '仅供个人学习与备份自己有权使用的内容',
                      style: TextStyle(
                        fontSize: 12,
                        color: scheme.onSurfaceVariant,
                      ),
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

  Widget _inputCard(ColorScheme scheme) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _controller,
              readOnly: _loading,
              maxLines: 3,
              minLines: 2,
              decoration: const InputDecoration(
                labelText: '抖音分享内容、作品 ID 或 JSON',
                hintText: '例如 https://v.douyin.com/xxxx/',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                FilledButton(
                  onPressed: _loading ? null : _parse,
                  child: const Text('解析'),
                ),
                OutlinedButton.icon(
                  onPressed: _loading ? null : _paste,
                  icon: const Icon(Icons.content_paste),
                  label: const Text('粘贴并解析'),
                ),
                FilledButton.tonalIcon(
                  onPressed: _loading ? null : _extractInWebView,
                  icon: const Icon(Icons.language),
                  label: const Text('内置网页提取'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              '在抖音点「分享 → 复制链接」，可直接粘贴整段分享文案。',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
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
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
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
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SelectableText(
              _error!,
              style: TextStyle(color: scheme.onErrorContainer, fontSize: 13),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _extractInWebView,
              icon: const Icon(Icons.language),
              label: const Text('打开内置网页提取该视频'),
            ),
            TextButton.icon(
              onPressed: _settings,
              icon: const Icon(Icons.settings),
              label: const Text('配置解析 API'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _resultCard(ColorScheme scheme) {
    final d = _result!;
    final base = _sanitize('${d.author}_${d.awemeId}');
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
                          headers: const {'User-Agent': appUserAgent},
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
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: scheme.secondaryContainer,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          d.isImages ? '图集' : '视频',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                            color: scheme.onSecondaryContainer,
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      if (d.author.isNotEmpty)
                        Text(
                          '@${d.author}',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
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
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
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
            : () =>
                _saveOrShare(d.videoUrl, 'video', '$base.mp4', text: d.desc),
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
              onPressed: busy != null || d.cover == null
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
      Wrap(
        spacing: 10,
        children: [
          OutlinedButton.icon(
            onPressed: _busyLabel != null || d.cover == null
                ? null
                : () => _saveOrShare(d.cover, 'cover', '$base.jpg'),
            icon: const Icon(Icons.image, size: 18),
            label: const Text('保存封面'),
          ),
          if (d.musicUrl != null)
            OutlinedButton.icon(
              onPressed: _busyLabel != null
                  ? null
                  : () => _saveOrShare(d.musicUrl, 'audio', '$base.mp3'),
              icon: const Icon(Icons.music_note, size: 18),
              label: const Text('保存音频'),
            ),
        ],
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
                  Image.network(
                    d.images[i],
                    fit: BoxFit.cover,
                    headers: const {'User-Agent': appUserAgent},
                    errorBuilder: (_, __, ___) =>
                        const ColoredBox(color: Colors.black12),
                  ),
                  const Positioned(
                    right: 6,
                    bottom: 6,
                    child: CircleAvatar(
                      radius: 12,
                      backgroundColor: Colors.black54,
                      child: Icon(
                        Icons.download,
                        size: 14,
                        color: Colors.white,
                      ),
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
          title: const Text(
            '如何提取视频、图集和音频？',
            style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
          ),
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          children: [
            Text(
              '粘贴分享链接后点「解析」。也可以粘贴作品 JSON，在本机提取播放地址和文案。\n\n'
              '分享页受限时，点「内置网页提取」打开抖音网页。请自行完成页面要求的登录或验证。'
              '网页正常显示作品后，助手会读取已加载的作品信息。\n\n'
              '右上角的设置可连接自建后端、TikHub 或 Hybrid API。仅配置你信任的服务。',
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
