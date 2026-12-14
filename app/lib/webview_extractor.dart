import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'douyin.dart';

// WebView messages come from page scripts. Only pass media on the download
// proxy's trusted hosts to the preview and native save actions.
final _mediaHost = RegExp(
  r'(^|\.)(douyin|iesdouyin|douyinvod|douyinpic|douyinstatic|byteimg|ibyteimg|'
  r'pstatp|snssdk|amemv|zjcdn|toutiaovod|bytegecko|bdxiguaimg|bdxiguavod|'
  r'bytedance|bytednsdoc|365yg|ixigua|zijieapi)\.com$|(^|\.)bytecdn\.cn$',
);

bool _trusted(String? url) {
  final uri = Uri.tryParse(url ?? '');
  return uri != null &&
      (uri.scheme == 'https' || uri.scheme == 'http') &&
      uri.userInfo.isEmpty &&
      !uri.hasPort &&
      _mediaHost.hasMatch(uri.host);
}

Aweme? _trustedWork(Aweme item) {
  final images = item.images.where(_trusted).toList();
  if (item.isImages ? images.isEmpty : !_trusted(item.videoUrl)) return null;
  return Aweme(
    type: item.type,
    awemeId: item.awemeId,
    desc: item.desc,
    author: item.author,
    cover: _trusted(item.cover) ? item.cover : null,
    videoUrl: item.isImages ? null : item.videoUrl,
    musicUrl: _trusted(item.musicUrl) ? item.musicUrl : null,
    images: images,
    strategy: item.strategy,
  );
}

class WebViewExtractPage extends StatefulWidget {
  const WebViewExtractPage({super.key, required this.uri});

  final Uri uri;

  @override
  State<WebViewExtractPage> createState() => _WebViewExtractPageState();
}

class _WebViewExtractPageState extends State<WebViewExtractPage> {
  final _controller = WebViewController();
  late final _target = DouyinApi.idFromString(widget.uri.toString());
  late Uri _uri = widget.uri;
  String _status = '正在打开抖音网页…';
  bool _finished = false;
  bool _loadingDocument = false;

  bool _official(Uri? uri) =>
      uri != null && uri.scheme == 'https' && DouyinApi.isDouyinUrl(uri);

  void _setStatus(String status) {
    if (mounted && !_finished) setState(() => _status = status);
  }

  @override
  void initState() {
    super.initState();
    _open();
  }

  Future<void> _open() async {
    try {
      await _controller.setJavaScriptMode(JavaScriptMode.unrestricted);
      await _controller.addJavaScriptChannel(
        'DouyinWork',
        onMessageReceived: (message) => _onWork(message.message),
      );
      await _controller.setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (request) {
            if (request.isMainFrame && !_official(Uri.tryParse(request.url))) {
              _setStatus('仅支持在此打开抖音官网');
              return NavigationDecision.prevent;
            }
            return NavigationDecision.navigate;
          },
          onUrlChange: (change) {
            final uri = Uri.tryParse(change.url ?? '');
            if (mounted && uri != null && _official(uri)) {
              setState(() => _uri = uri);
            }
          },
          onPageStarted: (_) {
            _loadingDocument = true;
            _setStatus('网页加载中…');
            _observe();
          },
          onProgress: (percent) {
            if (_loadingDocument && percent >= 20 && percent < 100) {
              _loadingDocument = false;
              _observe();
            }
          },
          onPageFinished: (_) {
            _loadingDocument = false;
            _setStatus('等待作品加载，可点右上角提取');
            _observe();
          },
          onWebResourceError: (error) {
            if (error.isForMainFrame == true) _setStatus('网页未能载入，请刷新重试');
          },
        ),
      );
      if (mounted && _official(widget.uri)) {
        await _controller.loadRequest(widget.uri);
      }
    } catch (_) {
      _setStatus('无法打开抖音网页，请返回后重试');
    }
  }

  Future<void> _observe({bool manual = false}) async {
    if (!mounted || _finished) return;
    try {
      // The start callback may fire before the new document is ready.
      // Installing again on finish also picks up server-rendered data.
      final script = '($_observer)($manual, ${jsonEncode(_target)});';
      if (manual) {
        // Only a native button tap can select a different work. Page channel
        // messages always go through automatic extraction's ID checks.
        _setStatus('若未提取到作品，请打开详情或播放后重试');
        final result = await _controller.runJavaScriptReturningResult(script);
        if (result is String) await _onWork(result, manual: true);
      } else {
        await _controller.runJavaScript(script);
      }
    } catch (_) {
      if (manual) _setStatus('网页尚未准备好，请稍后重试');
    }
  }

  Future<void> _onWork(String message, {bool manual = false}) async {
    if (!mounted || _finished || message.length > 2000000) return;
    try {
      // Android can wrap JavaScript string results in another JSON string.
      var payload = jsonDecode(message);
      if (manual && payload is String) payload = jsonDecode(payload);
      if (payload is! Map || payload['item'] is! Map) return;
      final current = Uri.tryParse(await _controller.currentUrl() ?? '');
      if (!_official(current) || !mounted || _finished) return;
      if (Uri.tryParse(payload['url'] as String) != current) return;
      final active = DouyinApi.idFromString(current.toString());
      // Ignore recommendations, preload responses, and callbacks from old pages.
      if (!manual && _target != null && active != null && active != _target) {
        return;
      }
      final expected = manual ? active : active ?? _target;
      if (!manual && expected == null) return;
      final raw = payload['item'] as Map;
      if (expected != null && raw['aweme_id']?.toString() != expected) return;
      final item = _trustedWork(
        DouyinApi.parseFromRawJson(raw, fallbackAwemeId: expected),
      );
      if (item == null || (expected != null && item.awemeId != expected)) {
        return;
      }
      if (ModalRoute.of(context)?.isCurrent != true) return;
      _finished = true;
      Navigator.pop(context, item);
    } catch (_) {
      // Partial metadata is common during loading. Keep observing the page.
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('网页提取无水印作品', style: TextStyle(fontSize: 16)),
        titleSpacing: 0,
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: _controller.reload,
            icon: const Icon(Icons.refresh),
          ),
          TextButton(
            onPressed: () => _observe(manual: true),
            child: const Text('提取当前作品'),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ColoredBox(
              color: scheme.secondaryContainer,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 8,
                ),
                child: Text(
                  '如页面提示登录或验证，请在下方页面正常完成后自动提取（或点击右上角提取）',
                  style: TextStyle(color: scheme.onSecondaryContainer),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              child: Text(
                '$_status\n${_uri.host}${_uri.path}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
            ),
            Expanded(child: WebViewWidget(controller: _controller)),
          ],
        ),
      ),
    );
  }
}

// Only inspect normal work responses in the visible top-level page. Send the
// matching work to Dart, never the entire page state, headers or cookies.
const _observer = r'''
function(manual, target) {
  const official = host => /(^|\.)(iesdouyin|douyin)\.com$/i.test(host);
  if (window !== top || !official(location.hostname) || location.protocol !== 'https:') return;
  if (window.__douyinHelperRead) return window.__douyinHelperRead(manual);

  const cache = new Map();
  let published;
  function activeId() {
    const params = new URLSearchParams(location.search);
    const match = location.pathname.match(/\/(?:video|note|slides)\/(\d+)/);
    return [params.get('modal_id'), match && match[1], params.get('aweme_id'),
            params.get('item_ids')].find(id => /^\d+$/.test(id));
  }

  function publish() {
    const id = activeId() || target;
    if (!id || (target && target !== id) || !cache.has(id)) return;
    const item = cache.get(id);
    if (published === item) return;
    window.DouyinWork.postMessage(JSON.stringify({url: location.href, item}));
    published = item;
  }

  function collect(data, fromPage = false) {
    if (typeof data === 'string') {
      try { data = JSON.parse(data); }
      catch (_) { data = JSON.parse(decodeURIComponent(data)); }
    }
    const seen = new Set();
    function visit(node, depth = 0) {
      if (!node || typeof node !== 'object' || seen.has(node) || depth > 16) return;
      seen.add(node);
      const id = String(node.aweme_id);
      const {video, images} = node;
      if (/^\d+$/.test(id) && ((video && (video.play_addr || video.play_addr_h264)) ||
                               (Array.isArray(images) && images.length))) {
        if (fromPage && cache.has(id)) return;
        const {desc, author, music, cover} = node;
        cache.delete(id);
        cache.set(id, {aweme_id: id, desc, video, images, music, cover,
          author: typeof author === 'string' ? author : author && author.nickname});
        if (cache.size > 20) cache.delete(cache.keys().next().value);
        return;
      }
      for (const value of Object.values(node)) visit(value, depth + 1);
    }
    visit(data);
  }

  function inspect(data) {
    collect(data);
    publish();
  }

  function isWorkResponse(url) {
    if (!url) return false;
    const {hostname, pathname} = new URL(url, location.href);
    return official(hostname) &&
      /^\/(aweme\/v1\/web\/aweme\/detail|web\/api\/v2\/aweme\/iteminfo)\/?$/.test(pathname);
  }

  const originalFetch = window.fetch;
  if (originalFetch) {
    window.fetch = function(...args) {
      const request = originalFetch.apply(this, args);
      request.then(response => {
        if (isWorkResponse(response.url)) return response.clone().json().then(inspect);
      }).catch(() => {});
      return request;
    };
  }
  const originalSend = XMLHttpRequest.prototype.send;
  XMLHttpRequest.prototype.send = function(...args) {
    this.addEventListener('load', () => {
      try {
        if (isWorkResponse(this.responseURL)) {
          inspect(this.responseType === 'json' ? this.response : this.responseText);
        }
      } catch (_) {}
    }, {once: true});
    return originalSend.apply(this, args);
  };

  // A manual retry prefers the exact cached ID even if the player uses blob:.
  function readVisibleMedia(id) {
    const keyed = '[data-aweme-id], [data-item-id]';
    const active = '[data-e2e="feed-active-video"], [data-e2e="video-detail"], [data-e2e="note-detail"]';
    function cardId(node) {
      const card = node.closest(keyed);
      return card && (card.dataset.awemeId || card.dataset.itemId);
    }
    function shown(node) {
      if (node.checkVisibility) return node.checkVisibility({checkOpacity:true, checkVisibilityCSS:true});
      const style = getComputedStyle(node);
      return style.visibility !== 'hidden' && style.display !== 'none' && style.opacity !== '0';
    }
    function score(node) {
      if (!shown(node)) return 0;
      const box = node.getBoundingClientRect();
      const area = Math.max(0, Math.min(innerWidth, box.right) - Math.max(0, box.left)) *
                   Math.max(0, Math.min(innerHeight, box.bottom) - Math.max(0, box.top));
      return area && node.paused === false ? area + innerWidth * innerHeight : area;
    }
    function best(nodes) {
      return nodes.filter(score).sort((a, b) => score(b) - score(a))[0];
    }
    const cards = Array.from(document.querySelectorAll(keyed + ', ' + active));
    const matching = cards.filter(node => !id || !cardId(node) || cardId(node) === id);
    const root = (id && best(matching.filter(node => cardId(node) === id))) ||
                 best(matching.filter(node => node.matches(active))) ||
                 (!id && best(matching)) || document;
    if (root === document && cards.length) return;
    const aweme_id = id || (root !== document && cardId(root)) || '';
    if (cache.has(aweme_id)) return cache.get(aweme_id);
    const belongs = node => !aweme_id || !cardId(node) || cardId(node) === aweme_id;
    const http = url => /^https?:\/\//i.test(url);
    const desc = document.title;
    const note = /\/(note|slides)\//.test(location.pathname) ||
                 (root !== document && root.matches('[data-e2e="note-detail"]'));
    const gallery = '[data-e2e="photo-detail"], [data-e2e="image-list"], [class*="swiper-wrapper"], [class*="gallery"], [data-e2e="note-detail"]';
    const pictures = Array.from(root.querySelectorAll(
      '[class*="swiper-slide"] img, [data-e2e="photo-detail"] img, [data-e2e="image-list"] img, [data-e2e="note-image"] img'
    )).filter(img => belongs(img) && shown(img) && !img.closest('aside, [class*="avatar"]'));
    const picture = best(pictures);
    const videos = (root !== document && root.matches('video') ? [root] :
                   Array.from(root.querySelectorAll('video'))).filter(v => belongs(v) && !v.closest('aside'));
    const video = best(videos);
    if (picture && (note || (!video && !/\/video\//.test(location.pathname)))) {
      const group = picture.closest(gallery);
      const slides = pictures.filter(img => img === picture || (group && img.closest(gallery) === group));
      const images = [...new Set(slides.map(img => img.currentSrc || img.src).filter(http))];
      if (images.length) return {aweme_id, desc, images, cover: images[0]};
    }
    if (note || !video) return;
    const src = [video.currentSrc, video.src, ...Array.from(video.querySelectorAll('source'), s => s.src)].find(http);
    if (src) return {aweme_id, desc, video_url: src, cover: video.poster};
  }

  window.__douyinHelperRead = manual => {
    const id = activeId();
    if (manual && cache.has(id)) return JSON.stringify({url: location.href, item: cache.get(id)});
    const render = document.getElementById('RENDER_DATA');
    for (const data of [window._ROUTER_DATA, window.RENDER_DATA, render && render.textContent]) {
      if (data) {
        try { collect(data, true); } catch (_) {}
      }
    }
    if (manual) {
      const item = cache.get(id) || readVisibleMedia(id);
      return JSON.stringify({url: location.href, item});
    }
    publish();
  };
  return window.__douyinHelperRead(manual);
}
''';
