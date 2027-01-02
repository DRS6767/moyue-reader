/// 我的书单：自建合集列表 / 合集内书籍网格 / 「加入书单」弹层。
///
/// 入口：设置页「我的书单」、详情页头部「书单」、书架长按菜单「加入书单…」。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../core/ios27.dart';
import '../core/theme.dart';
import '../data/book_collections.dart';
import '../data/models.dart';
import 'detail_page.dart';
import 'ios27/components.dart';
import 'ios27/icons.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'widgets.dart';

/// 弹出一个输入框，返回非空书单名；取消返回 null。
///
/// 输入框必须由 StatefulWidget 持有 controller：以前把 controller 建在
/// `Builder` 的 builder 里，键盘弹出/收起会让 MediaQuery.viewInsets 变化，
/// builder 重建时直接新建一个空 controller，用户刚打的字会被清空，controller
/// 也永远不会 dispose。
Future<String?> _askName(
  BuildContext context, {
  required String title,
  String initial = '',
  String hint = '书单名，比如：待读',
}) {
  return showSheet<String>(
    context,
    _NameSheet(title: title, initial: initial, hint: hint),
  );
}

class _NameSheet extends StatefulWidget {
  const _NameSheet({
    required this.title,
    required this.initial,
    required this.hint,
  });

  final String title;
  final String initial;
  final String hint;

  @override
  State<_NameSheet> createState() => _NameSheetState();
}

class _NameSheetState extends State<_NameSheet> {
  late final TextEditingController _ctrl = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    // 键盘避让由 GlassSheetSurface 统一处理（底部留白 = max(键盘, 手势条) + 8），
    // 这里再叠加 viewInsets 会把内容顶出玻璃面板、按钮被裁掉。
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.title, style: T.section),
          const SizedBox(height: 12),
          TextField(
            controller: _ctrl,
            autofocus: true,
            maxLength: 20,
            style: T.body,
            decoration: InputDecoration(
              hintText: widget.hint,
              counterText: '',
              isDense: true,
              filled: true,
              fillColor: AppColors.surfaceAlt,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 12,
              ),
              border: ShapedInputBorder(
                shape: Ios27Radii.shape(Ios27Radii.md),
                borderSide: BorderSide.none,
              ),
            ),
            onSubmitted: (v) {
              final n = v.trim();
              if (n.isNotEmpty) Navigator.of(context).pop(n);
            },
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              GhostButton(
                label: '取消',
                dense: true,
                onTap: () => Navigator.of(context).pop(),
              ),
              const SizedBox(width: 10),
              PrimaryButton(
                label: '确定',
                dense: true,
                onTap: () {
                  final n = _ctrl.text.trim();
                  if (n.isNotEmpty) Navigator.of(context).pop(n);
                },
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 我的书单列表页。
class CollectionsPage extends StatelessWidget {
  const CollectionsPage({super.key});

  Future<void> _create(BuildContext context) async {
    final name = await _askName(context, title: '新建书单');
    if (name == null) return;
    await BookCollections.instance.create(name);
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    const headH = 52.0;
    final topInset = PageChrome.topInsetOf(context, headH);
    return PageChrome(
      headerHeight: headH,
      background: AppColors.bg,
      header: Padding(
        padding: const EdgeInsets.fromLTRB(6, 4, 16, 4),
        child: Row(
          children: [
            const NavBack(),
            const SizedBox(width: 4),
            Expanded(child: Text('我的书单', style: T.title)),
            IosPressable(
              onTap: () => _create(context),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 6,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      IosIcons.add_rounded,
                      size: 16,
                      color: AppColors.accent,
                    ),
                    const SizedBox(width: 2),
                    Text(
                      '新建',
                      style: T.label.copyWith(color: AppColors.accent),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
      content: AnimatedBuilder(
        animation: BookCollections.instance,
        builder: (context, _) {
          final all = BookCollections.instance.all;
          if (all.isEmpty) {
            return Padding(
              padding: EdgeInsets.only(top: topInset),
              child: EmptyHint(
                icon: IosIcons.collections_bookmark_rounded,
                title: '还没有书单',
                hint: '把想一起收着的书放进书单，\n比如「待读」「神作安利」「某个作者全部」。',
                action: GhostButton(
                  label: '新建书单',
                  dense: true,
                  onTap: () => _create(context),
                ),
              ),
            );
          }
          return ListView.separated(
            padding: EdgeInsets.fromLTRB(20, topInset + 4, 20, 28),
            itemCount: all.length,
            separatorBuilder: (_, _) => const SizedBox(height: 12),
            itemBuilder: (context, i) => _CollectionCard(
              key: ValueKey(all[i].id),
              collection: all[i],
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => CollectionDetailPage(id: all[i].id),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _CollectionCard extends StatelessWidget {
  const _CollectionCard({super.key, required this.collection, required this.onTap});

  final BookCollection collection;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    final books = collection.books.take(4).toList();
    return Pressable(
      onTap: onTap,
      scale: 0.99,
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 14, 14, 14),
        decoration: ShapeDecoration(
          color: AppColors.surface,
          shape: Ios27Radii.shape(Ios27Radii.lg).copyWith(side: BorderSide(color: AppColors.line)),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    collection.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: T.section,
                  ),
                  const SizedBox(height: 4),
                  Text('书单 · ${collection.count} 本', style: T.caption),
                  const SizedBox(height: 10),
                  if (books.isEmpty)
                    Text(
                      '还没有书，在书详情页点「书单」加进来',
                      style: T.caption,
                    )
                  else
                    SizedBox(
                      height: 58,
                      child: Row(
                        children: [
                          for (final b in books)
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: Cover(
                  radius: Ios27Radii.inner(Ios27Radii.lg, 17),
                                url: b.coverUrl,
                                title: b.name,
                                width: 40,
                                height: 58,
                                referer: b.sourceUrl,
                              ),
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Icon(
              IosIcons.chevron_right_rounded,
              size: 18,
              color: AppColors.inkFaint,
            ),
          ],
        ),
      ),
    );
  }
}

/// 单个书单里的书。
class CollectionDetailPage extends StatelessWidget {
  const CollectionDetailPage({super.key, required this.id});

  final String id;

  Future<void> _manage(BuildContext context, BookCollection c) async {
    final act = await showSheet<String>(
      context,
      Builder(
        builder: (sheet) {
          ThemeScope.watch(sheet);
          return Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(c.name, style: T.section, maxLines: 1, overflow: TextOverflow.ellipsis),
                const SizedBox(height: 12),
                _sheetRow(
                  sheet,
                  IosIcons.chevron_right_rounded,
                  '重命名',
                  () => Navigator.of(sheet).pop('rename'),
                ),
                const SizedBox(height: 8),
                _sheetRow(
                  sheet,
                  IosIcons.cleaning_services_outlined,
                  '删除这个书单',
                  () => Navigator.of(sheet).pop('delete'),
                  danger: true,
                ),
              ],
            ),
          );
        },
      ),
    );
    if (act == null || !context.mounted) return;
    if (act == 'rename') {
      final name = await _askName(context, title: '重命名单', initial: c.name);
      if (name != null) await BookCollections.instance.rename(id, name);
    } else if (act == 'delete') {
      await BookCollections.instance.remove(id);
      if (context.mounted) Navigator.of(context).maybePop();
    }
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    const headH = 80.0;
    final topInset = PageChrome.topInsetOf(context, headH);
    return AnimatedBuilder(
      animation: BookCollections.instance,
      builder: (context, _) {
        final c = BookCollections.instance.byId(id);
        final header = Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 4, 12, 4),
              child: Row(
                children: [
                  const NavBack(),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      c?.name ?? '书单',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: T.title,
                    ),
                  ),
                  if (c != null)
                    IosPressable(
                      onTap: () => _manage(context, c),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 6,
                        ),
                        child: Text('管理', style: T.label),
                      ),
                    ),
                ],
              ),
            ),
            if (c != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text('共 ${c.count} 本 · 长按可移出书单', style: T.caption),
                ),
              ),
          ],
        );
        if (c == null) {
          return PageChrome(
            headerHeight: 52,
            background: AppColors.bg,
            header: header,
            content: Padding(
              padding: EdgeInsets.only(top: PageChrome.topInsetOf(context, 52)),
              child: Center(child: Text('这个书单已经不在了', style: T.caption)),
            ),
          );
        }
        return PageChrome(
          headerHeight: headH,
          background: AppColors.bg,
          header: header,
          content: c.books.isEmpty
              ? Padding(
                  padding: EdgeInsets.only(top: topInset),
                  child: EmptyHint(
                    icon: IosIcons.bookmark_border_rounded,
                    title: '书单还是空的',
                    hint: '在任意一本书的详情页点「书单」，\n把书加进这个书单。',
                  ),
                )
              : CustomScrollView(
                  slivers: [
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                        20,
                        topInset + 2,
                        20,
                        MediaQuery.paddingOf(context).bottom + 28,
                      ),
                      sliver: SliverLayoutBuilder(
                        builder: (context, constraints) {
                          final w = constraints.crossAxisExtent;
                          final cols = w >= 640 ? 5 : 3;
                          final cell = (w - (cols - 1) * 12) / cols;
                          return SliverGrid(
                            gridDelegate:
                                SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: cols,
                                  mainAxisSpacing: 16,
                                  crossAxisSpacing: 12,
                                  // 封面 3:4 + 两行书名。
                                  mainAxisExtent: cell * 4 / 3 + 40,
                                ),
                            delegate: SliverChildBuilderDelegate(
                              (context, i) => _CollectionBookTile(
                                book: c.books[i],
                                onRemove: () => _confirmRemove(
                                  context,
                                  c,
                                  c.books[i],
                                ),
                              ),
                              childCount: c.books.length,
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
        );
      },
    );
  }

  Future<void> _confirmRemove(
    BuildContext context,
    BookCollection c,
    Book b,
  ) async {
    final ok = await showSheet<bool>(
      context,
      Builder(
        builder: (sheet) {
          ThemeScope.watch(sheet);
          return Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('移出书单？', style: T.section),
                const SizedBox(height: 6),
                Text('把《${b.name}》从「${c.name}」里拿掉，书本身不受影响。', style: T.caption),
                const SizedBox(height: 14),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    GhostButton(
                      label: '取消',
                      dense: true,
                      onTap: () => Navigator.of(sheet).pop(false),
                    ),
                    const SizedBox(width: 10),
                    PrimaryButton(
                      label: '移出',
                      dense: true,
                      onTap: () => Navigator.of(sheet).pop(true),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
    if (ok == true) await BookCollections.instance.removeBook(c.id, b.id);
  }
}

class _CollectionBookTile extends StatelessWidget {
  const _CollectionBookTile({required this.book, required this.onRemove});

  final Book book;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        final h = c.maxWidth * 4 / 3;
        final tag = 'book-cover:${book.id}';
        return Pressable(
          onTap: () {
            unawaited(
              prefetchHeroCover(context, book.coverUrl, kBookDetailCoverWidth),
            );
            Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => DetailPage(book: book)),
            );
          },
          onLongPress: onRemove,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Hero(
                tag: tag,
                flightShuttleBuilder: heroFlightCover,
                createRectTween: heroCoverRectTween(tag),
                child: Cover(
                  url: book.coverUrl,
                  title: book.name,
                  width: c.maxWidth,
                  height: h,
                  referer: book.sourceUrl,
                ),
              ),
              const SizedBox(height: 5),
              Text(
                book.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, height: 1.25),
              ),
            ],
          ),
        );
      },
    );
  }
}

Widget _sheetRow(
  BuildContext sheet,
  IconData icon,
  String label,
  VoidCallback onTap, {
  bool danger = false,
}) {
  ThemeScope.watch(sheet);
  final color = danger ? AppColors.accent : AppColors.ink;
  return Pressable(
    onTap: onTap,
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      decoration: ShapeDecoration(
        color: AppColors.surfaceAlt,
        shape: Ios27Radii.shape(Ios27Radii.md),
      ),
      child: Row(
        children: [
          IosIcon(icon, size: 18, color: color),
          const SizedBox(width: 10),
          Expanded(child: Text(label, style: T.body.copyWith(color: color))),
        ],
      ),
    ),
  );
}

/// 详情页/书架弹出「加入书单」：列出自建书单，点一下即加入；也可现场新建。
Future<void> showAddToCollectionSheet(BuildContext context, Book book) async {
  final picked = await showSheet<String>(
    context,
    Builder(
      builder: (sheet) {
        final svc = BookCollections.instance;
        return AnimatedBuilder(
          animation: svc,
          builder: (context, _) {
            ThemeScope.watch(context);
            final all = svc.all;
            final mine = svc.containing(book).map((c) => c.id).toSet();
            return Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('加入书单', style: T.section),
                  const SizedBox(height: 4),
                  Text(
                    '《${book.name}》',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: T.caption,
                  ),
                  const SizedBox(height: 12),
                  if (all.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Text('还没有书单，先新建一个。', style: T.caption),
                    )
                  else
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 300),
                      child: SingleChildScrollView(
                        child: Column(
                          children: [
                            for (final c in all) ...[
                              Pressable(
                                onTap: () => Navigator.of(sheet).pop(
                                  mine.contains(c.id) ? '-${c.id}' : '+${c.id}',
                                ),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 12,
                                  ),
                                  decoration: BoxDecoration(
                                    color: mine.contains(c.id)
                                        ? AppColors.accentSoft
                                        : AppColors.surfaceAlt,
                                    borderRadius:
                                        Ios27Radii.radius(Ios27Radii.md),
                                  ),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          c.name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: T.body,
                                        ),
                                      ),
                                      Text(
                                        mine.contains(c.id)
                                            ? '已加入 · 点一下移出'
                                            : '${c.count} 本',
                                        style: T.caption.copyWith(
                                          color: mine.contains(c.id)
                                              ? AppColors.accent
                                              : AppColors.inkSoft,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(height: 8),
                            ],
                          ],
                        ),
                      ),
                    ),
                  const SizedBox(height: 4),
                  Pressable(
                    onTap: () => Navigator.of(sheet).pop('new'),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                      decoration: ShapeDecoration(
                        shape: Ios27Radii.shape(Ios27Radii.md).copyWith(side: BorderSide(color: AppColors.line)),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            IosIcons.add_rounded,
                            size: 16,
                            color: AppColors.accent,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            '新建书单…',
                            style: T.body.copyWith(color: AppColors.accent),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    ),
  );
  if (picked == null || !context.mounted) return;
  final svc = BookCollections.instance;
  if (picked == 'new') {
    final name = await _askName(context, title: '新建书单并加入', hint: '比如：待读');
    if (name == null) return;
    final c = await svc.create(name, initial: [book]);
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('已加入「${c.name}」')));
    }
    return;
  }
  final plus = picked.startsWith('+');
  final id = picked.substring(1);
  final c = svc.byId(id);
  if (c == null) return;
  if (plus) {
    await svc.addBook(id, book);
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('已加入「${c.name}」')));
    }
  } else {
    await svc.removeBook(id, book.id);
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('已从「${c.name}」移出')));
    }
  }
}
