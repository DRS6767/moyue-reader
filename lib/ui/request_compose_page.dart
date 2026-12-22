/// 发求书帖：书名必填，作者 / 补充说明选填，提交到 /v1/request/add。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../core/ios27.dart';
import '../core/theme.dart';
import '../data/renren_api.dart';
import '../data/renren_request.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'renren_account_page.dart';
import 'widgets.dart';

class RequestComposePage extends StatefulWidget {
  const RequestComposePage({super.key, this.initialBook = '', this.initialAuthor = ''});

  final String initialBook;
  final String initialAuthor;

  @override
  State<RequestComposePage> createState() => _RequestComposePageState();
}

class _RequestComposePageState extends State<RequestComposePage> {
  late final TextEditingController _book = TextEditingController(text: widget.initialBook);
  late final TextEditingController _author = TextEditingController(text: widget.initialAuthor);
  final TextEditingController _content = TextEditingController();
  bool _busy = false;
  String _error = '';

  @override
  void dispose() {
    _book.dispose();
    _author.dispose();
    _content.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final name = _book.text.trim();
    if (name.isEmpty) {
      setState(() => _error = '先写书名');
      return;
    }
    // 登录弹层等待期间也先占住发布态，避免连点两次发两条求书帖。
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      final ok = await ensureRenrenLogin(context, hint: '登录后才能发求书帖');
      if (!ok || !mounted) {
        if (mounted && !ok) setState(() => _busy = false);
        return;
      }
      await RenrenRequestApi.instance.add(
        bookName: name,
        author: _author.text.trim(),
        content: _content.text.trim(),
      );
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.toString().replaceFirst('RenrenException: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    const headH = 52.0;
    final topInset = PageChrome.topInsetOf(context, headH);
    final who = RenrenApi.instance.nickname.isEmpty ? '当前账号' : RenrenApi.instance.nickname;
    return PageChrome(
      headerHeight: headH,
      background: AppColors.bg,
      header: Padding(
        padding: const EdgeInsets.fromLTRB(6, 4, 20, 4),
        child: Row(
          children: [
            const NavBack(),
            Expanded(child: Text('发帖求书', style: T.title)),
          ],
        ),
      ),
      content: ListView(
        padding: EdgeInsets.fromLTRB(
          20,
          topInset + 8,
          20,
          24 + MediaQuery.viewInsetsOf(context).bottom,
        ),
                children: [
                  Text('以 $who 发布 · 发出去后书友可以在楼下回帖', style: T.caption),
                  const SizedBox(height: 14),
                  _label('书名'),
                  _field(_book, '想找的那本书叫什么'),
                  const SizedBox(height: 14),
                  _label('作者（选填）'),
                  _field(_author, '知道作者就写上，更好找'),
                  const SizedBox(height: 14),
                  _label('补充说明（选填）'),
                  _field(_content, '在哪看到的、主角叫什么、剧情片段…', lines: 4),
                  if (_error.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Text(_error, style: TextStyle(fontSize: 12.5, color: AppColors.danger)),
                  ],
                  const SizedBox(height: 20),
                  PrimaryButton(
                    label: _busy ? '正在发布…' : '发布求书帖',
                    onTap: _busy ? null : () => unawaited(_submit()),
                  ),
                ],
              ),
    );
  }

  Widget _label(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Text(text, style: T.label),
  );

  Widget _field(TextEditingController ctrl, String hint, {int lines = 1}) {
    return TextField(
      controller: ctrl,
      minLines: lines,
      maxLines: lines == 1 ? 1 : lines,
      maxLength: 200,
      style: T.body,
      decoration: InputDecoration(
        hintText: hint,
        counterText: '',
        isDense: true,
        filled: true,
        fillColor: AppColors.surface,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        border: OutlineInputBorder(
          borderRadius: Ios27Radii.radius(Ios27Radii.md),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: Ios27Radii.radius(Ios27Radii.md),
          borderSide: BorderSide(color: AppColors.line),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: Ios27Radii.radius(Ios27Radii.md),
          borderSide: BorderSide(color: AppColors.accent, width: 1.4),
        ),
      ),
    );
  }
}
