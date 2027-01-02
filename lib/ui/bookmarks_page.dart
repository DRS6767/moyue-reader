/// 书签、划线和想法，点开跳回原文位置。
library;

import 'package:moyue_reader/core/ios27.dart';
import 'package:moyue_reader/ui/ios27/icons.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/layout.dart';
import '../core/theme.dart';
import '../core/undo_ui.dart';
import '../data/models.dart';
import '../data/undo_records.dart';
import '../main.dart';
import 'comic_page.dart';
import 'ios27/components.dart' show IosPill;
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'motion/stagger.dart';
import 'quote_card_page.dart';
import 'reader_page.dart';
import 'widgets.dart';

/// 删除书签 / 划线后的「撤销」条（根 ScaffoldMessenger，翻页后也还在）。
void _undoSnack(UndoRecord? rec, String message) {
  if (rec == null) return;
  showUndoSnack(rec: rec, message: message, onUndo: (r) => app.undoDelete(r));
}

class BookmarksPage extends StatefulWidget {
  const BookmarksPage({super.key});

  @override
  State<BookmarksPage> createState() => _BookmarksPageState();
}

class _BookmarksPageState extends State<BookmarksPage> {
  /// 0 = 书签，1 = 划线，2 = 想法（只列写了想法的划线）
  int _tab = 0;
  bool _opening = false;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final noteCount = app.underlines.where((e) => e.note.isNotEmpty).length;
    final headH =
        NavBack.hitSize +
        Ios27Spacing.tight * 2 +
        IosPill.countedHeightOf(context);
    final topInset = PageChrome.topInsetOf(context, headH);
    return PageChrome(
      headerHeight: headH,
      background: AppColors.bg,
      header: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 4, 12, 4),
            child: Row(
              children: [
                const NavBack(),
                const SizedBox(width: 4),
                Expanded(child: Text('书签', style: T.title, maxLines: 1)),
              ],
            ),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(
                Ios27Spacing.gutter,
                0,
                Ios27Spacing.gutter,
                Ios27Spacing.tight,
              ),
              child: Row(
                children: [
                  _tabChip(0, '书签', app.bookmarks.length),
                  const SizedBox(width: Ios27Spacing.tight),
                  _tabChip(1, '划线', app.underlines.length),
                  const SizedBox(width: Ios27Spacing.tight),
                  _tabChip(2, '想法', noteCount),
                ],
              ),
            ),
          ),
        ],
      ),
      // 【v1.26.38】平板上定宽居中：一行「书名 · 第 N 章」+ 右侧「删除」在
      // 1200 宽的屏上会隔开半个屏幕，眼睛要横跳才知道删的是哪一条。
      content: StaggerHost(
        child: TabletFrame(
          maxWidth: Layout.listMaxWidth,
          child: _tab == 0
              ? _bookmarkList(topInset)
              : _underlineList(onlyNotes: _tab == 2, topInset: topInset),
        ),
      ),
    );
  }

  Widget _tabChip(int index, String label, int count) => IosPill(
    label: label,
    count: count,
    active: _tab == index,
    onTap: () {
      if (_tab != index) setState(() => _tab = index);
    },
  );

  Widget _entryCard({required Widget child}) => Container(
    margin: const EdgeInsets.fromLTRB(
      Ios27Spacing.gutter,
      0,
      Ios27Spacing.gutter,
      Ios27Spacing.tight,
    ),
    padding: const EdgeInsets.all(Ios27Spacing.cell),
    decoration: ShapeDecoration(
      color: AppColors.surface,
      shape: Ios27Radii.shape(Ios27Radii.md),
    ),
    child: child,
  );

  // ---------------- 书签 ----------------

  Widget _bookmarkList(double topInset) {
    final list = List<Bookmark>.from(app.bookmarks)
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

    if (list.isEmpty) {
      return SingleChildScrollView(
        padding: EdgeInsets.only(top: topInset),
        child: const EmptyHint(
          icon: IosIcons.bookmark_border_rounded,
          title: '还没有书签',
          hint: '阅读时点底部「书签」就会记下当前位置，\n翻页模式下还会记住是第几页。',
        ),
      );
    }

    return ListView.builder(
      key: PageStorageKey(_tab),
      padding: EdgeInsets.only(top: topInset, bottom: 28),
      itemCount: list.length,
      itemBuilder: (context, i) {
        final bm = list[i];
        final row = Pressable(
          onTap: () => _open(bm.bookId, bm.chapterIndex, page: bm.pageIndex),
          onLongPress: () => _menu(bm),
          scale: 0.995,
          child: _entryCard(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  bm.isComic
                      ? IosIcons.image_outlined
                      : IosIcons.bookmark_border_rounded,
                  size: 17,
                  color: AppColors.accent,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        bm.chapterName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: T.label.copyWith(color: AppColors.ink),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '${bm.bookName} · ${_fmtTime(bm.time)}'
                        '${bm.pageIndex > 0 ? ' · 第 ${bm.pageIndex + 1} 页' : ''}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: T.caption,
                      ),
                      if (bm.note.isNotEmpty) ...[
                        const SizedBox(height: 5),
                        Text(bm.note, style: T.caption),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
        // 【v1.32.0 错峰入场】头两屏逐行落位；切到「划线」页签时列表是另一
        // 棵树，进来时会重新入场一次。
        return StaggerItem.maybe(index: i, group: 'bookmarks', child: row);
      },
    );
  }

  // ---------------- 划线 ----------------

  Widget _underlineList({bool onlyNotes = false, double topInset = 0}) {
    final list = [
      for (final m in app.underlines)
        if (!onlyNotes || m.note.isNotEmpty) m,
    ]..sort((a, b) => b.createdAt.compareTo(a.createdAt));

    if (list.isEmpty) {
      return SingleChildScrollView(
        padding: EdgeInsets.only(top: topInset),
        child: onlyNotes
            ? const EmptyHint(
                icon: IosIcons.edit_note_rounded,
                title: '还没有想法',
                hint: '阅读正文时长按段落，选「划线写想法」，\n写下的话会收在这里。',
              )
            : const EmptyHint(
                icon: IosIcons.format_underline_rounded,
                title: '还没有划线',
                hint: '阅读正文时长按段落，选「划线」，\n这一段就会被记下来，回到这里能跳回去看。',
              ),
      );
    }

    return ListView.builder(
      key: PageStorageKey(_tab),
      padding: EdgeInsets.only(top: topInset, bottom: 28),
      itemCount: list.length,
      itemBuilder: (context, i) {
        final m = list[i];
        final row = Pressable(
          onTap: () => _open(m.bookId, m.chapterIndex, line: m.lineIndex),
          onLongPress: () => _underlineMenu(m),
          scale: 0.995,
          child: _entryCard(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Icon(
                    IosIcons.format_underline_rounded,
                    size: 17,
                    color: AppColors.accent,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        m.text,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: T.label.copyWith(
                          fontWeight: FontWeight.w400,
                          color: AppColors.ink,
                        ),
                      ),
                      if (m.note.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Container(
                          padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                          decoration: ShapeDecoration(
                            color: AppColors.accentSoft,
                            shape: Ios27Radii.shape(Ios27Radii.sm),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                IosIcons.edit_note_rounded,
                                size: 15,
                                color: AppColors.accent,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  m.note,
                                  maxLines: 4,
                                  overflow: TextOverflow.ellipsis,
                                  style: T.caption.copyWith(
                                    color: AppColors.ink,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      const SizedBox(height: 5),
                      Text(
                        '${m.bookName} · ${m.chapterName} · ${_fmtTime(m.time)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: T.caption,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
        return StaggerItem.maybe(index: i, group: 'underlines', child: row);
      },
    );
  }

  Future<void> _underlineMenu(UnderlineMark m) async {
    final act = await showSheet<String>(
      context,
      SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _action(
              m.note.isEmpty ? '写想法' : '编辑想法',
              IosIcons.edit_note_rounded,
              'note',
            ),
            _action('复制这段文字', IosIcons.copy_rounded, 'copy'),
            _action('生成书摘卡片', IosIcons.ios_share_rounded, 'card'),
            _action(
              '删除划线',
              IosIcons.delete_outline_rounded,
              'del',
              danger: true,
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    if (act == 'copy') {
      await Clipboard.setData(ClipboardData(text: m.text));
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('已复制')));
    } else if (act == 'note') {
      final note = await _editNote(
        title: m.note.isEmpty ? '写想法' : '编辑想法',
        excerpt: m.text,
        initial: m.note,
        hint: '这一句让你想到了什么…',
      );
      if (note == null) return;
      await app.setUnderlineNote(m, note);
      if (mounted) setState(() {});
    } else if (act == 'card') {
      await _openUnderlineCard(m);
    } else if (act == 'del') {
      final rec = await app.removeUnderline(m);
      if (mounted) setState(() {});
      _undoSnack(rec, '已删除一条划线${m.note.trim().isEmpty ? '' : '（含想法）'}');
    }
  }

  /// 把这条划线（连同写下的想法）排成书摘卡片去分享。
  Future<void> _openUnderlineCard(UnderlineMark m) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => QuoteCardPage(
          book: m.bookName,
          chapter: m.chapterName,
          paragraphs: [m.text],
          quote: m.text,
          note: m.note,
        ),
      ),
    );
  }

  // 让输入框的生命周期跟随弹层，避免关闭动画期间提前释放 controller。
  Future<String?> _editNote({
    required String title,
    required String excerpt,
    required String initial,
    required String hint,
  }) {
    var draft = initial;
    return showSheet<String>(
      context,
      Builder(
        builder: (sheet) => SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(title, style: T.section),
              const SizedBox(height: Ios27Spacing.tight),
              Text(
                excerpt,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: T.caption,
              ),
              const SizedBox(height: Ios27Spacing.tight),
              TextFormField(
                initialValue: initial,
                onChanged: (text) => draft = text,
                autofocus: true,
                minLines: 2,
                maxLines: 5,
                style: T.body.copyWith(color: AppColors.ink),
                decoration: InputDecoration(
                  hintText: hint,
                  hintStyle: T.body.copyWith(color: AppColors.inkFaint),
                  border: InputBorder.none,
                ),
              ),
              const SizedBox(height: Ios27Spacing.tight),
              Row(
                children: [
                  if (initial.isNotEmpty) ...[
                    Expanded(
                      child: GhostButton(
                        label: '清除',
                        onTap: () => Navigator.pop(sheet, ''),
                      ),
                    ),
                    const SizedBox(width: Ios27Spacing.tight),
                  ],
                  Expanded(
                    child: PrimaryButton(
                      label: '保存',
                      onTap: () => Navigator.pop(sheet, draft.trim()),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _fmtTime(DateTime t) {
    final now = DateTime.now();
    final diff = now.difference(t);
    if (diff.inMinutes < 1) return '刚刚';
    if (diff.inHours < 1) return '${diff.inMinutes} 分钟前';
    if (diff.inDays < 1) return '${diff.inHours} 小时前';
    if (diff.inDays < 30) return '${diff.inDays} 天前';
    return '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';
  }

  Future<void> _menu(Bookmark bm) async {
    final act = await showSheet<String>(
      context,
      SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _action('编辑备注', IosIcons.edit_note_rounded, 'note'),
            _action(
              '删除书签',
              IosIcons.delete_outline_rounded,
              'del',
              danger: true,
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    if (act == 'del') {
      final rec = await app.removeBookmark(bm);
      _undoSnack(rec, '已删除书签「${bm.bookName}」');
    } else if (act == 'note') {
      final note = await _editNote(
        title: '书签备注',
        excerpt: '${bm.bookName} · ${bm.chapterName}',
        initial: bm.note,
        hint: '写点什么…',
      );
      if (note == null) return;
      await app.updateBookmarkNote(bm, note);
    } else {
      return;
    }
    if (mounted) setState(() {});
  }

  Widget _action(
    String label,
    IconData icon,
    String value, {
    bool danger = false,
  }) {
    return Pressable(
      onTap: () => Navigator.pop(context, value),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
        child: Row(
          children: [
            Icon(
              icon,
              size: Ios27Sizes.iconLg,
              color: danger ? AppColors.danger : AppColors.inkSoft,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                label,
                style: T.label.copyWith(
                  color: danger ? AppColors.danger : AppColors.ink,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _open(
    String bookId,
    int chapter, {
    int page = 0,
    int? line,
  }) async {
    if (_opening) return;
    final stored = app.shelfItemForId(bookId);
    if (stored == null) {
      _message('这本书已经不在书架里了');
      return;
    }
    _opening = true;
    try {
      // 冷启动时书架只有章节数，不能用空的 chapters 把目标夹到第一章。
      final item = await app.ensureToc(stored);
      if (!mounted) return;
      if (item.chapters.isEmpty) {
        _message('目录暂时无法读取，请在书架刷新目录后重试');
        return;
      }
      if (chapter < 0 || chapter >= item.chapters.length) {
        _message('目录已变更，找不到原来的章节');
        return;
      }
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => item.book.isComic
              ? ComicPage(
                  item: item.copyWith(chapterIndex: chapter, pageIndex: page),
                  startIndex: chapter,
                )
              : ReaderPage(
                  item: item,
                  startIndex: chapter,
                  startPage: page > 0 ? page : null,
                  focusLine: line,
                ),
        ),
      );
      // 阅读期间可能已经取消了书签或编辑过想法。
      if (mounted) setState(() {});
    } catch (_) {
      if (mounted) _message('打开失败，请重试');
    } finally {
      _opening = false;
    }
  }

  void _message(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }
}
