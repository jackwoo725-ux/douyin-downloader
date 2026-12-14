'use strict';

const $ = id => document.getElementById(id);
let item;

function status(message, error = false) {
  $('status').textContent = message;
  $('status').classList.toggle('error', error);
}

function busy(pending) {
  $('refresh').disabled = pending;
  for (const id of ['push', 'download', 'copy']) $(id).disabled = pending || !item;
}

async function readWork() {
  busy(true);
  item = null;
  $('preview').hidden = true;
  status('正在读取当前作品…');
  try {
    const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
    if (!tab?.url || !/(^|\.)(ies)?douyin\.com$/.test(new URL(tab.url).hostname)) {
      status('请在抖音网页版打开要保存的视频或图集，再点击扩展。');
      return;
    }
    const result = await chrome.tabs.sendMessage(tab.id, { type: 'readWork' }, { frameId: 0 });
    item = result?.item;
    if (!item) {
      status('暂未读到作品。请在抖音页面正常完成登录或验证，待作品加载后重新读取。');
      return;
    }
    const gallery = item.images.length > 0;
    $('type').textContent = gallery ? '图集 · ' + item.images.length + ' 张' : '视频';
    $('author').textContent = item.author ? '@' + item.author : '未知作者';
    $('desc').textContent = item.desc || '暂无文案';
    $('cover').hidden = !item.cover;
    if (item.cover) $('cover').src = item.cover;
    $('preview').hidden = false;
    $('download').textContent = '直接下载无水印' + (gallery ? '图集' : '视频');
    status('推送后可在助手中保存作品。也可直接下载或复制 JSON。');
  } catch {
    status('请先刷新抖音标签页，待作品加载后再打开扩展。', true);
  } finally {
    busy(false);
  }
}

async function saveBase() {
  try {
    const url = new URL($('base').value.trim());
    if (!/^https?:$/.test(url.protocol) || url.username || url.password || url.search || url.hash) {
      throw new Error();
    }
    const base = url.href.replace(/\/+$/, '');
    await chrome.storage.local.set({ base });
    $('base').value = base;
    return base;
  } catch {
    $('settings').parentElement.open = true;
    status('请填写助手的 HTTP 或 HTTPS 地址，例如 http://127.0.0.1:8000', true);
  }
}

$('settings').onsubmit = async event => {
  event.preventDefault();
  if (await saveBase()) status('已保存助手地址。');
};
$('open').onclick = async () => {
  const base = await saveBase();
  if (base) await chrome.tabs.create({ url: base + '/' });
};
$('push').onclick = async () => {
  busy(true);
  try {
    const base = await saveBase();
    if (!base) return;
    status('正在推送…');
    const response = await fetch(base + '/api/ingest', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(item),
      credentials: 'omit',
      redirect: 'error',
      signal: AbortSignal.timeout(8000),
    });
    const data = await response.json();
    if (!response.ok || !data.success) {
      status(data.error || '助手未接收作品，请检查版本及地址。', true);
      return;
    }
    status('推送成功。切换到下载助手页面或点击下方「打开助手」。');
  } catch {
    status('未能连接下载助手。请检查服务和地址，或直接下载、复制 JSON。', true);
  } finally {
    busy(false);
  }
};

$('copy').onclick = async () => {
  try {
    await navigator.clipboard.writeText(JSON.stringify(item, null, 2));
    status('已复制作品 JSON，可直接粘贴到下载助手。');
  } catch {
    status('无法写入剪贴板，请允许复制后重试。', true);
  }
};

// 仅点击直接下载时申请可选权限。使用浏览器下载器，避免跨域链接只在新标签中播放。
$('download').onclick = async () => {
  busy(true);
  try {
    if (!await chrome.permissions.request({ permissions: ['downloads'] })) {
      status('直接下载需要下载权限。仍可推送或复制作品 JSON。');
      return;
    }
    const gallery = item.images.length > 0;
    const urls = gallery ? item.images : [item.video_url];
    const name = 'douyin_' + (item.aweme_id || Date.now());
    const tasks = urls.map((url, i) => {
      const ext = new URL(url).pathname.match(/\.(jpe?g|png|webp|avif|gif)$/i)?.[0] || '.jpg';
      const filename = name + (gallery ? '_' + (i + 1) + ext : '.mp4');
      return chrome.downloads.download({ url, filename, conflictAction: 'uniquify' });
    });
    const results = await Promise.allSettled(tasks);
    const count = results.filter(r => r.status === 'fulfilled').length;
    status('已提交 ' + count + ' / ' + urls.length + ' 个文件，请在浏览器下载列表中查看。', count < urls.length);
  } catch {
    status('无法开始下载，请重新读取作品或推送到助手。', true);
  } finally {
    busy(false);
  }
};

$('refresh').onclick = readWork;
$('cover').onerror = () => { $('cover').hidden = true; };
chrome.storage.local.get('base').then(({ base }) => {
  if (base) $('base').value = base;
}).finally(readWork);
