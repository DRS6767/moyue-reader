/// 读取统一书城需要的各平台登录态（番茄 / 文库 / 人人 / SF / 刺猬猫）。
///
/// 单独成文件，避免书城页与文库页各自复制一套状态读取；所有步骤都容错，
/// 单个平台读取失败只影响该平台的状态文案，不影响书源列表。
library;

import 'dart:io';

import '../core/native.dart';
import '../data/ciweimao_api.dart';
import '../data/fanqie_store_api.dart';
import '../data/renren_api.dart';
import '../data/sf_app_api.dart';
import '../main.dart';
import 'bookstore_sources.dart';

Future<BookstoreAuthState> loadBookstoreAuthState() async {
  var fanqie = false;
  try {
    final dir = await Native.filesDir();
    final api = FanqieStoreApi(
      accountFile: File('$dir${Platform.pathSeparator}fanqie_account.json'),
    );
    try {
      fanqie = await api.restoreSession();
    } finally {
      api.close();
    }
  } catch (_) {}

  var wenkuLoggedIn = false;
  try {
    wenkuLoggedIn = await wenku.session.checkLoggedIn();
    if (!wenkuLoggedIn) wenkuLoggedIn = wenku.session.hasSession;
  } catch (_) {}

  var renren = false;
  try {
    renren = RenrenApi.instance.loggedIn;
  } catch (_) {}

  var sf = false;
  try {
    sf = SfApi.instance.session != null;
  } catch (_) {}

  var cwm = false;
  try {
    cwm = CwmApi.instance.session != null;
  } catch (_) {}

  return BookstoreAuthState(
    fanqieLoggedIn: fanqie,
    wenkuLoggedIn: wenkuLoggedIn,
    renrenLoggedIn: renren,
    sfLoggedIn: sf,
    cwmLoggedIn: cwm,
  );
}