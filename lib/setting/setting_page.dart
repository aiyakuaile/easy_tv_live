import 'package:dpad/dpad.dart';
import 'package:easy_tv_live/router_keys.dart';
import 'package:easy_tv_live/util/app_theme.dart';
import 'package:easy_tv_live/setting/subscribe_page.dart';
import 'package:easy_tv_live/util/env_util.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:easy_tv_live/plugin/plugin_store.dart';
import 'package:easy_tv_live/util/check_version_util.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../generated/l10n.dart';
import '../provider/theme_provider.dart';

/// 设置页：按功能分组的卡片列表。
///
/// 统一规范：
/// - 图标全部 Material `*_outlined` 一套，放在同尺寸圆角底衬里；
/// - 组标题小字灰色，行尾统一 chevron / 开关 / 当前值+chevron；
/// - 竖屏纯触摸；横屏与安卓 TV 整行可遥控聚焦，焦点主题色框+淡主题色底+微放大。
class SettingPage extends StatefulWidget {
  const SettingPage({super.key});

  @override
  State<SettingPage> createState() => _SettingPageState();
}

class _SettingPageState extends State<SettingPage> {
  VersionEntity? _latestVersionEntity = CheckVersionUtil.latestVersionEntity;

  @override
  Widget build(BuildContext context) {
    final theme = context.watch<ThemeProvider>();
    final size = MediaQuery.sizeOf(context);
    // 竖屏触摸；横屏 / 安卓 TV 走遥控焦点。
    final remoteFocus = EnvUtil.isTV() || size.width > size.height;
    // 扫一扫/添加订阅是手机端操作，安卓 TV 不显示
    final showMobileEntries = EnvUtil.isMobile && !EnvUtil.isTV();

    return Scaffold(
      appBar: AppBar(title: Text(S.current.settings)),
      body: Center(
        child: ConstrainedBox(
          // 横屏 / TV 不拉满整屏，居中成列更规整；竖屏自然占满。
          constraints: const BoxConstraints(maxWidth: 720),
          child: ListView(
            padding: EdgeInsets.fromLTRB(remoteFocus ? 32 : 16, 8, remoteFocus ? 32 : 16, 36),
            children: [
              _buildHeader(),
              // 成人开关已移至页面最后单独成组；本组只剩手机入口，
              // TV / 桌面没有这些入口时整组不显示，避免空卡片。
              if (showMobileEntries)
                _SettingGroup(
                  title: '订阅与影视',
                  remoteFocus: remoteFocus,
                  rows: [
                    _SettingRow(
                      icon: Icons.qr_code_scanner_outlined,
                      title: '扫一扫',
                      autofocus: true,
                      onTap: () async {
                        final navigator = Navigator.of(context);
                        final res = await navigator.pushNamed(RouterKeys.settingQrScan);
                        if (!context.mounted || res == null || res == '') return;
                        final uri = Uri.parse(res.toString());
                        if (uri.host.contains('9928')) {
                          launchUrl(uri, mode: LaunchMode.externalApplication);
                          return;
                        }
                        await navigator.push(
                          MaterialPageRoute(
                            builder: (ctx) {
                              return SubScribePage(remoteIp: uri.host, isTV: false);
                            },
                          ),
                        );
                      },
                    ),
                    _SettingRow(
                      icon: Icons.add_circle_outline,
                      title: '添加订阅',
                      onTap: () {
                        Navigator.pushNamed(context, RouterKeys.subScribe);
                      },
                    ),
                  ],
                ),
              _SettingGroup(
                title: '播放',
                remoteFocus: remoteFocus,
                rows: [
                  _SettingRow(
                    icon: Icons.timer_outlined,
                    title: '超时自动切换线路',
                    // 手机入口不显示时（TV / 桌面），首行落焦到这里，不丢焦点。
                    autofocus: !showMobileEntries,
                    subtitle: '超过多少秒未播放则自动切换下一个线路',
                    trailing: _ValueTrailing(label: '${theme.timeoutSwitchLine}s'),
                    onTap: () => _showOptionDialog(
                      context,
                      title: '超时自动切换线路',
                      currentValue: theme.timeoutSwitchLine,
                      options: const [
                        (value: 5, label: '5s'),
                        (value: 10, label: '10s'),
                        (value: 15, label: '15s'),
                        (value: 20, label: '20s'),
                        (value: 30, label: '30s'),
                        (value: 60, label: '60s'),
                      ],
                      onChanged: (value) => context.read<ThemeProvider>().setTimeoutSwitchLine(value),
                    ),
                  ),
                ],
              ),
              _SettingGroup(
                title: '外观',
                remoteFocus: remoteFocus,
                footer: _ThemeColorPicker(
                  remoteFocus: remoteFocus,
                  selectedId: theme.themeColorId,
                  onSelect: (id) => context.read<ThemeProvider>().setThemeColor(id),
                ),
                rows: [
                  _SettingRow(
                    icon: Icons.font_download_outlined,
                    title: '字体',
                    onTap: () {
                      Navigator.pushNamed(context, RouterKeys.settingFont);
                    },
                  ),
                  _SettingRow(
                    icon: Icons.wallpaper_outlined,
                    title: '背景美化',
                    subtitle: '未播放时的屏幕背景,每日更换图片',
                    trailing: _SettingSwitch(value: theme.isBingBg),
                    onTap: () {
                      context.read<ThemeProvider>().setBingBg(!theme.isBingBg);
                    },
                  ),
                ],
              ),
              _SettingGroup(
                title: '网络与高级',
                remoteFocus: remoteFocus,
                rows: [
                  _SettingRow(
                    icon: Icons.settings_remote_outlined,
                    title: '远程配置',
                    onTap: () {
                      Navigator.pushNamed(context, RouterKeys.settingRemote);
                    },
                  ),
                  _SettingRow(
                    icon: Icons.hub_outlined,
                    title: '数据代理',
                    subtitle: 'Github访问受限的用户需开启',
                    trailing: _ValueTrailing(
                      label: switch (theme.useDataValueProxy) {
                        1 => '代理1',
                        2 => '代理2',
                        _ => '关闭',
                      },
                    ),
                    onTap: () => _showOptionDialog(
                      context,
                      title: '数据代理',
                      currentValue: theme.useDataValueProxy,
                      options: const [(value: 0, label: '关闭'), (value: 1, label: '代理1'), (value: 2, label: '代理2')],
                      onChanged: (value) => context.read<ThemeProvider>().setDataValueProxy(value),
                    ),
                  ),
                ],
              ),
              _SettingGroup(
                title: '更新与关于',
                remoteFocus: remoteFocus,
                rows: [
                  _SettingRow(
                    icon: Icons.update_outlined,
                    title: S.current.checkUpdate,
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_latestVersionEntity != null) ...[
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                            decoration: BoxDecoration(color: AppTheme.bright, borderRadius: BorderRadius.circular(30)),
                            child: Text(
                              S.current.newVersion(_latestVersionEntity!.latestVersion!),
                              style: const TextStyle(fontSize: 12, color: Colors.white),
                            ),
                          ),
                          const SizedBox(width: 8),
                        ],
                        const _Chevron(),
                      ],
                    ),
                    onTap: () async {
                      await CheckVersionUtil.checkVersion(context);
                      setState(() {
                        _latestVersionEntity = CheckVersionUtil.latestVersionEntity;
                      });
                    },
                  ),
                  _SettingRow(
                    icon: Icons.download_for_offline_outlined,
                    title: '自动更新',
                    subtitle: '发现新版本将会自动下载并安装',
                    trailing: _SettingSwitch(value: theme.useAutoUpdate),
                    onTap: () {
                      context.read<ThemeProvider>().setAutoUpdate(!theme.useAutoUpdate);
                    },
                  ),
                  _SettingRow(
                    icon: Icons.notifications_off_outlined,
                    title: '更新提示免打扰',
                    subtitle: '开启后,播放页面的更新弹窗将会变成普通的消息提醒',
                    trailing: _SettingSwitch(value: theme.useLightVersionCheck),
                    onTap: () {
                      context.read<ThemeProvider>().setLightVersionCheck(!theme.useLightVersionCheck);
                    },
                  ),
                  _SettingRow(
                    icon: Icons.home_outlined,
                    title: S.current.homePage,
                    onTap: () {
                      CheckVersionUtil.launchBrowserUrl(CheckVersionUtil.homeLink);
                    },
                  ),
                  _SettingRow(
                    icon: Icons.description_outlined,
                    title: S.current.releaseHistory,
                    onTap: () {
                      CheckVersionUtil.launchBrowserUrl(CheckVersionUtil.releaseLink);
                    },
                  ),
                  _SettingRow(
                    icon: Icons.card_giftcard_outlined,
                    title: '赞赏榜',
                    onTap: () {
                      Navigator.pushNamed(context, RouterKeys.settingReward);
                    },
                  ),
                ],
              ),
              // 成人内容单独成组，放页面最后。
              _SettingGroup(
                title: '成人内容',
                remoteFocus: remoteFocus,
                rows: [
                  _SettingRow(
                    icon: Icons.no_adult_content_outlined,
                    title: '显示成人内容源',
                    subtitle: '默认隐藏标记为成人内容的影视源',
                    trailing: _SettingSwitch(value: PluginStore.showMature),
                    onTap: () async {
                      await PluginStore.setShowMature(!PluginStore.showMature);
                      PluginStore.activeNotifier.value++;
                      setState(() {});
                    },
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader() {
    return Column(
      children: [
        const SizedBox(height: 16),
        Image.asset('assets/images/logo.png', width: 80),
        const SizedBox(height: 12),
        Stack(
          clipBehavior: Clip.none,
          children: [
            Text(S.current.appName, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
            Positioned(
              top: 0,
              right: -45,
              child: Text(
                'v${CheckVersionUtil.version}',
                style: TextStyle(fontSize: 12, color: AppTheme.accent, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
      ],
    );
  }

  /// 单选弹窗：整行可点 / 可遥控聚焦，当前值落焦并带选中标记。
  /// 选项值与原下拉完全一致，只是换成大屏友好的整行选择。
  Future<void> _showOptionDialog(
    BuildContext context, {
    required String title,
    required int currentValue,
    required List<({int value, String label})> options,
    required ValueChanged<int> onChanged,
  }) async {
    final size = MediaQuery.sizeOf(context);
    final remoteFocus = EnvUtil.isTV() || size.width > size.height;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          backgroundColor: const Color(0xFF1F242D),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
          contentPadding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
          content: SizedBox(
            width: 320,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final option in options)
                  _OptionRow(
                    label: option.label,
                    selected: option.value == currentValue,
                    remoteFocus: remoteFocus,
                    onTap: () {
                      onChanged(option.value);
                      Navigator.of(dialogContext).pop();
                    },
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 分组：小字灰色组标题 + 一张圆角卡片，行间细分隔线。
class _SettingGroup extends StatelessWidget {
  final String title;
  final bool remoteFocus;
  final List<_SettingRow> rows;

  /// 组内自定义块（如主题色色点选择），渲染在行列表之后。
  final Widget? footer;

  const _SettingGroup({required this.title, required this.remoteFocus, required this.rows, this.footer});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 24, 8, 10),
          child: Text(
            title,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white54, letterSpacing: 1.2),
          ),
        ),
        Container(
          decoration: BoxDecoration(color: const Color(0xFF161A20), borderRadius: BorderRadius.circular(18)),
          padding: const EdgeInsets.all(6),
          child: Column(
            children: [
              for (var i = 0; i < rows.length; i++) ...[
                if (i > 0) const Divider(height: 1, thickness: 1, indent: 70, endIndent: 12, color: Color(0x14FFFFFF)),
                _SettingRowView(row: rows[i], remoteFocus: remoteFocus),
              ],
              if (footer != null) ...[
                if (rows.isNotEmpty) const Divider(height: 1, thickness: 1, indent: 70, endIndent: 12, color: Color(0x14FFFFFF)),
                footer!,
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// 一行设置的描述（纯数据），由 [_SettingRowView] 渲染。
class _SettingRow {
  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final bool autofocus;
  final VoidCallback onTap;

  const _SettingRow({required this.icon, required this.title, this.subtitle, this.trailing, this.autofocus = false, required this.onTap});
}

class _SettingRowView extends StatelessWidget {
  final _SettingRow row;
  final bool remoteFocus;

  const _SettingRowView({required this.row, required this.remoteFocus});

  @override
  Widget build(BuildContext context) {
    Widget content(bool focused, bool pressed) {
      return AnimatedScale(
        scale: pressed ? 0.99 : (focused ? 1.015 : 1.0),
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          constraints: const BoxConstraints(minHeight: 60),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: focused ? AppTheme.accent.withValues(alpha: 0.16) : Colors.transparent,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: focused ? AppTheme.accent : Colors.transparent, width: 2),
          ),
          child: Row(
            children: [
              _IconBadge(icon: row.icon),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(row.title, style: const TextStyle(fontSize: 16, color: Colors.white)),
                    if (row.subtitle != null) ...[
                      const SizedBox(height: 3),
                      Text(row.subtitle!, style: const TextStyle(fontSize: 13, color: Colors.white54)),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 12),
              row.trailing ?? const _Chevron(),
            ],
          ),
        ),
      );
    }

    if (!remoteFocus) {
      // 竖屏纯触摸：水波纹反馈，不引入遥控焦点框。
      return InkWell(onTap: row.onTap, canRequestFocus: false, borderRadius: BorderRadius.circular(13), child: content(false, false));
    }
    return DpadFocusable(
      autofocus: row.autofocus,
      // 触摸走内层 InkWell，避免一次点击触发两次；开关/值等子件不单独占焦点。
      tapToSelect: false,
      onSelect: row.onTap,
      builder: (context, state, child) => InkWell(
        onTap: row.onTap,
        canRequestFocus: false,
        borderRadius: BorderRadius.circular(13),
        child: content(state.focused, state.pressed),
      ),
      child: content(false, false),
    );
  }
}

/// 统一图标底衬：同尺寸、同圆角、主题色淡底 + 主题色 outlined 图标。
class _IconBadge extends StatelessWidget {
  final IconData icon;

  const _IconBadge({required this.icon});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(color: AppTheme.accent.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(12)),
      child: Icon(icon, size: 22, color: AppTheme.accent),
    );
  }
}

/// 统一行尾箭头。
class _Chevron extends StatelessWidget {
  const _Chevron();

  @override
  Widget build(BuildContext context) {
    return const Icon(Icons.chevron_right, size: 22, color: Colors.white38);
  }
}

/// 统一开关样式；整行点击/确认切换，开关本身不单独占焦点。
class _SettingSwitch extends StatelessWidget {
  final bool value;

  const _SettingSwitch({required this.value});

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: Switch(
        value: value,
        onChanged: (_) {},
        activeTrackColor: AppTheme.bright,
        activeThumbColor: Colors.white,
        inactiveTrackColor: Colors.white24,
        inactiveThumbColor: Colors.white70,
        trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
      ),
    );
  }
}

/// 统一「当前值 + 箭头」行尾（原下拉项）。
class _ValueTrailing extends StatelessWidget {
  final String label;

  const _ValueTrailing({required this.label});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label, style: const TextStyle(fontSize: 15, color: Colors.white70)),
        const SizedBox(width: 4),
        const _Chevron(),
      ],
    );
  }
}

/// 单选弹窗里的一行：选中为主题色字 + 实心圈标记，遥控焦点同样主题色框高亮。
class _OptionRow extends StatelessWidget {
  final String label;
  final bool selected;
  final bool remoteFocus;
  final VoidCallback onTap;

  const _OptionRow({required this.label, required this.selected, required this.remoteFocus, required this.onTap});

  @override
  Widget build(BuildContext context) {
    Widget content(bool focused, bool pressed) {
      return AnimatedScale(
        scale: pressed ? 0.98 : (focused ? 1.02 : 1.0),
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          constraints: const BoxConstraints(minHeight: 52),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: focused ? AppTheme.accent.withValues(alpha: 0.16) : Colors.transparent,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: focused ? AppTheme.accent : Colors.transparent, width: 2),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 16,
                    color: selected ? AppTheme.accent : Colors.white,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
                  ),
                ),
              ),
              Icon(
                selected ? Icons.radio_button_checked_outlined : Icons.radio_button_unchecked_outlined,
                size: 22,
                color: selected ? AppTheme.accent : Colors.white38,
              ),
            ],
          ),
        ),
      );
    }

    if (!remoteFocus) {
      return InkWell(onTap: onTap, canRequestFocus: false, borderRadius: BorderRadius.circular(13), child: content(false, false));
    }
    return DpadFocusable(
      autofocus: selected,
      tapToSelect: false,
      onSelect: onTap,
      builder: (context, state, child) => InkWell(
        onTap: onTap,
        canRequestFocus: false,
        borderRadius: BorderRadius.circular(13),
        child: content(state.focused, state.pressed),
      ),
      child: content(false, false),
    );
  }
}

/// 主题色选择：色点横排，选中打勾 + 白描边；横屏/安卓 TV 每点可遥控聚焦，
/// 确认即切换并持久化（整应用即时跟随，不用重启），竖屏点按。
class _ThemeColorPicker extends StatelessWidget {
  final bool remoteFocus;
  final String selectedId;
  final ValueChanged<String> onSelect;

  const _ThemeColorPicker({required this.remoteFocus, required this.selectedId, required this.onSelect});

  @override
  Widget build(BuildContext context) {
    final selected = AppTheme.byId(selectedId);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const _IconBadge(icon: Icons.palette_outlined),
              const SizedBox(width: 14),
              const Expanded(
                child: Text('主题色', style: TextStyle(fontSize: 16, color: Colors.white)),
              ),
              Text(selected.name, style: const TextStyle(fontSize: 15, color: Colors.white70)),
              const SizedBox(width: 4),
            ],
          ),
          const SizedBox(height: 14),
          Padding(
            padding: const EdgeInsets.only(left: 54),
            child: Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                for (final color in AppTheme.colors)
                  _ThemeColorDot(
                    color: color,
                    selected: color.id == selectedId,
                    remoteFocus: remoteFocus,
                    onSelect: () => onSelect(color.id),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 单个主题色点：实心档填充（白勾可读），选中白描边+打勾，
/// 遥控聚焦时白圈放大，和设置行焦点语言一致。
class _ThemeColorDot extends StatelessWidget {
  final AppThemeColor color;
  final bool selected;
  final bool remoteFocus;
  final VoidCallback onSelect;

  const _ThemeColorDot({required this.color, required this.selected, required this.remoteFocus, required this.onSelect});

  @override
  Widget build(BuildContext context) {
    Widget dot(bool focused, bool pressed) {
      final size = remoteFocus ? 42.0 : 38.0;
      return AnimatedScale(
        scale: pressed ? 0.92 : (focused ? 1.15 : 1.0),
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: color.bright,
            shape: BoxShape.circle,
            border: Border.all(color: focused || selected ? Colors.white : Colors.white24, width: focused ? 3 : (selected ? 2.5 : 1)),
            boxShadow: focused ? [BoxShadow(color: color.accent.withValues(alpha: 0.55), blurRadius: 14)] : null,
          ),
          child: selected ? const Icon(Icons.check, size: 22, color: Colors.white) : null,
        ),
      );
    }

    final semantics = Semantics(
      button: true,
      selected: selected,
      label: '主题色 ${color.name}',
      child: Tooltip(message: color.name, child: dot(false, false)),
    );
    if (!remoteFocus) {
      return InkWell(onTap: onSelect, canRequestFocus: false, customBorder: const CircleBorder(), child: semantics);
    }
    return DpadFocusable(
      semanticLabel: '主题色 ${color.name}',
      tapToSelect: false,
      onSelect: onSelect,
      builder: (context, state, child) =>
          InkWell(onTap: onSelect, canRequestFocus: false, customBorder: const CircleBorder(), child: dot(state.focused, state.pressed)),
      child: semantics,
    );
  }
}
