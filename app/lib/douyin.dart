// App 与命令行探针共用的纯 Dart 解析器。仅在用户配置后调用外部服务。
import 'dart:convert';
import 'dart:io';

const appUserAgent = 'DouyinHelper/1.1.0';

class AppConfig {
  static const defaultTikHubBase = 'https://api.tikhub.io';

  const AppConfig({
    this.customBackendUrl = '',
    this.hybridApiBase = '',
    this.tikhubApiBase = defaultTikHubBase,
    this.tikhubApiKey = '',
  });

  final String customBackendUrl;
  final String hybridApiBase;
  final String tikhubApiBase;
  final String tikhubApiKey;

  factory AppConfig.fromJson(Map<String, dynamic> data) => AppConfig(
        customBackendUrl: data['customBackendUrl'] as String? ?? '',
        hybridApiBase: data['hybridApiBase'] as String? ?? '',
        tikhubApiBase: data['tikhubApiBase'] as String? ?? defaultTikHubBase,
        tikhubApiKey: data['tikhubApiKey'] as String? ?? '',
      ).validated();

  Map<String, String> toJson() => {
        'customBackendUrl': customBackendUrl,
        'hybridApiBase': hybridApiBase,
        'tikhubApiBase': tikhubApiBase,
        'tikhubApiKey': tikhubApiKey,
      };

  AppConfig validated() {
    String base(String value, String label) {
      final text = value.trim().replaceFirst(RegExp(r'/+$'), '');
      if (text.isEmpty) return '';
      final uri = Uri.tryParse(text);
      if (uri == null ||
          !{'http', 'https'}.contains(uri.scheme) ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty ||
          uri.hasQuery ||
          uri.hasFragment ||
          RegExp(r'[\s\\]').hasMatch(text)) {
        throw ParseException('请填写有效的 $label 地址（以 http:// 或 https:// 开头）');
      }
      return text;
    }

    final tikHub = base(tikhubApiBase, 'TikHub API');
    return AppConfig(
      customBackendUrl: base(customBackendUrl, '自建后端'),
      hybridApiBase: base(hybridApiBase, 'Hybrid API'),
      tikhubApiBase: tikHub.isEmpty ? defaultTikHubBase : tikHub,
      tikhubApiKey: tikhubApiKey.trim(),
    );
  }
}

/// 解析结果
class Aweme {
  final String type; // 'video' 或 'images'
  final String awemeId;
  final String desc;
  final String author;
  final String? cover;
  final String? videoUrl;
  final String? musicUrl;
  final List<String> images;
  final String strategy;

  Aweme({
    required this.type,
    required this.awemeId,
    required this.desc,
    required this.author,
    required this.cover,
    required this.videoUrl,
    required this.musicUrl,
    required this.images,
    required this.strategy,
  });

  bool get isImages => type == 'images';
}

class ParseException implements Exception {
  final String message;
  ParseException(this.message);
  @override
  String toString() => message;
}

class DouyinApi {
  static final RegExp _urlRe = RegExp(r'''https?://[^\s，,、；;）)】\]"'》]+''');

  static const _timeout = Duration(seconds: 12);
  static const _anonymousTimeout = Duration(seconds: 5);
  static final _idPatterns = [
    RegExp(r'[?&]modal_id=(\d+)'),
    RegExp(r'/(?:video|note|slides)/(\d+)'),
    RegExp(r'[?&](?:aweme_id|item_ids)=(\d+)'),
  ];

  static HttpClient _client() => HttpClient()
    ..userAgent = appUserAgent
    ..connectionTimeout = _timeout;

  static Future<Aweme> parse(
    String input, {
    AppConfig config = const AppConfig(),
  }) async {
    if (input.trimLeft().startsWith('{')) {
      return parseFromRawJson(input, strategy: 'json');
    }

    final settings = config.validated();
    final original = _inputUri(input);
    final errors = <String>[];
    final client = _client();

    Future<Aweme?> attempt(String label, Future<Aweme> Function() run) async {
      try {
        return await run();
      } on ParseException catch (error) {
        errors.add('$label：${error.message}');
      } catch (_) {
        errors.add('$label 请求失败，请检查网络和服务设置。');
      }
      return null;
    }

    try {
      if (settings.customBackendUrl.isNotEmpty) {
        final work = await attempt('自建后端', () async {
          final body = await _request(
            client,
            Uri.parse('${settings.customBackendUrl}/api/parse'),
            post: {'url': original.toString()},
          );
          return parseFromRawJson(
            body,
            fallbackAwemeId: idFromString(original.toString()),
            strategy: 'backend',
          );
        });
        if (work != null) return work;
      }

      final resolved = await _resolve(client, original);
      final id = idFromString(resolved.toString());
      if (id != null) {
        final shared = await attempt(
          '分享页',
          () => _strategySharePage(client, id),
        );
        if (shared != null) return shared;
        if (settings.tikhubApiKey.isNotEmpty) {
          final work = await attempt(
            'TikHub',
            () => _strategyTikHub(client, settings, id),
          );
          if (work != null) return work;
        }
      } else {
        errors.add('无法从分享链接中识别作品 ID。');
      }

      if (settings.hybridApiBase.isNotEmpty) {
        final work = await attempt('Hybrid', () async {
          final uri = Uri.parse(
            '${settings.hybridApiBase}/api/hybrid/video_data',
          ).replace(queryParameters: {'url': original.toString()});
          return parseFromRawJson(
            await _request(client, uri),
            fallbackAwemeId: id,
            strategy: 'hybrid',
          );
        });
        if (work != null) return work;
      }

      if (id != null) {
        final work = await attempt(
          'iteminfo',
          () => _strategyIteminfo(client, id),
        );
        if (work != null) return work;
      }
      throw ParseException('请使用内置网页提取，或配置解析 API。\n${errors.join('\n')}');
    } finally {
      client.close(force: true);
    }
  }

  // ---------------- 仅解析官方分享链接 ----------------
  static String? extractUrl(String text) {
    final t = text.trim();
    final m = _urlRe.firstMatch(t);
    if (m != null) return m.group(0);
    if (RegExp(r'^\d{15,}$').hasMatch(t)) return t;
    return null;
  }

  static String? idFromString(String s) {
    for (final p in _idPatterns) {
      final m = p.firstMatch(s);
      if (m != null) return m.group(1);
    }
    return null;
  }

  static bool isDouyinUrl(Uri uri) {
    final host = uri.host;
    return (uri.scheme == 'https' || uri.scheme == 'http') &&
        uri.userInfo.isEmpty &&
        !uri.hasPort &&
        (host == 'douyin.com' ||
            host.endsWith('.douyin.com') ||
            host == 'iesdouyin.com' ||
            host.endsWith('.iesdouyin.com'));
  }

  static Uri _inputUri(String text) {
    final url = extractUrl(text);
    if (url != null && RegExp(r'^\d+$').hasMatch(url)) {
      return Uri.https('www.douyin.com', '/video/$url');
    }
    final uri = url == null ? null : Uri.tryParse(url);
    if (uri == null || !isDouyinUrl(uri)) {
      throw ParseException('请粘贴抖音分享链接、作品 ID 或作品 JSON。');
    }
    return uri.replace(scheme: 'https');
  }

  /// 短链解析失败时保留原链接，让用户在可见网页中正常访问。
  static Future<Uri> webViewUri(String input) async {
    if (input.trim().isEmpty) return Uri.https('www.douyin.com', '/');
    final original = _inputUri(input);
    final client = _client();
    try {
      final resolved = await _resolve(client, original);
      final id = idFromString(resolved.toString());
      if (id == null) return original;
      final isNote = RegExp(r'/(note|slides)/').hasMatch(resolved.path);
      return Uri.https('www.douyin.com', '/${isNote ? 'note' : 'video'}/$id');
    } finally {
      client.close(force: true);
    }
  }

  static Future<Uri> _resolve(HttpClient client, Uri original) async {
    if (idFromString(original.toString()) != null) return original;
    try {
      return await _followShortLink(client, original).timeout(_timeout);
    } catch (_) {
      return original;
    }
  }

  static Future<Uri> _followShortLink(HttpClient client, Uri uri) async {
    for (var i = 0; i < 6; i++) {
      final req = await client.getUrl(uri);
      req.followRedirects = false;
      final resp = await req.close();
      final location = resp.headers.value(HttpHeaders.locationHeader);
      await resp.drain<void>();
      if (!resp.isRedirect || location == null) break;
      final next = uri.resolve(location);
      if (!isDouyinUrl(next)) break;
      uri = next.replace(scheme: 'https');
      if (idFromString(uri.toString()) != null) break;
    }
    return uri;
  }

  // ---------------- 各解析策略 ----------------
  static Future<String> _request(
    HttpClient client,
    Uri uri, {
    String? token,
    Map<String, String>? post,
    Duration timeout = _timeout,
  }) {
    Future<String> read() async {
      final req = await client.openUrl(post == null ? 'GET' : 'POST', uri);
      // 不向重定向站点转发 API 密钥或请求正文。
      req.followRedirects = false;
      if (token != null) {
        req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      }
      if (post != null) {
        req.headers.contentType = ContentType.json;
        final bytes = utf8.encode(jsonEncode(post));
        req.contentLength = bytes.length;
        req.add(bytes);
      }
      final resp = await req.close();
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        await resp.drain<void>();
        throw ParseException('HTTP ${resp.statusCode}');
      }
      return resp.transform(utf8.decoder).join();
    }

    return read().timeout(timeout);
  }

  static Future<Aweme> _strategySharePage(HttpClient client, String id) async {
    for (final path in ['video', 'slides', 'note']) {
      final uri = Uri.https('www.iesdouyin.com', '/share/$path/$id/');
      final html = await _request(client, uri, timeout: _anonymousTimeout);
      if (html.contains('请尝试在抖音内观看') ||
          html.contains('抱歉出错了') ||
          (html.contains('_ROUTER_DATA') && !html.contains('videoInfoRes'))) {
        throw ParseException('抖音已限制匿名分享页直出（提示：请尝试在抖音内观看）');
      }
      final data = extractRouterData(html);
      if (data != null) {
        return parseFromRawJson(
          data,
          fallbackAwemeId: id,
          strategy: 'share_page',
        );
      }
    }
    throw ParseException('分享页未返回作品数据');
  }

  static Future<Aweme> _strategyTikHub(
    HttpClient client,
    AppConfig settings,
    String id,
  ) async {
    Future<Aweme> fetch(String path) async {
      final uri = Uri.parse(
        '${settings.tikhubApiBase}/api/v1/douyin/$path/fetch_one_video',
      ).replace(queryParameters: {'aweme_id': id});
      final body = await _request(client, uri, token: settings.tikhubApiKey);
      return parseFromRawJson(body, fallbackAwemeId: id, strategy: 'tikhub');
    }

    try {
      return await fetch('web');
    } catch (_) {
      return fetch('app/v3');
    }
  }

  static Future<Aweme> _strategyIteminfo(HttpClient client, String id) async {
    final uri = Uri.https('www.iesdouyin.com', '/web/api/v2/aweme/iteminfo/', {
      'item_ids': id,
    });
    final body = await _request(client, uri, timeout: _anonymousTimeout);
    if (body.trim().isEmpty) {
      throw ParseException('iteminfo 接口返回空响应（需前端签名验证）');
    }
    return parseFromRawJson(
      body,
      fallbackAwemeId: id,
      strategy: 'iteminfo_api',
    );
  }

  // ---------------- JSON 抽取工具 ----------------
  static String? _scanBalanced(
    String text,
    int start,
    String open,
    String close,
  ) {
    int depth = 0;
    bool inStr = false, esc = false;
    for (int i = start; i < text.length; i++) {
      final c = text[i];
      if (inStr) {
        if (esc) {
          esc = false;
        } else if (c == r'\') {
          esc = true;
        } else if (c == '"') {
          inStr = false;
        }
      } else {
        if (c == '"') {
          inStr = true;
        } else if (c == open) {
          depth++;
        } else if (c == close) {
          depth--;
          if (depth == 0) return text.substring(start, i + 1);
        }
      }
    }
    return null;
  }

  static String? _scanBalancedString(String text, int start) {
    bool esc = false;
    for (int i = start + 1; i < text.length; i++) {
      final c = text[i];
      if (esc) {
        esc = false;
      } else if (c == r'\') {
        esc = true;
      } else if (c == '"') {
        return text.substring(start, i + 1);
      }
    }
    return null;
  }

  static dynamic extractRouterData(String html) {
    final idx = html.indexOf('_ROUTER_DATA');
    if (idx == -1) return null;
    final eq = html.indexOf('=', idx);
    if (eq == -1) return null;
    int j = eq + 1;
    while (j < html.length && ' \t\r\n'.contains(html[j])) {
      j++;
    }
    if (j >= html.length) return null;
    if (html[j] == '{') {
      final raw = _scanBalanced(html, j, '{', '}');
      return raw == null ? null : jsonDecode(raw);
    }
    if (html[j] == '"') {
      final lit = _scanBalancedString(html, j);
      if (lit == null) return null;
      final inner = jsonDecode(lit); // 内层 JSON 字符串
      return jsonDecode(inner as String);
    }
    return null;
  }

  /// 分享页、API、手工粘贴和可见 WebView 都经由此处规范化。
  static Aweme parseFromRawJson(
    dynamic data, {
    String? fallbackAwemeId,
    String strategy = 'webview',
  }) {
    if (data is String) {
      try {
        data = jsonDecode(data);
      } on FormatException {
        throw ParseException('作品 JSON 格式错误，请检查内容是否完整。');
      }
    }
    final item = findItem(data, fallbackAwemeId: fallbackAwemeId);
    if (item == null) {
      throw ParseException('未找到当前作品的视频或图集数据');
    }
    final result = _extractItem(item, fallbackAwemeId ?? '', strategy);
    if (result.videoUrl == null && result.images.isEmpty) {
      throw ParseException('作品中没有可用的媒体链接');
    }
    return result;
  }

  static Map? findItem(dynamic obj, {String? fallbackAwemeId}) {
    Map? withoutId;
    for (final item in _candidates(obj)) {
      final id = item['aweme_id']?.toString() ?? '';
      if (fallbackAwemeId == null ||
          fallbackAwemeId.isEmpty ||
          id == fallbackAwemeId) {
        return item;
      }
      if (id.isEmpty) withoutId ??= item;
    }
    return withoutId;
  }

  static Iterable<Map> _candidates(dynamic obj) sync* {
    if (obj is List) {
      for (final value in obj) {
        yield* _candidates(value);
      }
    } else if (obj is Map) {
      // 优先作品详情，避免误取列表、推荐卡片或作者头像。
      const containers = [
        'aweme_detail',
        'aweme_info',
        'aweme',
        'videoInfoRes',
        'item_list',
        'aweme_list',
        '_ROUTER_DATA',
        'RENDER_DATA',
        'data',
      ];
      for (final key in containers) {
        var value = obj[key];
        if (value is String &&
            (key == '_ROUTER_DATA' || key == 'RENDER_DATA')) {
          try {
            final json = value.trimLeft();
            value = jsonDecode(
              json.startsWith('%') ? Uri.decodeComponent(json) : json,
            );
          } on FormatException {
            continue;
          }
        }
        if (value != null) yield* _candidates(value);
      }

      if (const [
        'video',
        'video_url',
        'video_data',
        'nwm_video_url',
        'nwm_video_url_HQ',
        'images',
        'image_data',
        'no_watermark_image_list',
      ].any((key) => obj[key] != null)) {
        yield obj;
        return;
      }
      for (final key in obj.keys) {
        if (!containers.contains(key)) yield* _candidates(obj[key]);
      }
    }
  }

  static String? _firstUrl(dynamic node) {
    if (node is String) {
      final uri = Uri.tryParse(node);
      if (uri != null &&
          (uri.scheme == 'https' || uri.scheme == 'http') &&
          uri.host.isNotEmpty &&
          uri.userInfo.isEmpty) {
        return node;
      }
    } else if (node is List) {
      String? first;
      for (final entry in node) {
        final url = _firstUrl(entry);
        if (url == null) continue;
        if (url.startsWith('https:')) return url;
        first ??= url;
      }
      return first;
    } else if (node is Map) {
      for (final key in const [
        'nwm_video_url_HQ',
        'nwm_video_url',
        'video_url',
        'play_addr',
        'play_addr_h264',
        'play_url',
        'url_list',
        'url',
        'uri',
        'HQ',
        'hd',
        'src',
      ]) {
        final url = _firstUrl(node[key]);
        if (url != null) return url;
      }
    }
    return null;
  }

  static Map _map(dynamic value) => value is Map ? value : const {};

  // 仅替换播放路径，不改动 CDN 查询参数。
  static String? _dewatermark(String? url) {
    if (url == null) return null;
    final pathEnd = url.indexOf(RegExp(r'[?#]'));
    final end = pathEnd < 0 ? url.length : pathEnd;
    return url.substring(0, end).replaceAll('/playwm/', '/play/') +
        url.substring(end);
  }

  static Aweme _extractItem(Map item, String awemeId, String strategy) {
    final video = _map(item['video']);
    final coverData = _map(item['cover_data']);
    final author = item['author'];
    final music = _map(item['music']);
    final images = item['no_watermark_image_list'] ??
        _map(item['image_data'])['no_watermark_image_list'] ??
        item['images'];
    final imageList = images is List
        ? images.map(_firstUrl).whereType<String>().toList()
        : <String>[];

    final cover = _firstUrl(video['origin_cover']) ??
        _firstUrl(video['cover']) ??
        _firstUrl(video['dynamic_cover']) ??
        _firstUrl(coverData['origin_cover']) ??
        _firstUrl(coverData['cover']) ??
        _firstUrl(item['cover']) ??
        (imageList.isEmpty ? null : imageList.first);

    String? videoUrl = _firstUrl(item['video']) ??
        _firstUrl(item['nwm_video_url_HQ']) ??
        _firstUrl(item['nwm_video_url']) ??
        _firstUrl(item['video_data']) ??
        _firstUrl(item['video_url']) ??
        _firstUrl(video['download_addr']);
    if (videoUrl == null) {
      final uri = _map(video['play_addr'])['uri'];
      if (uri is String && RegExp(r'^[\w-]+$').hasMatch(uri)) {
        videoUrl = Uri.https('www.iesdouyin.com', '/aweme/v1/play/', {
          'video_id': uri,
          'ratio': '1080p',
          'line': '0',
        }).toString();
      }
    }

    final id = item['aweme_id']?.toString() ?? '';
    return Aweme(
      type: imageList.isNotEmpty ? 'images' : 'video',
      awemeId: id.isEmpty ? awemeId : id,
      desc: (item['desc'] ?? item['title'] ?? '').toString().trim(),
      author: author is String
          ? author
          : (_map(author)['nickname'] ?? '').toString(),
      cover: cover,
      videoUrl: imageList.isEmpty ? _dewatermark(videoUrl) : null,
      musicUrl: _firstUrl(music['play_url']) ?? _firstUrl(item['music_url']),
      images: imageList,
      strategy: strategy,
    );
  }
}
