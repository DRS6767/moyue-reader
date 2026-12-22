/// 国产 ROM 的后台保活与通知权限适配。
///
/// 为什么要单独做：Android 原生只提供「通知权限」「电池优化」两个标准开关，
/// 但小米/华为/OPPO/vivo 各自又加了一层「自启动」「后台活动」「省电策略」，
/// 不打开的话前台服务会在锁屏后几分钟被系统杀掉，表现为「朗读读着读着停了」。
/// 这些私有页面没有公开 API，只能按厂商给引导 + 尝试跳转，跳不过去就退回应用详情页。
library;

import 'package:flutter/services.dart';

enum RomFamily { xiaomi, huawei, oppo, vivo, realme, samsung, other }

class RomInfo {
  const RomInfo({
    required this.brand,
    required this.manufacturer,
    required this.model,
    required this.sdk,
    required this.release,
    required this.family,
    required this.romName,
  });

  final String brand;
  final String manufacturer;
  final String model;
  final int sdk;
  final String release;
  final RomFamily family;
  final String romName;

  static const _fallback = RomInfo(
    brand: '',
    manufacturer: '',
    model: '',
    sdk: 0,
    release: '',
    family: RomFamily.other,
    romName: '',
  );

  /// 显示名，例如「小米 · HyperOS 2.0」「OPPO · ColorOS 15」
  String get displayName {
    final vendor = switch (family) {
      RomFamily.xiaomi => '小米 / 红米',
      RomFamily.huawei => '华为 / 荣耀',
      RomFamily.oppo => 'OPPO / 一加',
      RomFamily.vivo => 'vivo / iQOO',
      RomFamily.realme => 'realme',
      RomFamily.samsung => '三星',
      RomFamily.other => _vendorName,
    };
    return romName.isEmpty || romName == vendor ? vendor : '$vendor · $romName';
  }

  /// 非国产机型没有厂商专属属性，Build.MANUFACTURER 在 AOSP / 模拟器上
  /// 可能是空或字面量 "unknown"，这时用型号兜底，别在界面上显示「unknown」。
  String get _vendorName {
    final m = manufacturer.trim();
    final known = m.isNotEmpty && m.toLowerCase() != 'unknown';
    if (known) return m;
    final md = model.trim();
    return md.isEmpty ? '未知机型' : md;
  }

  static Future<RomInfo> detect() async {
    try {
      final r = await _ch.invokeMapMethod<String, dynamic>('deviceInfo');
      if (r == null) return _fallback;
      final fam = switch ((r['romFamily'] ?? '').toString()) {
        'xiaomi' => RomFamily.xiaomi,
        'huawei' => RomFamily.huawei,
        'oppo' => RomFamily.oppo,
        'vivo' => RomFamily.vivo,
        'realme' => RomFamily.realme,
        'samsung' => RomFamily.samsung,
        _ => RomFamily.other,
      };
      return RomInfo(
        brand: (r['brand'] ?? '').toString(),
        manufacturer: (r['manufacturer'] ?? '').toString(),
        model: (r['model'] ?? '').toString(),
        sdk: int.tryParse('${r['sdk']}') ?? 0,
        release: (r['release'] ?? '').toString(),
        family: fam,
        romName: (r['romName'] ?? '').toString(),
      );
    } catch (_) {
      return _fallback;
    }
  }

  static const _ch = MethodChannel('moyue/native');
}

/// 一条保活引导
class GuideStep {
  const GuideStep({required this.title, required this.detail, this.settingKey});

  final String title;
  final String detail;

  /// 可点击跳转的系统页；为空表示只能手动找
  final String? settingKey;
}

/// 按厂商给出差异化的引导文案
class RomGuide {
  const RomGuide(this.rom);

  final RomInfo rom;

  /// 通知相关：所有 ROM 都要先过这一关
  List<GuideStep> get notificationSteps => [
    const GuideStep(
      title: '允许通知',
      detail: '没有通知权限，朗读通知不会显示，锁屏和下拉栏也就没法控制播放。',
      settingKey: 'notifications',
    ),
    if (rom.sdk >= 33)
      const GuideStep(
        title: '允许「悬浮通知」',
        detail: '部分 ROM 把媒体卡片归到悬浮通知里，关掉后控制中心看不到播放器。',
        settingKey: 'notifications',
      ),
  ];

  /// 后台保活：分厂商
  List<GuideStep> get keepAliveSteps => switch (rom.family) {
    RomFamily.xiaomi => const [
      GuideStep(
        title: '省电策略设为「无限制」',
        detail:
            '设置 → 应用设置 → 应用管理 → 耄耋阅读 → 省电策略 → 无限制。'
            '默认的「智能省电」会在锁屏后限制后台，朗读会中断。',
        settingKey: 'battery',
      ),
      GuideStep(
        title: '允许自启动',
        detail:
            '设置 → 应用设置 → 应用管理 → 耄耋阅读 → 自启动。'
            '澎湃OS 里这项在「权限管理」下。',
        settingKey: 'autostart',
      ),
      GuideStep(
        title: '锁屏显示 → 允许后台弹出界面',
        detail:
            '设置 → 应用设置 → 应用管理 → 耄耋阅读 → 其他权限。'
            '澎湃OS 还需要在「通知管理」里把耄耋阅读的通知设为「重要」。',
      ),
    ],
    RomFamily.huawei => const [
      GuideStep(
        title: '应用启动管理 → 手动管理',
        detail:
            '设置 → 应用和服务 → 应用启动管理 → 耄耋阅读 → 关闭「自动管理」，'
            '然后勾选「允许自启动」「允许关联启动」「允许后台活动」。',
        settingKey: 'autostart',
      ),
      GuideStep(
        title: '电池优化 → 不允许优化',
        detail:
            '鸿蒙在「设置 → 电池 → 更多电池设置」里；'
            'EMUI 在「手机管家 → 应用启动管理」。',
        settingKey: 'battery',
      ),
      GuideStep(title: '锁屏清理白名单', detail: '最近任务里下拉耄耋阅读卡片加锁，避免「一键清理」把它清掉。'),
    ],
    RomFamily.oppo || RomFamily.realme => const [
      GuideStep(
        title: '允许后台运行',
        detail:
            '设置 → 应用管理 → 耄耋阅读 → 耗电管理 → 允许后台运行 + 允许自启动。'
            'ColorOS 15 起在「应用 → 自启动管理」里。',
        settingKey: 'autostart',
      ),
      GuideStep(
        title: '关闭「智能省电」对耄耋阅读的限制',
        detail:
            '设置 → 电池 → 更多设置 → 睡眠待机优化 → 关闭；'
            '再把耄耋阅读加入「不优化」列表。',
        settingKey: 'battery',
      ),
      GuideStep(title: '最近任务加锁', detail: '在多任务界面下拉耄耋阅读卡片，出现锁图标即表示不会被一键清理。'),
    ],
    RomFamily.vivo => const [
      GuideStep(
        title: '允许自启动 + 后台运行',
        detail:
            '设置 → 应用与权限 → 权限管理 → 自启动 → 打开耄耋阅读；'
            '再到「设置 → 电池 → 后台耗电管理」把耄耋阅读设为「允许后台高耗电」。',
        settingKey: 'autostart',
      ),
      GuideStep(
        title: '关闭「后台应用刷新」限制',
        detail: 'OriginOS 在「设置 → 电池 → 应用耗电管理」里单独控制每个应用。',
        settingKey: 'battery',
      ),
    ],
    RomFamily.samsung => const [
      GuideStep(
        title: '从「休眠应用」中移除',
        detail: '设置 → 电池 → 后台使用限制 → 休眠应用，确认耄耋阅读不在列表里。',
        settingKey: 'battery',
      ),
    ],
    RomFamily.other => const [
      GuideStep(
        title: '关闭电池优化',
        detail: '设置 → 电池 → 电池优化 → 找到耄耋阅读 → 选择「不优化」。',
        settingKey: 'battery',
      ),
    ],
  };

  /// 本次需要用户处理的项（只列当前确实没打开的）
  Future<List<GuideStep>> pendingSteps() async {
    final out = <GuideStep>[];
    final notif = await RomGuard.notificationsEnabled();
    final battery = await RomGuard.batteryUnrestricted();
    if (!notif) out.addAll(notificationSteps);
    if (!battery) {
      out.addAll(
        keepAliveSteps.where(
          (s) => s.settingKey == 'battery' || s.settingKey == 'autostart',
        ),
      );
    }
    return out;
  }
}

class RomGuard {
  static const _ch = MethodChannel('moyue/native');

  static Future<bool> notificationsEnabled() async {
    try {
      return await _ch.invokeMethod<bool>('notificationsEnabled') ?? true;
    } catch (_) {
      return true;
    }
  }

  static Future<bool> batteryUnrestricted() async {
    try {
      return await _ch.invokeMethod<bool>('batteryUnrestricted') ?? true;
    } catch (_) {
      return true;
    }
  }

  static Future<bool> canDrawOverlays() async {
    try {
      return await _ch.invokeMethod<bool>('canDrawOverlays') ?? true;
    } catch (_) {
      return true;
    }
  }

  /// which: notifications / battery / batteryList / overlay / autostart / tts / details
  static Future<bool> open(String which) async {
    try {
      return await _ch.invokeMethod<bool>('openSetting', {'which': which}) ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// 打开系统「文字转语音」设置：装引擎、选引擎、下载中文语音包都在这里
  static Future<bool> openTtsSettings() => open('tts');
}
