// 抖音解析核心（Dart 原生版，直接在手机 / Mac 上运行，不依赖任何后端）
//
// 与 backend/douyin.py 是同一套思路，只是换成了 dart:io 的 HttpClient：
//   1. 分享文案 -> 提取短链 -> 跟踪跳转拿到真实 aweme_id
//   2. 抓移动端分享页 https://www.iesdouyin.com/share/video/{id}/
//   3. 从页面里的 window._ROUTER_DATA 抠出作品 JSON
//   4. 取 video.play_addr 即无水印直链；desc 即文案；cover 即封面
//
// 抖音改版导致失效时，基本只需要改这个文件。

import 'dart:convert';
import 'dart:io';

const String mobileUA =
    'Mozilla/5.0 (iPhone; CPU iPhone OS 16_6 like Mac OS X) '
    'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.6 Mobile/15E148 Safari/604.1';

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
  static final RegExp _urlRe =
      RegExp(r'''https?://[^\s，,、；;）)】\]"'》]+''');

  static final List<RegExp> _idPatterns = [
    RegExp(r'/video/(\d+)'),
    RegExp(r'/note/(\d+)'),
    RegExp(r'/share/video/(\d+)'),
    RegExp(r'/share/slides/(\d+)'),
    RegExp(r'/share/note/(\d+)'),
    RegExp(r'[?&]modal_id=(\d+)'),
    RegExp(r'[?&]aweme_id=(\d+)'),
    RegExp(r'[?&]item_ids=(\d+)'),
  ];

  // ---------------- 对外主入口 ----------------
  static Future<Aweme> parse(String input) async {
    final client = HttpClient()
      ..userAgent = mobileUA
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      final id = await _resolveAwemeId(client, input);
      final errors = <String>[];

      for (final entry in ['share', 'iteminfo']) {
        try {
          final Aweme? r = entry == 'share'
              ? await _strategySharePage(client, id)
              : await _strategyIteminfo(client, id);
          if (r != null && (r.videoUrl != null || r.images.isNotEmpty)) {
            return r;
          }
          errors.add('$entry: 无有效直链');
        } on ParseException catch (e) {
          errors.add('$entry: ${e.message}');
        } catch (e) {
          errors.add('$entry: $e');
        }
      }
      throw ParseException('解析失败（抖音可能改版了）：\n${errors.join('\n')}');
    } finally {
      client.close(force: true);
    }
  }

  // ---------------- 链接 -> id ----------------
  static String? extractUrl(String text) {
    final t = text.trim();
    final m = _urlRe.firstMatch(t);
    if (m != null) return m.group(0);
    if (RegExp(r'^\d{15,}$').hasMatch(t)) return t;
    return null;
  }

  static String? _idFromString(String s) {
    for (final p in _idPatterns) {
      final m = p.firstMatch(s);
      if (m != null) return m.group(1);
    }
    return null;
  }

  static Future<String> _resolveAwemeId(HttpClient client, String input) async {
    final url = extractUrl(input);
    if (url == null) {
      throw ParseException('没找到链接。请粘贴抖音分享的文字或链接。');
    }
    if (RegExp(r'^\d+$').hasMatch(url)) return url;

    final direct = _idFromString(url);
    String finalUrl = url;
    try {
      finalUrl = await _resolveFinalUrl(client, url);
    } catch (_) {
      if (direct != null) return direct;
      rethrow;
    }
    final id = _idFromString(finalUrl) ?? direct;
    if (id == null) {
      throw ParseException('无法从链接中识别视频 ID。最终地址：$finalUrl');
    }
    return id;
  }

  /// 手动跟踪 301/302 跳转，拿到短链的最终地址
  static Future<String> _resolveFinalUrl(HttpClient client, String url,
      {int max = 6}) async {
    var current = url;
    for (var i = 0; i < max; i++) {
      final uri = Uri.parse(current);
      final req = await client.getUrl(uri);
      req.followRedirects = false;
      req.headers.set(HttpHeaders.userAgentHeader, mobileUA);
      final resp = await req.close();
      final code = resp.statusCode;
      if (code >= 300 && code < 400) {
        final loc = resp.headers.value(HttpHeaders.locationHeader);
        await resp.drain();
        if (loc == null) return current;
        current = uri.resolve(loc).toString();
      } else {
        await resp.drain();
        return current;
      }
    }
    return current;
  }

  static Future<String> _httpGetString(HttpClient client, String url) async {
    final req = await client.getUrl(Uri.parse(url));
    req.headers.set(HttpHeaders.userAgentHeader, mobileUA);
    req.headers.set(HttpHeaders.acceptLanguageHeader, 'zh-CN,zh;q=0.9');
    final resp = await req.close();
    final bytes = await _collectBytes(resp);
    return utf8.decode(bytes, allowMalformed: true);
  }

  static Future<List<int>> _collectBytes(HttpClientResponse resp) async {
    final out = <int>[];
    await for (final chunk in resp) {
      out.addAll(chunk);
    }
    return out;
  }

  // ---------------- 各解析策略 ----------------
  static Future<Aweme?> _strategySharePage(HttpClient client, String id) async {
    for (final path in ['share/video', 'share/slides', 'share/note']) {
      String html;
      try {
        html = await _httpGetString(
            client, 'https://www.iesdouyin.com/$path/$id/');
      } catch (_) {
        continue;
      }
      final data = extractRouterData(html);
      if (data == null) continue;
      final item = findItem(data);
      if (item != null) return _extractItem(item, id, 'share_page');
    }
    throw ParseException('分享页未返回作品数据');
  }

  static Future<Aweme?> _strategyIteminfo(HttpClient client, String id) async {
    final body = await _httpGetString(client,
        'https://www.iesdouyin.com/web/api/v2/aweme/iteminfo/?item_ids=$id');
    final data = jsonDecode(body);
    final item = findItem(data);
    if (item == null) {
      throw ParseException('iteminfo 无数据（可能已需签名）');
    }
    return _extractItem(item, id, 'iteminfo');
  }

  // ---------------- JSON 抽取工具 ----------------
  static String? _scanBalanced(String text, int start, String open, String close) {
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

  static dynamic findItem(dynamic obj) {
    if (obj is Map) {
      for (final key in ['item_list', 'aweme_list', 'aweme_detail', 'aweme']) {
        if (obj.containsKey(key)) {
          final g = findItem(obj[key]);
          if (g != null) return g;
        }
      }
      if (obj.containsKey('aweme_id') &&
          (obj.containsKey('video') ||
              obj.containsKey('images') ||
              obj.containsKey('desc'))) {
        return obj;
      }
      for (final v in obj.values) {
        final g = findItem(v);
        if (g != null) return g;
      }
    } else if (obj is List) {
      for (final v in obj) {
        final g = findItem(v);
        if (g != null) return g;
      }
    }
    return null;
  }

  static String? _firstUrl(dynamic node) {
    if (node == null) return null;
    if (node is String) return node.startsWith('http') ? node : null;
    if (node is Map) {
      final lst = (node['url_list'] as List?) ?? const [];
      final urls = lst
          .whereType<String>()
          .where((u) => u.startsWith('http'))
          .toList()
        ..sort((a, b) =>
            (a.startsWith('https') ? 0 : 1) - (b.startsWith('https') ? 0 : 1));
      if (urls.isNotEmpty) return urls.first;
      final uri = node['uri'];
      if (uri is String && uri.startsWith('http')) return uri;
    }
    return null;
  }

  static String? _dewatermark(String? url) {
    if (url == null) return null;
    return url.replaceAll('playwm', 'play').replaceAll('/playwm/', '/play/');
  }

  static Aweme _extractItem(Map item, String awemeId, String strategy) {
    final video = (item['video'] as Map?) ?? {};
    final images = (item['images'] as List?) ?? const [];
    final author = (item['author'] as Map?) ?? {};
    final music = (item['music'] as Map?) ?? {};

    final cover = _firstUrl(video['origin_cover']) ??
        _firstUrl(video['cover']) ??
        _firstUrl(video['dynamic_cover']);

    String? videoUrl = _dewatermark(_firstUrl(video['play_addr']) ??
        _firstUrl(video['play_addr_h264']) ??
        _firstUrl(video['download_addr']));
    if (videoUrl == null) {
      final pa = (video['play_addr'] as Map?) ?? {};
      final uri = pa['uri'];
      if (uri is String && uri.isNotEmpty) {
        videoUrl =
            'https://www.iesdouyin.com/aweme/v1/play/?video_id=$uri&ratio=1080p&line=0';
      }
    }

    final imageList = <String>[];
    for (final img in images) {
      final u = _firstUrl(img);
      if (u != null) imageList.add(u);
    }

    return Aweme(
      type: imageList.isNotEmpty ? 'images' : 'video',
      awemeId: (item['aweme_id'] ?? awemeId).toString(),
      desc: ((item['desc'] ?? '') as String).trim(),
      author: (author['nickname'] ?? '') as String,
      cover: cover,
      videoUrl: imageList.isNotEmpty ? null : videoUrl,
      musicUrl: _firstUrl(music['play_url']),
      images: imageList,
      strategy: strategy,
    );
  }
}
