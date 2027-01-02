/// 后台朗读的权限自检与分厂商引导。
///
/// 用户看到的典型症状是「锁屏几分钟后朗读就停了」「通知栏没有播放器」，
/// 成因几乎都是 ROM 的省电策略或通知权限，而不是代码问题。
/// 这一页把当前状态摊开，并给出该机型对应的具体路径。
library;

import 'package:moyue_reader/core/ios27.dart';
import 'package:moyue_reader/ui/ios27/icons.dart';

import 'package:flutter/material.dart';

import '../core/theme.dart';
import '../tts/rom_guard.dart';
import 'motion/stagger.dart';
import 'ios27/page_chrome.dart';
import 'ios27/tablet.dart';
import 'widgets.dart';

class RomSetupPage extends StatefulWidget {
  const RomSetupPage({super.key});

  @override
  State<RomSetupPage> createState() => _RomSetupPageState();
}

class _RomSetupPageState extends State<RomSetupPage> {
  RomInfo? _rom;
  bool _notif = true;
  bool _battery = true;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    final rom = await RomInfo.detect();
    final n = await RomGuard.notificationsEnabled();
    final b = await RomGuard.batteryUnrestricted();
    if (!mounted) return;
    setState(() {
      _rom = rom;
      _notif = n;
      _battery = b;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    ThemeScope.watch(context);
    const headH = 52.0;
    return PageChrome(
      headerHeight: headH,
      background: AppColors.bg,
      header: Padding(
        padding: const EdgeInsets.fromLTRB(6, 4, 16, 4),
        child: Row(
          children: [
            const NavBack(),
            const SizedBox(width: 4),
            Text('后台播放设置', style: T.title),
          ],
        ),
      ),
      content: Builder(
        builder: (context) {
          final topInset = PageChrome.topInsetOf(context, headH);
          return _loading
              ? Padding(
                  padding: EdgeInsets.only(top: topInset),
                  child: const Center(
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                )
              : _content(topInset);
        },
      ),
    );
  }

  Widget _content(double topInset) {
    final rom = _rom!;
    final guide = RomGuide(rom);
    return ListView(
      padding: EdgeInsets.fromLTRB(16, topInset + 8, 16, 30),
      children: [
        // 【v1.32.0 错峰入场】机型卡 → 状态卡 → 步骤卡 → FAQ，依次落位。
        StaggerItem(
          index: 0,
          group: 'rom-setup',
          track: false,
          child: _deviceCard(rom),
        ),
        const SizedBox(height: 14),
        StaggerItem(
          index: 1,
          group: 'rom-setup',
          track: false,
          child: _statusCard(),
        ),
        const SizedBox(height: 20),
        Text('这个机型要开哪些开关', style: T.section),
        const SizedBox(height: 4),
        Text(
          '按顺序点进去打开即可。跳不过去的页面，说明该 ROM 把这个入口藏得更深，'
          '按下面写的路径手动找。',
          style: TextStyle(
            fontSize: 12.2,
            height: 1.6,
            color: AppColors.inkSoft,
          ),
        ),
        const SizedBox(height: 12),
        // 通知优先，因为没有通知就没有锁屏控制
        ...<Widget>[
          for (var i = 0; i < guide.notificationSteps.length; i++)
            StaggerItem.maybe(
              index: i + 2,
              group: 'rom-setup',
              track: false,
              child: _stepCard(guide.notificationSteps[i], !_notif),
            ),
          for (var i = 0; i < guide.keepAliveSteps.length; i++)
            StaggerItem.maybe(
              index: i + 2 + guide.notificationSteps.length,
              group: 'rom-setup',
              track: false,
              child: _stepCard(guide.keepAliveSteps[i], !_battery),
            ),
        ],
        const SizedBox(height: 22),
        StaggerItem(index: 9, group: 'rom-setup', track: false, child: _faq()),
        const SizedBox(height: 22),
        Text(
          '设置改完后回到这里点「重新检查」，两项都变成「已允许」就说明配置好了。',
          style: TextStyle(
            fontSize: 12,
            height: 1.65,
            color: AppColors.inkSoft,
          ),
        ),
      ],
    );
  }

  Widget _deviceCard(RomInfo rom) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(15),
      decoration: ShapeDecoration(
        color: AppColors.surface,
        shape: Ios27Radii.shape(Ios27Radii.md),
      ),
      child: Row(
        children: [
          Icon(IosIcons.smartphone_rounded, size: 22, color: AppColors.inkSoft),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  rom.displayName,
                  style: const TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '${rom.model} · Android ${rom.release}（API ${rom.sdk}）',
                  style: T.caption,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusCard() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(15),
      decoration: ShapeDecoration(
        color: AppColors.surface,
        shape: Ios27Radii.shape(Ios27Radii.md),
      ),
      child: Column(
        children: [
          _statusRow('通知权限', _notif, 'notifications'),
          const SizedBox(height: 12),
          Divider(height: 1, color: AppColors.line),
          const SizedBox(height: 12),
          _statusRow('电池不优化', _battery, 'battery'),
          const SizedBox(height: 14),
          GhostButton(label: '重新检查', onTap: _check),
        ],
      ),
    );
  }

  Widget _statusRow(String label, bool ok, String setting) {
    return Row(
      children: [
        Icon(
          ok ? IosIcons.check_circle_rounded : IosIcons.error_outline_rounded,
          size: 17,
          color: ok ? AppColors.accent : AppColors.danger,
        ),
        const SizedBox(width: 8),
        Text(label, style: const TextStyle(fontSize: 13.5)),
        const Spacer(),
        Text(
          ok ? '已允许' : '未允许',
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w500,
            color: ok ? AppColors.accent : AppColors.danger,
          ),
        ),
        if (!ok) ...[
          const SizedBox(width: 8),
          Pressable(
            onTap: () async {
              await RomGuard.open(setting);
              // 从系统设置返回后稍等再刷新，避免读到旧值
              await Future<void>.delayed(const Duration(milliseconds: 600));
              await _check();
            },
            child: Text(
              '去开启',
              style: TextStyle(
                fontSize: 12.5,
                color: AppColors.accent,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _stepCard(GuideStep s, bool highlight) {
    return Container(
      margin: const EdgeInsets.only(bottom: 9),
      padding: const EdgeInsets.all(13),
      decoration: ShapeDecoration(
        color: AppColors.surface,
        shape: Ios27Radii.shape(Ios27Radii.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  s.title,
                  style: const TextStyle(
                    fontSize: 13.8,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (s.settingKey != null)
                Pressable(
                  onTap: () => RomGuard.open(s.settingKey!),
                  scale: 0.95,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: ShapeDecoration(
                      color: AppColors.accentSoft,
                      shape: Ios27Radii.shape(Ios27Radii.inner(Ios27Radii.md, 13)),
                    ),
                    child: Text(
                      '去设置',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: AppColors.accent,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            s.detail,
            style: TextStyle(
              fontSize: 12.2,
              height: 1.7,
              color: AppColors.inkSoft,
            ),
          ),
        ],
      ),
    );
  }

  Widget _faq() {
    const items = [
      (
        '锁屏后读几分钟就停了',
        'ROM 把前台服务当成「后台耗电」杀掉了。把省电策略改成「无限制」，'
            '并在最近任务里给耄耋阅读加锁。小米的「超级省电」、华为的「应用启动管理」是重灾区。',
      ),
      (
        '通知栏看不到播放器',
        '先确认通知权限开了；再看系统「媒体」通知是否被归类折叠。'
            '小米澎湃OS 需要把耄耋阅读通知设为「重要」，vivo 需要关闭「通知折叠」。',
      ),
      (
        '控制中心没有媒体卡片',
        '卡片由系统媒体会话生成，需要至少播放一次才会出现。'
            '如果播放过仍没有，检查是否被「专注模式 / 免打扰」屏蔽了媒体。',
      ),
      (
        '耳机按键没反应',
        'Android 12 以上蓝牙控制需要「附近设备」权限。'
            '首次连接蓝牙耳机时请允许，否则只能控制音量。',
      ),
      (
        '完全没有声音',
        '说明系统里没有中文语音引擎。到「设置 → 无障碍 → 文字转语音」'
            '选择或安装一个引擎（华为/小米/讯飞一般自带）。',
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('常见问题', style: T.section),
        const SizedBox(height: 10),
        for (final it in items)
          Container(
            margin: const EdgeInsets.only(bottom: 9),
            padding: const EdgeInsets.all(13),
            decoration: ShapeDecoration(
              color: AppColors.surface,
              shape: Ios27Radii.shape(Ios27Radii.md),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  it.$1,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  it.$2,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.7,
                    color: AppColors.inkSoft,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
