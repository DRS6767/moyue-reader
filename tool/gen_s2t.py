#!/usr/bin/env python
"""生成 `lib/core/s2t_data.dart` 的简→繁词表（一次性脚本，产物已入库）。

词表来自 OpenCC（Apache-2.0）：`STCharacters.txt` + `STPhrases.txt`。
用法：

    python tool/gen_s2t.py D:/Temp/opencc/data/dictionary

和 `gen_t2s.dart` 的分工：那个是繁→简（读简体书用），这个是简→繁
（用户主动打开「繁体显示」时用）。

## 为什么不是把 ST 表整张搬进来

STPhrases.txt 有 4.9 万条，全收进客户端是 700KB 的常量。其中绝大多数条目
（「一偿宿愿:一償宿願」这种）**单字直译就得到同样结果**，只有 9824 条是
「单字首候选会译错、必须靠词组纠正」的例外 —— 比如「头发」单字译成「头發」，
表里写着「頭髮」；「皇后」单字译成「皇後」，表里锁定「皇后」。

所以产物 = 4013 条单字表（取首候选）+ 9824 条例外词组。
这是 OpenCC s2t 的结果减去所有冗余，语料上的输出与整表一致。

## 第二份产物：繁体码点表

同一趟顺手导出「阅读繁体书 / 开启繁体显示会用到的全部汉字码点」，
给字体子集化用（`tool/subset_fonts.py`）。不导出就会在繁体模式下看到豆腐块。
"""

import io
import os
import sys

DICT = sys.argv[1] if len(sys.argv) > 1 else 'D:/Temp/opencc/data/dictionary'
OUT_DART = 'lib/core/s2t_data.dart'
OUT_CPS = 'D:/Temp/han_cps.txt'


def read_tsv(name):
    """读 OpenCC 的 `key\\t候选1 候选2` 表，跳过注释行和空行。"""
    rows = []
    path = os.path.join(DICT, name)
    for raw in io.open(path, encoding='utf-8'):
        line = raw.rstrip('\n')
        if not line or line.startswith('#'):
            continue
        key, sep, val = line.partition('\t')
        if not sep:
            continue
        rows.append((key, val.split(' ')))
    return rows


def is_single(ch):
    """按码点判单字：扩展 B 区字在 UTF-16 里是代理对，len() 会是 2。"""
    return len(ch) == 1 and ord(ch) > 0x2E7F or len(ch) == 1


def main():
    chars = read_tsv('STCharacters.txt')
    phrases = read_tsv('STPhrases.txt')

    # 单字表取首候选。多候选的取舍交给词组层：
    # 「干」首候选是「幹」，但「干净」在词组表里是「乾淨」，
    # 单独一个「干」在正文里出现时（「干咳」）首候选也是对的。
    cmap = {}
    for key, cands in chars:
        if len(key) == 1:
            cmap[key] = cands[0]

    def baseline(text):
        return ''.join(cmap.get(c, c) for c in text)

    # 例外词组：单字直译得不到 OpenCC 答案的，才需要留在表里。
    exceptions = []
    for key, cands in phrases:
        want = cands[0]
        if baseline(key) != want:
            exceptions.append((key, want))

    # 最长词长要覆盖全部保留条目（有 13 字的成语）。
    max_phrase = max(len(k) for k, _ in exceptions) if exceptions else 2

    char_rows = ','.join('%s:%s' % (k, v) for k, v in sorted(cmap.items()))
    phrase_rows = ','.join('%s:%s' % (k, v) for k, v in sorted(exceptions))

    with io.open(OUT_DART, 'w', encoding='utf-8', newline='\n') as f:
        f.write(
            '// 自动生成，勿手改。来源：OpenCC STCharacters.txt / STPhrases.txt（Apache-2.0）。\n'
            '// 生成脚本：tool/gen_s2t.py（跑之前先读那里的头部说明）。\n'
            '//\n'
            '// 和 t2s_data.dart 是镜像关系：那个把繁体读成简体，这个把简体显示成繁体。\n'
            '// 两条约定：\n'
            '// 1. 单字表是 OpenCC 的**首候选**，不做一对多的判定 —— 判定要靠词组层。\n'
            '// 2. 词组表只收「单字直译会错」的例外（9824 条），不是整张 STPhrases。\n'
            '//    所以引擎必须先查词组、再落到单字，顺序反了「头发」就会变成「头發」。\n'
            '\n'
            '/// 简→繁 单字表，`原:繁` 以逗号分隔。\n'
            'const String kS2TChars =\n    \'%s\';\n\n' % char_rows
        )
        f.write(
            '/// 简→繁 例外词组表，`原:繁` 以逗号分隔；最长 %d 字，匹配优先于单字。\n'
            'const String kS2TPhrases =\n    \'%s\';\n\n' % (max_phrase, phrase_rows)
        )
        f.write('/// 词组表最长词长。\nconst int kS2TMaxPhrase = %d;\n' % max_phrase)

    # 字体子集：阅读要用的繁体字形。三份来源取并集 ——
    # ST 表全部候选值（开繁体显示后出现的字）、TS 表单字键（繁体书原文）、
    # 以及两个词组表的全部字（防止词组里出现单字表没收的字）。
    wanted = set()
    for _, cands in chars:
        for c in cands:
            wanted.update(c)
    for key, _ in read_tsv('TSCharacters.txt'):
        wanted.update(key)
    for key, _ in phrases:
        wanted.update(key)
    for _, cands in phrases:
        wanted.update(cands[0])
    for key, _ in read_tsv('TSPhrases.txt'):
        wanted.update(key)

    with io.open(OUT_CPS, 'w', encoding='utf-8', newline='\n') as f:
        f.write(','.join('U+%04X' % ord(c) for c in sorted(wanted)))

    print('chars %d  phrases %d  maxlen %d' % (len(cmap), len(exceptions), max_phrase))
    print('dart  %s  %.1fKB' % (OUT_DART, os.path.getsize(OUT_DART) / 1024.0))
    print('cps   %s  %d 字' % (OUT_CPS, len(wanted)))


if __name__ == '__main__':
    main()
