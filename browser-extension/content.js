(() => {
  'use strict';

  // 页面脚本可写入 MAIN 世界。隔离世界只允许已知媒体域名和必要字段进入弹窗。
  const mediaHost = /(^|\.)(douyin|iesdouyin|douyinvod|douyinpic|douyinstatic|byteimg|ibyteimg|pstatp|snssdk|amemv|zjcdn|toutiaovod|bytegecko|bdxiguaimg|bdxiguavod|bytedance|bytednsdoc|365yg|ixigua|zijieapi)\.com$|(^|\.)bytecdn\.cn$/;
  function mediaUrl(value) {
    if (Array.isArray(value)) {
      for (const candidate of value) {
        const url = mediaUrl(candidate);
        if (url) return url;
      }
      return null;
    }
    if (value && typeof value === 'object') return mediaUrl([value.url_list, value.url, value.uri]);
    if (typeof value !== 'string') return null;
    try {
      const url = new URL(value);
      if (/^https?:$/.test(url.protocol) && !url.username && !url.password && !url.port && mediaHost.test(url.hostname)) {
        return url.href;
      }
    } catch { /* 相对路径或视频 ID */ }
    return null;
  }

  function normalize(data) {
    if (!data) return null;
    const video = data.video || {};
    const images = Array.isArray(data.images) ? [...new Set(data.images.map(mediaUrl).filter(Boolean))] : [];
    let url = mediaUrl([video.play_addr, video.play_addr_h264]);
    const uri = video.play_addr?.uri;
    if (!url && typeof uri === 'string' && /^[\w-]+$/.test(uri)) {
      url = 'https://www.iesdouyin.com/aweme/v1/play/?video_id=' + uri + '&ratio=1080p&line=0';
    }
    if (!url && !images.length) return null;
    const text = value => typeof value === 'string' ? value.trim() : '';
    return {
      type: images.length ? 'images' : 'video',
      aweme_id: /^\d+$/.test(data.aweme_id) ? String(data.aweme_id) : '',
      author: text(data.author?.nickname),
      desc: text(data.desc),
      video_url: images.length ? null : url.replace(/\/playwm(?=\/|[?#]|$)/, '/play'),
      images,
      cover: mediaUrl([video.origin_cover, video.cover, video.dynamic_cover, images[0]]),
      music_url: mediaUrl(data.music?.play_url),
      create_time: Number.isFinite(data.create_time) ? data.create_time : null,
    };
  }

  chrome.runtime.onMessage.addListener((message, sender, respond) => {
    if (sender.id !== chrome.runtime.id || message?.type !== 'readWork') return;
    let item = null;
    function receive(event) {
      try {
        item = normalize(JSON.parse(event.detail));
      } catch { /* 忽略格式异常的页面数据 */ }
    }
    window.addEventListener('douyin-helper:result', receive, { once: true });
    window.dispatchEvent(new Event('douyin-helper:read'));
    window.removeEventListener('douyin-helper:result', receive);
    respond({ item });
  });
})();
