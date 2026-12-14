import 'dart:convert';
import 'dart:io';

import 'package:douyin_helper/douyin.dart';
import 'package:flutter_test/flutter_test.dart';

const _id = '7324602766213598501';
const _workUrl = 'https://www.douyin.com/video/$_id';
const _video = 'https://v.douyinvod.com/play/original/?p=/playwm/';
const _item = {
  'aweme_id': _id,
  'author': {'nickname': '作者'},
  'desc': ' 文案 ',
  'video': {
    'play_addr': {
      'url_list': [
        'http://v.douyinvod.com/playwm/original/',
        'https://v.douyinvod.com/playwm/original/?p=/playwm/',
      ],
    },
    'origin_cover': {
      'url_list': ['https://p.douyinpic.com/cover.jpg'],
    },
  },
  'music': {
    'play_url': {'uri': 'https://sf.douyinstatic.com/song.mp3'},
  },
};

void main() {
  test('设置保存为 JSON，移除尾斜线并限制服务地址协议', () {
    const config = AppConfig(
      customBackendUrl: ' http://192.168.1.2:8000/ ',
      hybridApiBase: 'https://hybrid.example/path/',
      tikhubApiBase: '',
      tikhubApiKey: 'test',
    );
    final saved = AppConfig.fromJson(jsonDecode(jsonEncode(config)));
    expect(saved.customBackendUrl, 'http://192.168.1.2:8000');
    expect(saved.hybridApiBase, 'https://hybrid.example/path');
    expect(saved.tikhubApiBase, 'https://api.tikhub.io');
    expect(saved.tikhubApiKey, 'test');
    expect(
      () => const AppConfig(customBackendUrl: 'file:///tmp').validated(),
      throwsA(isA<ParseException>()),
    );
  });

  test('内置网页定位作品并拒绝伪装域名', () async {
    expect((await DouyinApi.webViewUri(_id)).toString(), _workUrl);
    expect(
      (await DouyinApi.webViewUri(
        'https://www.iesdouyin.com/share/slides/$_id/',
      ))
          .path,
      '/note/$_id',
    );
    expect(DouyinApi.idFromString('$_workUrl?modal_id=99'), '99');
    await expectLater(
      DouyinApi.webViewUri('https://douyin.com.example/video/$_id'),
      throwsA(isA<ParseException>()),
    );
  });

  test('粘贴原始 JSON 在本地解析，优先 HTTPS，仅替换播放路径', () async {
    final work = await DouyinApi.parse(
      '  ${jsonEncode({'aweme_detail': _item})}',
      config: const AppConfig(customBackendUrl: 'invalid'),
    );
    expect(work.strategy, 'json');
    expect(work.awemeId, _id);
    expect(work.videoUrl, _video);
    expect(work.cover, 'https://p.douyinpic.com/cover.jpg');
    expect(work.musicUrl, 'https://sf.douyinstatic.com/song.mp3');
    expect(work.author, '作者');
    expect(work.desc, '文案');
    await expectLater(DouyinApi.parse('{bad'), throwsA(isA<ParseException>()));
  });

  test('WebView 在多作品列表中匹配目标 ID，避免误取推荐作品', () {
    final feed = {
      'item_list': [
        {'aweme_id': '99', 'video_url': 'https://v.douyinvod.com/wrong'},
        _item,
      ],
    };
    final result = DouyinApi.parseFromRawJson({
      'RENDER_DATA': Uri.encodeComponent(jsonEncode(feed)),
    }, fallbackAwemeId: _id);
    expect(result.strategy, 'webview');
    expect(result.videoUrl, _video);
    expect(
      () => DouyinApi.parseFromRawJson(feed, fallbackAwemeId: '123'),
      throwsA(isA<ParseException>()),
    );
    expect(
      () => DouyinApi.parseFromRawJson({
        'video_url': 'blob:https://douyin.com/a',
      }),
      throwsA(isA<ParseException>()),
    );
  });

  test('Hybrid 视频、图集与已规范化的元数据', () {
    final video = DouyinApi.parseFromRawJson({
      'data': {
        'video_data': {
          'nwm_video_url_HQ': [
            {'url': _video},
          ],
        },
      },
    }, fallbackAwemeId: _id);
    expect(video.videoUrl, _video);
    expect(video.awemeId, _id);

    final images = DouyinApi.parseFromRawJson({
      'author': '作者',
      'video_url': _video,
      'images': [
        {
          'url_list': ['https://p.douyinpic.com/1.jpg'],
        },
        'https://p.douyinpic.com/2.jpg',
      ],
    });
    expect(images.isImages, isTrue);
    expect(images.images, hasLength(2));
    expect(images.cover, images.images.first);
    expect(images.videoUrl, isNull);
    expect(images.author, '作者');
  });

  test('自建后端返回作品后不再调用其他服务', () async {
    final work = await _parseOffline(
      const AppConfig(customBackendUrl: 'http://backend.example'),
      (request) async {
        expect(request.uri.path, '/api/parse');
        await request.drain<void>();
        return jsonEncode(
            {'success': true, 'author': '作者', 'video_url': _video});
      },
    );
    expect(work.strategy, 'backend');
    expect(work.awemeId, _id);
    expect(work.author, '作者');
    expect(work.videoUrl, _video);
  });

  test('分享页包含有效作品时直接取用', () async {
    final work = await _parseOffline(const AppConfig(), (request) async {
      expect(request.uri.path, '/share/video/$_id/');
      final data = jsonEncode({
        'videoInfoRes': {
          'item_list': [_item]
        }
      });
      return '<script>window._ROUTER_DATA = ${jsonEncode(data)};</script>';
    });
    expect(work.strategy, 'share_page');
    expect(work.videoUrl, _video);
  });

  test('后端失败后依次尝试分享页、TikHub Web 及 App，密钥仅用于 TikHub', () async {
    final paths = <String>[];
    const config = AppConfig(
      customBackendUrl: 'http://backend.example',
      tikhubApiKey: 'test',
      hybridApiBase: 'https://hybrid.example',
    );
    final work = await _parseOffline(config, (request) async {
      final path = request.uri.path;
      paths.add(path);
      final isTikHub = path.startsWith('/api/v1/douyin/');
      expect(
        request.headers.value(HttpHeaders.authorizationHeader),
        isTikHub ? 'Bearer test' : null,
      );
      if (isTikHub) expect(request.uri.queryParameters['aweme_id'], _id);
      if (path == '/api/parse') {
        expect(request.method, 'POST');
        final text = await utf8.decoder.bind(request).join();
        expect(jsonDecode(text), {'url': _workUrl});
        return '{"success":false}';
      }
      if (path.startsWith('/share/')) return '抱歉出错了 请尝试在抖音内观看';
      if (path.contains('/web/')) return '{"data":null}';
      return jsonEncode({
        'data': {'aweme_detail': _item},
      });
    });
    expect(paths, [
      '/api/parse',
      '/share/video/$_id/',
      '/api/v1/douyin/web/fetch_one_video',
      '/api/v1/douyin/app/v3/fetch_one_video',
    ]);
    expect(work.strategy, 'tikhub');
    expect(work.videoUrl, _video);
  });

  test('分享页受限后 Hybrid 收到正确的作品网址', () async {
    final work = await _parseOffline(
      const AppConfig(hybridApiBase: 'https://hybrid.example'),
      (request) async {
        if (request.uri.path.startsWith('/share/')) {
          return 'window._ROUTER_DATA = {"loaderData":{}};';
        }
        expect(request.uri.path, '/api/hybrid/video_data');
        expect(request.uri.queryParameters['url'], _workUrl);
        return jsonEncode({
          'data': {
            'video_url': [_video],
          },
        });
      },
    );
    expect(work.strategy, 'hybrid');
    expect(work.videoUrl, _video);
  });

  test('分享页受限且 iteminfo 为空时提供可操作的错误提示', () async {
    await expectLater(
      _parseOffline(const AppConfig(), (request) async {
        return request.uri.path.startsWith('/share/') ? '抱歉出错了' : '';
      }),
      throwsA(
        isA<ParseException>().having(
          (error) => error.message,
          '提示',
          allOf(contains('内置网页'), contains('限制匿名分享页'), contains('空响应')),
        ),
      ),
    );
  });
}

// 将所有请求定向至临时本地服务器，测试真实的请求头、POST 字节和回退顺序。
Future<Aweme> _parseOffline(
  AppConfig config,
  Future<String> Function(HttpRequest) reply,
) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final client = _LocalClient(server.port);
  server.listen((request) async {
    try {
      request.response.add(utf8.encode(await reply(request)));
    } finally {
      await request.response.close();
    }
  });
  try {
    return await HttpOverrides.runZoned(
      () => DouyinApi.parse(_workUrl, config: config),
      createHttpClient: (_) => client,
    );
  } finally {
    await server.close(force: true);
  }
}

class _LocalClient implements HttpClient {
  _LocalClient(this.port);
  final int port;
  final _client = HttpClient()..findProxy = (_) => 'DIRECT';

  @override
  String? userAgent;

  @override
  Duration? connectionTimeout;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    final local = url.replace(scheme: 'http', host: '127.0.0.1', port: port);
    return _client.openUrl(method, local);
  }

  @override
  void close({bool force = false}) => _client.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
