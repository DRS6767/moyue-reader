"""把 go-novel-dl 的站点转成 App 的 BookSource JSON，追加到 sources_extra.json。"""
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TARGET = ROOT / 'assets' / 'sources_extra.json'

# 统一用 Biquge CMS 结构；各站点有差异时逐条覆盖。
BIQUGE_SEARCH = {
    'bookList': 'dl',
    'name': 'h3 a@text',
    'bookUrl': 'h3 a@href',
    'author': 'dd.book_other@text##作者：##',
    'coverUrl': 'dt a img@src',
    'lastChapter': 'dd.book_other.3 a@text',
}
BIQUGE_INFO = {
    'name': 'h1@text||#info h1@text',
    'author': 'div.info@text##作者：##',
    'coverUrl': 'div.cover img@src||img@src',
    'intro': '#intro@text||div.intro@text',
}
BIQUGE_TOC = {
    'chapterList': '#list dd@tag.a||div.listmain dd@tag.a',
    'chapterName': 'text',
    'chapterUrl': 'href',
}
BIQUGE_CONTENT = {'content': '#content@html||#content@textNodes'}


def src(name, url, search, search_rules, info=None, toc=None, content=None, comment=''):
    return {
        'bookSourceName': name,
        'bookSourceUrl': url.rstrip('/'),
        'bookSourceGroup': '小说·go-novel-dl',
        'bookSourceType': 0,
        'enabled': True,
        'searchUrl': search,
        'cleanTxt': '',
        'cleanTag': '',
        'ruleSearch': search_rules,
        'ruleBookInfo': info or BIQUGE_INFO,
        'ruleToc': toc or BIQUGE_TOC,
        'ruleContent': content or BIQUGE_CONTENT,
        'bookSourceComment': comment or 'go-novel-dl 站点规则移植；site_catalog 默认源',
    }


SOURCES = [
    src('笔趣阁5（go）', 'https://www.biquge5.com',
        'https://www.biquge5.com/search.php?q={{key}}&p=1', BIQUGE_SEARCH),
    src('飞诗书屋（go）', 'https://www.fsshu.com',
        'https://www.fsshu.com/search.php?q={{key}}', BIQUGE_SEARCH),
    src('笔趣阁345（go）', 'https://www.xbiquge345.com',
        'https://www.xbiquge345.com/s.php?q={{key}}', BIQUGE_SEARCH),
    src('菠萝包轻小说·SF（go）', 'https://s.sfacg.com',
        'https://s.sfacg.com/?Key={{key}}&S=1&SS=0',
        {'bookList': 'a.orange_link2', 'name': 'text', 'bookUrl': 'href'},
        {'name': '.novel-title h1@text||h1@text', 'intro': '.novel-intro@text'},
        {'chapterList': '.novel-directory li a', 'chapterName': 'text', 'chapterUrl': 'href'},
        {'content': '#NovelContent@html||.novel-content@html'}),
    src('Amino 小说（go）', 'https://www.aaatxt.com',
        'https://www.aaatxt.com/search.php?keyword={{key}}', BIQUGE_SEARCH),
    src('AliceSW（go）', 'https://www.alicesw.com',
        'https://www.alicesw.com/search?q={{key}}', BIQUGE_SEARCH),
    src('AlphaPolis（go）', 'https://www.alphapolis.co.jp',
        'https://www.alphapolis.co.jp/search?keyword={{key}}', BIQUGE_SEARCH),
    src('不见不散（go）', 'https://www.buguxs.com',
        'https://www.buguxs.com/search/?searchkey={{key}}', BIQUGE_SEARCH),
    src('刺猬猫（go）', 'https://www.ciweimao.com',
        'https://www.ciweimao.com/get-search-book-list/0-0-0-0-0-0/{{key}}/1/20', BIQUGE_SEARCH),
    src('次元姬（go）', 'https://m.ciyuanji.com',
        'https://m.ciyuanji.com/search/list?keyword={{key}}', BIQUGE_SEARCH),
    src('ESJZone（go）', 'https://www.esjzone.one',
        'https://www.esjzone.one/tags/{{key}}/', BIQUGE_SEARCH),
    src('飞卢（go）', 'https://b.faloo.com',
        'https://b.faloo.com/l/0/1.html?t=1&k={{key}}', BIQUGE_SEARCH),
    src('爱格式（go）', 'https://www.ixdzs8.com',
        'https://www.ixdzs8.com/bsearch?q={{key}}', BIQUGE_SEARCH),
    src('Kadokado（go）', 'https://www.kadokado.com.tw',
        'https://www.kadokado.com.tw/search?keyword={{key}}', BIQUGE_SEARCH),
    src('轻小说（go）', 'https://www.linovel.net',
        'https://www.linovel.net/search/?keyword={{key}}', BIQUGE_SEARCH),
    src('LNovel（go）', 'https://www.lnovel.org',
        'https://www.lnovel.org/search?keyword={{key}}', BIQUGE_SEARCH),
    src('楼台书屋（go）', 'https://m.ltxswu.net',
        'https://m.ltxswu.net/search?keyword={{key}}', BIQUGE_SEARCH),
    src('17K（go）', 'https://search.17k.com',
        'https://search.17k.com/search.xhtml?c.st=0&c.q={{key}}', BIQUGE_SEARCH),
    src('23QB（go）', 'https://www.23qb.com',
        'https://www.23qb.com/search.html?searchkey={{key}}', BIQUGE_SEARCH),
    src('八 novels（go）', 'https://www.8novel.com',
        'https://www.8novel.com/search/?key={{key}}', BIQUGE_SEARCH),
    src('起点（go）', 'https://m.qidian.com',
        'https://m.qidian.com/search?kw={{key}}', BIQUGE_SEARCH),
    src('QQ阅读（go）', 'https://book.qq.com',
        'https://book.qq.com/search?keyword={{key}}', BIQUGE_SEARCH),
]


def main():
    existing = json.loads(TARGET.read_text(encoding='utf-8'))
    have = {s['bookSourceUrl'].rstrip('/') for s in existing}
    added = 0
    for s in SOURCES:
        if s['bookSourceUrl'] in have:
            continue
        existing.append(s)
        have.add(s['bookSourceUrl'])
        added += 1
    TARGET.write_text(json.dumps(existing, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    print(f'added={added} total={len(existing)}')


if __name__ == '__main__':
    main()
