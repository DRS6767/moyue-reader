'use strict';
// 从真实章节网页提取真实正文段落，组装成
// 人人书库 REST 正文形态的基准样本：\r\r\n 分段 + 行首全角/不换行空格 +
// 行尾盗版站水印与网址（RenrenApi.splitContent 的真实输入形态）。
const fs = require('fs');
const path = require('path');
const ROOT = path.resolve(__dirname, '..');
const SOURCES = ['tool/_bq39_chap.html', 'tool/_b12_chap.html', 'tool/_qd_chap.html'];

function decodeEntities(s) {
  return s
    .replace(/&nbsp;/gi, '\u00a0')
    .replace(/&#160;/g, '\u00a0')
    .replace(/&amp;/gi, '&')
    .replace(/&lt;/gi, '<')
    .replace(/&gt;/gi, '>')
    .replace(/&quot;/gi, '"')
    .replace(/&#39;|&apos;/gi, "'")
    .replace(/&#(\d+);/g, (_, n) => String.fromCodePoint(parseInt(n, 10)))
    .replace(/&#x([0-9a-f]+);/gi, (_, n) => String.fromCodePoint(parseInt(n, 16)));
}

function innerOf(html) {
  let m = html.match(/<div[^>]*id="booktxt"[^>]*>([\s\S]*?)<\/div>/);
  if (m) return m[1];
  m = html.match(/<article[^>]*id="chapterContent"[^>]*>([\s\S]*?)<\/article>/);
  if (m) return m[1];
  m = html.match(/<div[^>]*id="content"[^>]*>([\s\S]*?)<\/div>/);
  if (m) return m[1];
  return '';
}

function extractParas(file) {
  const s = fs.readFileSync(path.join(ROOT, file), 'utf8');
  let inner = innerOf(s);
  // 病态嵌套 <p>（b12）也按段落边界切开：所有 <p> 标签/自闭合 <p/> 视作换行
  inner = inner.replace(/<\/?(?:p|h[1-6]|div|section|article)[^>]*>/gi, '\n').replace(/<br\s*\/?>/gi, '\n');
  inner = decodeEntities(inner.replace(/<[^>]+>/g, ''));
  const out = [];
  for (let rawLine of inner.split('\n')) {
    let t = rawLine.replace(/\r/g, '').replace(/[ \t]+$/, '');
    // 源站模板里夹的翻页/广告句不入正文，保持真实小说段落
    if (/本章未完|请点击下一页|一秒记住|请记住本站|最新网址|手机用户请|笔趣阁网小说网/.test(t)) continue;
    // 真实站点常见行首缩进：全角空格 / &nbsp;；保留它们给切段逻辑清洗
    t = t.replace(/^[ \t\u00a0]+/, '\u3000\u3000');
    if (t.trim()) out.push(t);
  }
  return out;
}

const chapters = SOURCES.map(extractParas).filter((ps) => ps.length > 0);
console.error('paragraphs per chapter:', chapters.map((ps) => ps.length));
console.error('chars per chapter:', chapters.map((ps) => ps.join('').length));

// 把真实段落切成样本（每样本约 1.5K–3.5K 字），并把水印/网址按真实频率
// （约每 6 段一处）贴到段尾，再拼成 \r\r\n 分段。
const samples = [];
for (const [ci, paras] of chapters.entries()) {
  const target = 1500;
  let i = 0;
  let part = 0;
  while (i < paras.length) {
    const group = [];
    let chars = 0;
    while (i < paras.length && (group.length < 4 || chars < target) && group.length < 22) {
      group.push(paras[i]);
      chars += paras[i].length;
      i++;
    }
    if (group.length < 2) break;
    const withNoise = group.map((p, k) => {
      const n = (ci * 17 + part * 7 + k) % 9;
      if (n === 0) return p + '16kbook小说网更新';
      if (n === 3) return p + ' www.16kbook.com';
      if (n === 6) return p + ' https://m.16kbook.com/read/1024';
      return p;
    });
    const raw = withNoise.join('\r\r\n') + '\r\r\n';
    samples.push({ name: 'chap' + ci + '_part' + part, chapterParas: group.length, chars: raw.length, raw });
    part++;
  }
}

const outFile = path.join(__dirname, 'bench_split_content_20261215_samples.json');
fs.writeFileSync(outFile, JSON.stringify({
  provenance: 'real novel text from tool/_bq39_chap.html, tool/_b12_chap.html, tool/_qd_chap.html; Renren-style CR CR LF + watermark/url noise',
  count: samples.length,
  samples,
}, null, 1));
console.error('samples:', samples.length, 'total chars:', samples.reduce((a, s) => a + s.chars, 0));
console.error(samples.map((s) => s.name + ':' + s.chars + '/' + s.chapterParas + 'p').join(', '));
