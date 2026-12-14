(() => {
  'use strict';

  // 只保留当前页面加载的作品。预加载列表的最后一条并不一定是正在看的作品。
  const cache = window.__DOUYIN_HELPER_CACHE__ = Object.create(null);
  const order = new Set();
  function collect(data, fromPage = false, depth = 0, seen = new WeakSet()) {
    if (!data || typeof data !== 'object' || depth > 16 || seen.has(data)) return;
    seen.add(data);
    const id = String(data.aweme_id);
    const hasMedia = data.video?.play_addr || data.video?.play_addr_h264 || (Array.isArray(data.images) && data.images.length);
    if (/^\d+$/.test(id) && hasMedia) {
      if (fromPage && cache[id]) return;
      order.delete(id);
      order.add(id);
      cache[id] = data;
      if (order.size > 100) {
        const oldest = order.values().next().value;
        order.delete(oldest);
        delete cache[oldest];
      }
      return;
    }
    // 兼容 aweme_detail、item_list、aweme_list 和搜索结果中的 aweme_info。
    for (const value of Object.values(data)) collect(value, fromPage, depth + 1, seen);
  }

  function isWorkApi(url) {
    if (!url) return false;
    const { hostname, pathname } = new URL(url, location.href);
    return /(^|\.)(ies)?douyin\.com$/.test(hostname) &&
      /^\/(?:aweme\/v1\/web\/(?:aweme\/(?:detail|post|related|favorite|multi\/detail)|tab\/feed|general\/search|search\/item|feed)|web\/api\/v2\/aweme\/iteminfo)\/?$/.test(pathname);
  }

  // 不改请求、响应或 Promise，只异步读取符合路径的响应副本。
  const fetch = window.fetch;
  window.fetch = function (...args) {
    const pending = fetch.apply(this, args);
    pending.then(async response => {
      if (response.ok && isWorkApi(response.url || args[0]?.url || args[0])) {
        collect(await response.clone().json());
      }
    }).catch(() => {}); // 页面自行处理网络错误、空响应和非 JSON 响应
    return pending;
  };

  const send = XMLHttpRequest.prototype.send;
  function onLoad() {
    try {
      if (!isWorkApi(this.responseURL)) return;
      if (this.responseType === 'json') collect(this.response);
      else if (!this.responseType || this.responseType === 'text') collect(JSON.parse(this.responseText));
    } catch { /* 空响应或非 JSON */ }
  }
  XMLHttpRequest.prototype.send = function (...args) {
    this.addEventListener('load', onLoad, { once: true });
    return send.apply(this, args);
  };

  function readPageData() {
    for (const source of [window._ROUTER_DATA, window.RENDER_DATA, document.getElementById('RENDER_DATA')?.textContent]) {
      if (!source) continue;
      try {
        let data = source;
        if (typeof data === 'string') {
          if (data.trimStart().startsWith('%')) data = decodeURIComponent(data);
          data = JSON.parse(data);
        }
        collect(data, true);
      } catch { /* 页面没有可读的作品数据 */ }
    }
  }

  function idOf(url) {
    const query = url.searchParams;
    const id = query.get('modal_id') || query.get('aweme_id') || query.get('item_ids');
    return /^\d+$/.test(id) ? id : url.pathname.match(/\/(?:video|note|slides)\/(\d+)/)?.[1];
  }

  function cardId(card) {
    if (card === document) return;
    const id = card.dataset?.awemeId || card.dataset?.itemId;
    if (/^\d+$/.test(id)) return id;
    const link = card.querySelector('a[href*="/video/"], a[href*="/note/"]');
    if (link) return idOf(new URL(link.href));
  }

  function mostVisible(nodes) {
    let best;
    let score = 0;
    for (const node of nodes) {
      if (node.checkVisibility?.({ checkOpacity: true, checkVisibilityCSS: true }) === false) continue;
      const { top, left, right, bottom } = node.getBoundingClientRect();
      const width = Math.min(right, innerWidth) - Math.max(left, 0);
      const height = Math.min(bottom, innerHeight) - Math.max(top, 0);
      if (width <= 0 || height <= 0) continue;
      const playing = node.paused === false && !node.ended;
      const area = width * height + (playing ? innerWidth * innerHeight : 0);
      if (area > score) {
        score = area;
        best = node;
      }
    }
    return best;
  }

  // 以播放器选择的源为准，避免缓存中较早的作品抢先匹配旧封面或备用源。
  function bySource(sources, mediaOf) {
    for (const url of sources) {
      for (const id of order) {
        const media = mediaOf(cache[id]);
        if (media.some(node => node === url || (Array.isArray(node?.url_list) && node.url_list.includes(url)))) {
          return cache[id];
        }
      }
    }
  }

  const gallerySelector = '[data-e2e="note-detail"], [data-e2e="image-list"], .swiper, [class*="swiper-wrapper"], [class*="gallery"], [class*="imageList"]';
  const pictureSelector = ':is(' + gallerySelector + ', [class*="swiper-slide"]) img';
  function currentWork() {
    const url = new URL(location.href);
    const target = idOf(url);
    if (!target || !cache[target]) readPageData();
    if (target && cache[target]) return cache[target];

    // 每次打开弹窗都重新检查 SPA 路由和可见播放器，跳过预加载的相邻作品。
    const scope = target
      ? '[data-aweme-id="' + target + '"], [data-item-id="' + target + '"]'
      : '[data-e2e="feed-active-video"]';
    const root = mostVisible(document.querySelectorAll(scope)) || document;
    const activeId = cardId(root);
    if (activeId && cache[activeId] && !target) return cache[activeId];
    const video = root.matches?.('video') ? root : mostVisible(root.querySelectorAll('video'));
    const pictures = [...root.querySelectorAll(pictureSelector)].filter(img =>
      !img.closest('[class*="avatar"], [data-e2e*="avatar"], aside') && (!img.naturalWidth || img.naturalWidth > 128)
    );
    const picture = mostVisible(pictures);
    const note = /\/(?:note|slides)\//.test(url.pathname);
    const videoPage = /\/video\/\d+/.test(url.pathname);
    const modalNote = url.searchParams.has('modal_id') && picture?.closest('[data-e2e="note-detail"]');
    const gallery = picture && (note || modalNote || (!video && !videoPage));
    const media = gallery ? picture : video;
    if (!media || (note && !picture)) return null;

    const card = media.closest('[data-aweme-id], [data-item-id], [data-e2e="feed-active-video"], [data-e2e="video-detail"], [data-e2e="note-detail"], article') || root;
    const domId = card === root ? activeId : cardId(card);
    if (target && domId && target !== domId) return null;
    if (domId && cache[domId]) return cache[domId];

    const src = node => node.currentSrc || node.src;
    const sources = gallery ? [] : [video.currentSrc, video.src, ...Array.from(video.querySelectorAll('source'), src)]
      .filter(url => /^https?:\/\//i.test(url));
    let found;
    if (gallery) {
      found = bySource([src(picture)], item => Array.isArray(item.images) ? item.images : []);
    } else if (sources.length) {
      found = bySource(sources, item => [item.video?.play_addr, item.video?.play_addr_h264]);
    } else if (video.poster) {
      // 只有 blob: 等无法直接下载的源时，才尝试用封面匹配作品。
      found = bySource([video.poster], item => [item.video?.cover, item.video?.origin_cover]);
    }
    if (found) {
      if ((target || domId) && (target || domId) !== String(found.aweme_id)) return null;
      return found;
    }

    const item = {
      aweme_id: target || domId || '',
      desc: card.querySelector('[data-e2e="video-desc"], [data-e2e="feed-video-desc"], [data-e2e="browse-video-desc"]')?.textContent || document.title,
      author: { nickname: card.querySelector('[data-e2e="video-author-name"], [data-e2e="feed-video-author"], [data-e2e="browse-user-name"]')?.textContent },
    };
    if (gallery) {
      const container = picture.closest(gallerySelector);
      item.images = pictures.filter(img => img === picture || container?.contains(img)).map(src);
    } else {
      item.video = { play_addr: { url_list: sources }, cover: video.poster };
    }
    return item;
  }

  // 同步应答隔离世界的读请求，没有来自页面的推送、下载或其他特权操作。
  window.addEventListener('douyin-helper:read', () => {
    try {
      const detail = JSON.stringify(currentWork());
      window.dispatchEvent(new CustomEvent('douyin-helper:result', { detail }));
    } catch { /* 页面正在切换，等待用户重新读取 */ }
  });
})();
