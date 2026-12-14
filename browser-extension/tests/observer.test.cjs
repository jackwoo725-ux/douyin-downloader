// node --test browser-extension/tests/observer.test.cjs (Node 22+)
// Two isolated JS environments share DOM events; no browser, network or dependencies.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const vm = require('node:vm');

const site = 'https://www.douyin.com';
const video = 'https://www.iesdouyin.com/aweme/v1/playwm/?video_id=1';
const image = 'https://pic.douyinpic.com/a.jpg';
const work = {
  aweme_id: '1234567890123456789',
  author: { nickname: '小王', uid: 123 },
  video: { play_addr: { url_list: [video] }, origin_cover: { url_list: [image] } },
};

function page() {
  const window = new EventTarget();
  const location = { href: site };
  const document = { querySelectorAll: () => [], querySelector: () => null, getElementById: () => null };
  class XMLHttpRequest extends EventTarget {
    send() { this.dispatchEvent(new Event('load')); }
  }
  const shared = { window, URL, Event, CustomEvent };
  let receive;
  const chrome = { runtime: { id: 'local', onMessage: { addListener: fn => { receive = fn; } } } };
  const script = name => readFileSync(join(__dirname, '..', name), 'utf8');
  window.fetch = (_, response) => Promise.resolve(response);
  vm.runInNewContext(script('inject.js'), { ...shared, location, document, XMLHttpRequest, innerWidth: 800, innerHeight: 600 });
  vm.runInNewContext(script('content.js'), { ...shared, chrome });
  function read(path = '/') {
    location.href = site + path;
    let response;
    receive({ type: 'readWork' }, { id: 'local' }, result => { response = result.item; });
    return response;
  }
  return { read, window, document, XMLHttpRequest };
}

test('fetch keeps the original response and selects the URL work across SPA routes', async () => {
  const { window, read } = page();
  const gallery = { aweme_id: '42', images: [{ url_list: [image] }] };
  const data = { data: [{ aweme_info: work }, { aweme_info: gallery }] };
  const original = Response.json(data);
  const result = await window.fetch('/aweme/v1/web/general/search/?q=test', original);
  assert.equal(result, original);
  assert.deepEqual(await result.json(), data);
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(window.__DOUYIN_HELPER_CACHE__[work.aweme_id].author.nickname, '小王');
  const item = read('/video/' + work.aweme_id);
  assert.equal(item.author, '小王');
  assert.equal(item.video_url, video.replace('playwm', 'play'));
  assert.equal(read('/video/' + work.aweme_id + '?modal_id=42').images[0], image);
  assert.equal(read('/note/42').type, 'images');
  assert.equal(read('/note/99'), null);
  assert.equal(read('/'), null);
});

test('XHR admits matching work endpoints only and matches a visible blob player by poster', () => {
  const { XMLHttpRequest, document, read } = page();
  const xhr = new XMLHttpRequest();
  xhr.responseType = 'json';
  xhr.response = { aweme_detail: work };
  xhr.responseURL = site + '/unrelated';
  xhr.send();
  assert.equal(read('/video/' + work.aweme_id), null);
  xhr.responseURL = site + '/aweme/v1/web/aweme/detail/';
  xhr.send();
  const player = {
    currentSrc: 'blob:https://www.douyin.com/123',
    paused: false, poster: image,
    closest: () => null, querySelectorAll: () => [],
    getBoundingClientRect: () => ({ left: 0, top: 0, right: 300, bottom: 300 }),
  };
  document.querySelectorAll = selector => selector === 'video' ? [player] : [];
  assert.equal(read().aweme_id, work.aweme_id);
  assert.equal(read('/video/123'), null);
  player.poster = '';
  assert.equal(read(), null);
  player.currentSrc = 'https://v.douyinvod.com/dom.mp4';
  assert.equal(read().video_url, player.currentSrc);
  player.currentSrc = 'https://fakedouyinvod.com/media.mp4';
  assert.equal(read(), null);
});

test('feed prefers the current video or its source over a previous poster', () => {
  const { window, document, read } = page();
  const playing = 'https://v.douyinvod.com/current.mp4';
  window._ROUTER_DATA = { aweme_list: [
    work,
    { aweme_id: '99', video: { play_addr: { url_list: [playing] } } },
  ] };
  const player = {
    currentSrc: playing, poster: image, paused: false,
    closest: () => null, querySelectorAll: () => [{ src: video }],
    getBoundingClientRect: () => ({ left: 0, top: 0, right: 300, bottom: 300 }),
  };
  document.querySelectorAll = selector => selector === 'video' ? [player] : [];
  assert.equal(read().aweme_id, '99');
  player.currentSrc = 'blob:https://www.douyin.com/99';
  player.querySelectorAll = () => [{ src: playing }];
  assert.equal(read().aweme_id, '99');
  player.currentSrc = 'https://v.douyinvod.com/uncached.mp4';
  player.querySelectorAll = () => [];
  assert.equal(read().video_url, player.currentSrc);
});

test('encoded page data: discard unrelated fields and untrusted gallery links', () => {
  const { window, read } = page();
  window.RENDER_DATA = encodeURIComponent(JSON.stringify({ item_list: [{
    aweme_id: '42', images: ['javascript:alert(1)', 'http://localhost/test', image, image], private: 'secret',
  }] }));
  const item = read('/share/slides/42');
  assert.equal(item.images.length, 1);
  assert.equal(item.cover, image);
  assert.equal(item.private, undefined);
});

test('DOM gallery includes slides from the current carousel only', () => {
  const { document, read } = page();
  const gallery = { contains: img => img.gallery === gallery };
  function picture(src, group, x) {
    return {
      src, gallery: group, naturalWidth: 1080,
      closest: selector => selector.includes('swiper') ? group : null,
      getBoundingClientRect: () => ({ left: x, top: 0, right: x + 300, bottom: 300 }),
    };
  }
  const pictures = [picture(image, gallery, 0), picture(image + '?second', gallery, 900), picture(image + '?other', {}, 1300)];
  document.querySelectorAll = s => s.includes('swiper') ? pictures : [];
  assert.equal(read('/video/42'), null, 'a loading video must not return a nearby carousel');
  const item = read('/note/42');
  assert.equal(item.aweme_id, '42');
  assert.deepEqual([...item.images], [image, image + '?second']);
});
