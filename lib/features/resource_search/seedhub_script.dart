/// 仅读取当前站点提供的搜索结果、磁力分组及所选条目的复制信息。
/// 站点验证交给用户完成，脚本不读取浏览器存储或系统剪贴板。
const seedHubSnapshotScript = r'''
(() => {
  const href = location.href;
  const result = (state, data = {}) => JSON.stringify({href, state, ...data});
  const relayPath = /^\/link_start\/?$/;
  const seedQuery = params => !params.has('redirect_to') && !params.has('pan_id') &&
    params.getAll('seed_id').length === 1 && /^[1-9]\d{0,18}$/.test(params.get('seed_id'));
  const legacyQuery = params => !params.has('seed_id') && !params.has('pan_id') &&
    params.getAll('redirect_to').length === 1 && /^bt_id_[1-9]\d{0,18}$/.test(params.get('redirect_to'));
  const relay = relayPath.test(location.pathname);
  const primary = ['https://sidhub.cc', 'https://www.sidhub.cc'].includes(location.origin);
  if (relay) {
    const params = new URL(href).searchParams;
    if (primary ? !seedQuery(params) && !legacyQuery(params)
                : location.origin !== 'https://seedog.cc' || !seedQuery(params))
      return result('unsupported');
  } else if (!primary) {
    return result('unsupported');
  }
  const all = (selector, root = document) => Array.from(root.querySelectorAll(selector));
  const text = el => (el?.innerText || el?.textContent || '').trim();
  const visible = el => el.getClientRects().length && getComputedStyle(el).visibility !== 'hidden';
  const body = document.body?.innerText || '';
  if (/just a moment|请稍候|验证您是人类|checking your browser|security verification|attention required|安全验证/i.test(document.title + ' ' + body.slice(0, 260)) ||
      document.querySelector('#challenge-form, #challenge-running, #cf-challenge-running'))
    return result('verify');
  if (!document.body) return result('wait');
  const links = all('a[href]');
  if (/^\/s\//.test(location.pathname)) {
    const rows = [];
    const seen = new Set();
    const coverSelector = '[data-bg],[data-background],[style*="background-image"]';
    const readPosters = (a, box) => {
      const posters = new Set();
      const add = value => {
        const source = value?.trim();
        if (!source || posters.size >= 6 || source.length > 2048 ||
            /^(?:data|blob):|(?:placeholder|loading|spacer|blank|default[-_]poster)\./i.test(source)) return;
        try {
          const url = new URL(source, href);
          if (url.protocol === 'https:' && !url.username && !url.password) posters.add(url.href);
        } catch (_) {}
      };
      const readImage = el => {
        for (const key of ['data-src','data-original','data-lazy-src','data-actualsrc','data-url'])
          add(el.getAttribute(key));
        for (const key of ['data-srcset','data-lazy-srcset','srcset']) {
          const set = el.getAttribute(key);
          if (set && !set.startsWith('data:'))
            for (const part of set.split(',').reverse()) add(part.trim().split(/\s+/)[0]);
        }
        add(el.currentSrc);
        add(el.getAttribute('src'));
      };
      // 有些条目的图片与标题分列，只在同一部作品的容器内寻找。
      let scope = box;
      for (let i = 0; i < 2 && scope.parentElement && !scope.querySelector('img') &&
           !scope.querySelector(coverSelector); i++) {
        const parent = scope.parentElement;
        if (all('h2,h3', parent).length > 1 ||
            all('a[href]', parent).some(el => /^\/movies\/\d+\/?$/.test(el.pathname) &&
              el.pathname !== a.pathname)) break;
        scope = parent;
      }
      const images = new Set([...all('img', a), ...all('img', scope)]);
      for (const image of images) {
        const owner = image.closest('a[href]');
        if ((owner && /^\/movies\//.test(owner.pathname) && owner.pathname !== a.pathname) ||
            /(?:avatar|icon|logo|badge)/i.test(image.className || '')) continue;
        const picture = image.closest('picture');
        if (picture) for (const source of all('source', picture)) readImage(source);
        readImage(image);
        if (posters.size >= 6) break;
      }
      for (const cover of [a, box, ...all(coverSelector, scope), ...all('[data-background-image]', scope)]) {
        const owner = cover.closest('a[href]');
        if (owner && /^\/movies\//.test(owner.pathname) && owner.pathname !== a.pathname) continue;
        add(cover.getAttribute('data-bg'));
        add(cover.getAttribute('data-background'));
        add(cover.getAttribute('data-background-image'));
        add(getComputedStyle(cover).backgroundImage.match(/url\(["']?([^"')]+)/)?.[1]);
      }
      return [...posters];
    };
    for (const a of links) {
      if (a.origin !== location.origin || !/^\/movies\/\d+\/?$/.test(a.pathname) ||
          seen.has(a.pathname)) continue;
      let box = a;
      for (let i = 0; i < 6 && box.parentElement; i++) {
        box = box.parentElement;
        if (box.querySelector('h2,h3') && /(?:18|19|20)\d\d\s*\//.test(text(box))) break;
      }
      const heading = box.querySelector('h2,h3');
      const info = text(box);
      if (!heading || (!/豆瓣评分|类型\s*[:：]|(?:18|19|20)\d\d\s*\//.test(info))) continue;
      if (all('h2,h3', box).length > 2) continue;
      const title = text(heading).replace(/^#+\s*/, '');
      const image = box.querySelector('img');
      const posters = readPosters(a, box);
      const genres = all('a[href*="/types/"]', box).map(text).join(' / ');
      rows.push({url:a.href, title, original:a.title || image?.alt || text(a),
        poster:posters[0] || '', posters, info:info.slice(0, 600), genres});
      seen.add(a.pathname);
      if (rows.length >= 100) break;
    }
    const more = links.some(a => text(a).includes('下一页') && a.pathname === location.pathname &&
      Number(new URL(a.href).searchParams.get('page')) > Number(new URL(href).searchParams.get('page') || 1));
    if (rows.length || /没有找到|没有搜到|暂无|无搜索结果|没有.*结果|未找到|没有相关|未搜索到/.test(body))
      return result('results', {rows, more});
    return result('wait');
  }
  if (/^\/movies\/\d+\/?$/.test(location.pathname)) {
    const isMagnetTab = a => /^磁力\s*[(（]\s*\d+\s*[)）]$/.test(text(a)) && visible(a);
    const tab = all('a,button,[role=tab]').find(isMagnetTab) ||
      all('li,span').find(isMagnetTab);
    if (!tab) return result('wait');
    const total = Number(text(tab).match(/\d+/)[0]);
    if (total === 0) return result('releases', {rows:[], total});
    const seeds = document.querySelector('.seed-list ul.seeds');
    const active = tab.getAttribute('aria-selected') === 'true' ||
      tab.classList?.contains('router-link-active') || (seeds && visible(seeds));
    if (!active && !tab.hasAttribute('data-kyy-opened')) {
      tab.setAttribute('data-kyy-opened','1');
      const trigger = tab.querySelector('a,button,[role=tab]') || tab;
      trigger.click();
      return result('wait');
    }
    const rows = [];
    const panelId = tab.getAttribute('aria-controls') ||
      (tab.getAttribute('href') || '').match(/^#([\w-]+)$/)?.[1];
    const panel = !seeds && panelId && document.getElementById(panelId);
    for (const a of seeds ? all('li a[href]', seeds) : links) {
      if (!visible(a) || a.closest('.pan-links') || (panel && !panel.contains(a))) continue;
      if (a.protocol !== 'magnet:') {
        if (a.origin !== location.origin || !relayPath.test(a.pathname)) continue;
        const params = new URL(a.href).searchParams;
        if (!seedQuery(params) && !legacyQuery(params)) continue;
      }
      const row = a.closest('li,tr') || a.parentElement;
      const info = text(row);
      const size = text(row.querySelector('code.size'));
      const date = row.querySelector('span.create-time,time,[datetime],[title^="20"]');
      const time = date?.getAttribute('datetime') || date?.title || text(date);
      rows.push({url:a.href, name:a.title || text(a), info:info.slice(0, 800),
        size, date:/^20\d\d-\d\d-\d\d/.test(time) ? time.slice(0, 10) : ''});
      if (rows.length >= 500) break;
    }
    return result('releases',{rows, total});
  }
  if (relay) {
    const copy = all('button,a,[role=button]').find(el => /复制\s*磁力/.test(text(el)));
    const values = [];
    if (copy) {
      for (const name of ['data-clipboard-text','data-magnet','data-url','data-link','value','onclick','href'])
        values.push(copy.getAttribute(name));
      const target = copy.getAttribute('data-clipboard-target');
      if (target?.startsWith('#')) {
        const field = document.getElementById(target.slice(1));
        values.push(field?.value, text(field));
      }
    }
    for (const el of all('a[href^="magnet:"],input,textarea,[data-clipboard-text],[data-magnet]'))
      values.push(el.href, el.value, el.getAttribute('data-clipboard-text'), el.getAttribute('data-magnet'));
    values.push(body);
    const candidates = new Set();
    for (const value of values) {
      if (typeof value !== 'string') continue;
      for (const match of value.matchAll(/magnet:\?[^\s"'<>\\)]+/ig)) {
        if (match[0].length > 16384) return result('copy');
        candidates.add(match[0]);
        if (candidates.size > 8) return result('copy');
      }
    }
    if (candidates.size === 1) return result('magnet', {link:[...candidates][0]});
    return result(copy ? 'copy' : 'wait', {candidates:[...candidates]});
  }
  return result('unsupported');
})()
''';
