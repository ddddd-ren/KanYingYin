// 在项目根目录运行 node test/support/seedhub_releases_check.mjs，不联网或启动浏览器。
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const script = new vm.Script(readFileSync(
  new URL('../../lib/features/resource_search/seedhub_script.dart', import.meta.url), 'utf8'
).split("r'''")[1].split("'''")[0]);
const origin = 'https://sidhub.cc';
const detail = `${origin}/movies/123/`;
const relay = 'https://seedog.cc/link_start/?seed_id=100002&movie_title=TV';
const link = 'magnet:?xt=urn:btih:' + 'a'.repeat(40);
function element(innerText = '', attrs = {}, children = {}) {
  return {
    innerText, ...attrs,
    querySelectorAll: s => children[s] ?? [],
    querySelector: s => children[s]?.[0] ?? null,
    getAttribute: k => attrs[k] ?? null,
    hasAttribute: k => k in attrs,
    setAttribute: (k, v) => { attrs[k] = v; },
    getClientRects: () => attrs.hidden ? [] : [{}],
    closest: () => null,
  };
}
function anchor(href, size, title, share = false) {
  const url = new URL(href, origin);
  const row = element(`截断标题 ${size} 2025年`, {}, {
    'code.size': [element(size)],
    'span.create-time,time,[datetime],[title^="20"]': [element('', {textContent:'2025-03-13 15:48'})],
  });
  const a = element('截断标题', {
    title, href:url.href, origin:url.origin, pathname:url.pathname, protocol:url.protocol,
    parentElement:row,
  });
  a.closest = selector => selector === 'li,tr' || (share && selector === '.pan-links') ? row : null;
  return a;
}
function read(url, selectors = {}, body = '') {
  const document = element('', {body:element(body), title:''}, selectors);
  return JSON.parse(script.runInNewContext({
    location:new URL(url), document, URL, getComputedStyle: () => ({visibility:'visible'}),
  }, {timeout:1000}));
}

const sizes = ['254.42G', '159.45G', '257.08G'];
const items = sizes.map((size, i) =>
  anchor(`/link_start/?seed_id=${100001+i}&movie_title=TV%202002`, size, `动画合集 ${i+1}`));
const shares = Array.from({length:6}, (_, i) =>
  anchor(`/link_start/?redirect_to=pan_id_${i+1}`, '1G', '分享', true));
const bad = ['seed_id=1&seed_id=2', 'seed_id=1&redirect_to=pan_id_1', 'seed_id=', 'redirect_to=pan_id_1']
  .map(q => anchor(`/link_start/?${q}`, '2G', '无效编号'));
let clicks = 0;
const tab = element('磁力(3)', {
  classList:{contains:s => s === 'router-link-active'}, click: () => clicks++,
});
const group = {'li a[href]':[]};
const selectors = {
  'a,button,[role=tab]':[tab],
  '.seed-list ul.seeds':[element('', {}, group)],
  'a[href]':[...shares, ...items, ...bad, anchor(link, '3G', '其他区域')],
};
const waiting = read(detail, selectors);
assert.equal(waiting.total, 3);
assert.equal(waiting.rows.length, 0);
group['li a[href]'] = [...items, ...bad, anchor('https://invalid.test/link_start/?seed_id=1','4G','外站')];
const found = read(detail, selectors);
assert.equal(clicks, 0);
assert.equal(found.state, 'releases');
assert.equal(found.total, 3);
assert.deepEqual(found.rows.map(x => x.url), items.map(x => x.href));
assert.deepEqual(found.rows.map(x => x.size), sizes);
assert.equal(found.rows[1].name, '动画合集 2');
assert.equal(found.rows[1].date, '2025-03-13');
tab.innerText = '磁力（0）';
assert.deepEqual(read(detail, selectors).rows, []);

const copy = {'button,a,[role=button]':[element('复制磁力', {'data-clipboard-text':link})]};
assert.equal(read(relay, copy).link, link);
assert.equal(read(relay, copy, '请稍候，验证您是人类').state, 'verify');
assert.equal(read(relay, copy, `${link}&dn=TV`).candidates.length, 2);
assert.equal(read(relay, copy, link.replaceAll('aaa','bbb')).state, 'copy');
for (const url of [
  'https://seedog.cc/movies/123/', 'https://seedog.cc/s/TV/',
  'https://seedog.cc/link_start/?redirect_to=bt_id_1',
  'https://sidhub.cc/link_start/?redirect_to=pan_id_1',
  `${relay}&seed_id=100003`, `${relay}&redirect_to=pan_id_1`,
  relay.replace('seedog.cc','seedog.cc.invalid'), relay.replace('https:', 'http:'),
]) assert.equal(read(url, copy).state, 'unsupported');
console.log('SeedHub 磁力夹具验证通过，覆盖分组、延迟加载、大小、日期、分享排除、中转与站点验证。');
