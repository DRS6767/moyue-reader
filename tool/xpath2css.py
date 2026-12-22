"""XPath → CSS 选择器翻译器。

为什么需要它：`ma6254/FictionDown` 的站点适配器全是 XPath（`htmlquery`），
本项目书源引擎吃 CSS。这两套不是「没法互通」—— 覆盖八成的 XPath 都能机械
翻译成 CSS，剩下的（`text()[2]`、`contains(@class,)`）靠少量约定降级。

只翻「取元素 / 取链接 / 取文字」这三类，它们在书源规则里占绝大多数：
    ruleSearch.bookList / name / author / bookUrl / coverUrl
    ruleToc.chapterList / chapterName / chapterUrl
    ruleContent.content
    ruleBookInfo.*
"""
import re

# `//div` 这类 nametest 片段
_STEP = re.compile(
    r'^(?P<axis>//|/)?'
    r'(?P<tag>[a-zA-Z][\w-]*|\*)?'
    r'(?P<preds>(?:\[[^\]]*\])*)'
    r'(?P<rest>.*)$'
)


def _preds_to_css(preds, tag):
    """把 `[...]` 串翻译成 CSS 片段。

    支持：
        [@id="x"]                  → #x
        [@class="a"]               → .a
        [contains(@class,"a")]     → .a
        [contains(@class,"a b")]   → .a.b
        [n]  位置谓词              → :nth-child(n)（仅当是唯一谓词）
    """
    out = ''
    positional = None
    for p in re.findall(r'\[([^\]]*)\]', preds):
        p = p.strip()
        m = re.fullmatch(r'@id\s*=\s*["\']([^"\']+)["\']', p)
        if m:
            out += '#' + m.group(1)
            continue
        m = re.fullmatch(r'@class\s*=\s*["\']([^"\']+)["\']', p)
        if m:
            out += ''.join('.' + c for c in m.group(1).split())
            continue
        m = re.fullmatch(
            r'contains\(\s*@class\s*,\s*["\']([^"\']+)["\']\s*\)', p)
        if m:
            out += ''.join('.' + c for c in m.group(1).split())
            continue
        m = re.fullmatch(r'@([\w-]+)\s*=\s*["\']([^"\']+)["\']', p)
        if m:
            # 非 id/class 的属性等值：CSS 用 [attr="v"]，引擎支持
            out += f'[{m.group(1)}="{m.group(2)}"]'
            continue
        m = re.fullmatch(r'(\d+)', p)
        if m:
            positional = int(m.group(1))
            continue
        # 认不出的谓词：整条翻译放弃，由调用方记一条「需人工」
        return None, None
    return out, positional


def xpath_to_css(xp):
    """把一条 XPath 翻成 CSS。翻了就返回 (css, notes)，翻不了返回 (None, 原因)。

    刻意只支持「纯结构选择 + id/class/属性过滤」，遇到 `text()` 结尾会自动
    去掉（书源规则里 `name: text` 本来就要在 CSS 之外单独写）。
    """
    xp = xp.strip()
    notes = []

    # 末尾取文字：CSS 里不需要，去掉即可
    if re.search(r'/text\(\)\s*$', xp):
        xp = re.sub(r'/text\(\)\s*$', '', xp).rstrip('/')
        notes.append('去掉 text()，取值交给规则里的 text/href')
    # 末尾 /@attr ：CSS 用 @attr 后缀（本项目引擎支持 `img@src`）
    attr = ''
    m = re.search(r'/(@[\w-]+)\s*$', xp)
    if m:
        attr = '@' + m.group(1)[1:]
        xp = xp[: m.start()].rstrip('/')
        notes.append(f'取出 {m.group(1)} → 后缀 {attr}')

    # 去掉 //* 前缀（等价于「任意位置」，CSS 里省略前导即后代）
    xp = re.sub(r'^\(?//\*', '', xp)
    if xp.startswith('//'):
        xp = xp[2:]

    # 按 / 切分（不切 // 内部，先统一成单 /）
    xp = xp.replace('//', '/')
    steps = [s for s in xp.split('/') if s and s != '*']

    parts = []
    for i, st in enumerate(steps):
        m = _STEP.match(st)
        if not m:
            return None, f'解析不了这一步：{st}'
        tag = m.group('tag') or ''
        preds = m.group('preds') or ''
        if m.group('rest'):
            return None, f'这一步带后缀表达式：{st}'

        css_part, positional = _preds_to_css(preds, tag)
        if css_part is None:
            return None, f'谓词翻不了：{preds}'

        # 只有 id/class 而没有标签名时，不能剩一个空选择器
        token = (tag or '') + css_part
        if not token:
            token = '*'
        if positional is not None:
            token += f':nth-child({positional})'
            notes.append(f'位置谓词 [{positional}] → :nth-child')
        parts.append(token)

    if not parts:
        return None, '空表达式'
    css = ' '.join(parts)
    if attr:
        css += attr
    return css, notes


if __name__ == '__main__':
    samples = [
        '//*[@id="info"]/h1',
        '//*[@id="list"]/dl/dd/a',
        '//div[@class="zjbox"]/dl[@class="zjlist"]/dd/a',
        '//*[@id="content"]/p',
        '//div[@class="book-intro"]/p/text()',
        '//div[@class="book-img"]/a/img',
        '//a[@class="writer"]',
        '//*[@id="hotcontent"]/table/tbody/tr',
        '//div[@class="volume"]/ul/li/a',
        '//*[@id="fmimg"]/img',
        '//div[contains(@class,"j_readContent")]/p',
        '//*[@id="info"]/p[1]',
        '//div[@class="introduce"]/h1',
        '//*[@class="ml_list"]/ul/li/a',
        '//*[@class="bq"]/span[2]/a',
        '//*[@id="picbox"]/div/img',
        '//div[@class="content"]/div[@class="list"]/ul/li',
        '//table[@id="author"]/tbody/tr',
        '//div[@class="content"]/div[@class="list"]/ul/li[1]/a',
        '//div[@id="intro"]/p/text()',
    ]
    for s in samples:
        css, notes = xpath_to_css(s)
        flag = 'OK ' if css else 'FAIL'
        print(f'{flag} {s}')
        if css:
            print(f'     -> {css}   {"; ".join(notes)}')
        else:
            print(f'     !! {notes}')