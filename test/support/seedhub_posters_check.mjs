// 在项目根目录运行 node test/support/seedhub_posters_check.mjs，无需浏览器和网站账号。
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import vm from 'node:vm';

const source = readFileSync(new URL('../../lib/features/resource_search/seedhub_script.dart',
  import.meta.url), 'utf8').split("r'''")[1].split("'''")[0];
const script = new vm.Script(source);
const location = new URL('https://sidhub.cc/s/火影忍者/');
const cdn = 'https://sh1.pcie.pppoe.top/static/pics/';
const jpg = cdn + 'p1602616896665826855.jpg';
const webp = cdn + 'p17799859509785295.webp';
function element(attrs = {}, children = {}) {
  return {
    ...attrs, getAttribute: key => attrs[key] ?? null,
    closest: () => null,
    querySelectorAll: key => children[key] || [],
    querySelector: key => children[key]?.[0] || null,
  };
}
const card = (id, title, children) => {
  const pathname = `/movies/${id}/`;
  return element({
    origin: location.origin, pathname, href: location.origin + pathname, title,
    parentElement: element({innerText: `${title}\n2002 / 动漫 / 日本`},
      {'h2,h3': [element({innerText:title})], ...children}),
  });
};
const extract = (...links) => {
  const document = element({body: element({innerText:''}), title:''}, {'a[href]':links});
  const result = script.runInNewContext({location, document, URL,
    getComputedStyle: el => ({backgroundImage: el.backgroundImage || 'none'})}, {timeout:1000});
  return JSON.parse(result).rows;
};
const lazy = element({'data-lazy-src': webp, src: 'data:image/gif;base64,AA=='});
const first = card(1,'火影忍者',{img:[element({className:'avatar',src:'/u.jpg'}),lazy]});
const next = card(2,'博人传',{img:[element({'data-srcset':`${jpg} 1x, ${webp} 2x`})]});
assert.deepEqual(extract(first, next).map(x => x.posters), [[webp],[webp,jpg]]);
const picture = element({}, {source:[element({srcset: webp + ' 1x'})]});
const img = element({src:jpg});
img.closest = s => s === 'picture' ? picture : null;
assert.deepEqual(extract(card(3,'剧场版',{img:[img]}))[0].posters, [webp,jpg]);
const late = element({src:'/static/loading.gif'});
const delayed = card(4,'忍者之路',{img:[late]});
assert.deepEqual(extract(delayed)[0].posters, []);
late.currentSrc = jpg;
assert.deepEqual(extract(delayed)[0].posters, [jpg]);
const sibling = card(5,'火影忍者',{});
sibling.parentElement.parentElement = element({}, {img:[img], 'a[href]':[sibling]});
assert.equal(extract(sibling)[0].poster, webp);
sibling.parentElement.parentElement = element({}, {img:[img], 'a[href]':[sibling,next]});
assert.deepEqual(extract(sibling)[0].posters, []);
const css = card(6,'博人传',{});
css.backgroundImage = `url("${jpg}")`;
assert.deepEqual(extract(css)[0].posters, [jpg]);
console.log('SeedHub 延迟海报夹具验证通过，已覆盖图片候选顺序、同作品分栏、相邻作品隔离、延迟填充与背景图。');
