import 'dart:async';

import 'package:dpad/dpad.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../setting/setting_pane_style.dart';
import '../util/app_theme.dart';
import '../util/env_util.dart';
import '../util/log_util.dart';
import '../widget/app_focusable.dart';
import '../widget/app_loading.dart';
import '../widget/app_toast.dart';
import 'plugin_host.dart';
import 'plugin_models.dart';
import 'plugin_store.dart';

/// 插件设置 / 登录 / 操作表单页（HPP 1.0）。
///
/// 三个来源、同一套字段渲染：
/// - 设置：meta.settings 静态声明（text/password/switch/number/select），
///   保存写回 [PluginStore]，插件经 hg.settings 读取；保存后宿主重建插件。
/// - 登录：auth 能力 getMethods 给登录方式与表单，submit 提交，
///   {status:next} 多步表单（验证码等）合并已填值再提交，
///   {status:ok} 返回 UserProfile。令牌由插件自己存 hg.storage/Cookie，
///   宿主不保存用户输入的密码。
/// - 操作：ui 能力 getActions 给动作与表单，submit 同理多步。
///
/// auth/ui 表单字段 type：text/password/email/number/otp/select/hidden/captcha，
/// 提交值恒为字符串到字符串的 Map。
/// 文案中英双语小 helper 硬编码（与模型配置页同一套路），待补 l10n 时统一迁。
class PluginFormPage extends StatefulWidget {
  final PluginSourceInfo info;

  const PluginFormPage({super.key, required this.info});

  @override
  State<PluginFormPage> createState() => _PluginFormPageState();
}

class _PluginFormPageState extends State<PluginFormPage> {
  bool get _zh => Localizations.localeOf(context).languageCode == 'zh';
  String _t(String zh, String en) => _zh ? zh : en;

  bool _loading = true;
  String? _loadError;
  PluginMeta? _meta;
  PluginRuntime? _runtime;

  // 设置段草稿：文本类走 controller，开关/下拉走值表。
  List<_Field> _settingFields = const [];
  final Map<String, TextEditingController> _settingControllers = {};
  final Map<String, bool> _settingSwitches = {};
  final Map<String, String?> _settingSelects = {};
  final Map<String, bool> _obscure = {};
  bool _savingSettings = false;

  // 登录段。
  List<_Method> _authMethods = const [];
  String _registerUrl = '';
  Map<String, dynamic>? _profile;
  String? _selectedMethodId;
  final _FormDraft _authDraft = _FormDraft();
  Map<String, String> _authAccumulated = {};
  bool _authBusy = false;
  String? _authError;

  // 操作段（ui 能力）。
  List<_Method> _uiActions = const [];
  String? _selectedActionId;
  final _FormDraft _uiDraft = _FormDraft();
  Map<String, String> _uiAccumulated = {};
  bool _uiBusy = false;
  String? _uiError;

  bool get _hasAuth => _runtime?.hasCapability('auth') ?? false;
  bool get _hasUi => _runtime?.hasCapability('ui') ?? false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    for (final controller in _settingControllers.values) {
      controller.dispose();
    }
    _authDraft.dispose();
    _uiDraft.dispose();
    _runtime?.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final source = await PluginStore.loadPluginSource(widget.info);
      final meta = PluginRuntime.readMeta(source);
      final runtime = await PluginRuntime.load(source, settings: PluginStore.loadPluginSettings(meta.id));
      if (!mounted) {
        runtime.dispose();
        return;
      }
      _runtime?.dispose();
      setState(() {
        _meta = meta;
        _runtime = runtime;
        _initSettingDraft(meta);
      });
      await _loadAuthAndUi();
    } catch (e) {
      LogUtil.v('插件表单页加载失败 ${widget.info.id}: $e');
      if (mounted) setState(() => _loadError = _errorText(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// 设置草稿初值：用户存过的值优先，未存用 meta 声明的 default。
  void _initSettingDraft(PluginMeta meta) {
    for (final controller in _settingControllers.values) {
      controller.dispose();
    }
    _settingControllers.clear();
    _settingSwitches.clear();
    _settingSelects.clear();
    _settingFields = [for (final raw in meta.settings) _Field.parse(raw, settings: true)].where((f) => f.key.isNotEmpty).toList();
    final saved = PluginStore.loadPluginSettings(meta.id);
    for (final field in _settingFields) {
      final value = saved.containsKey(field.key) ? saved[field.key] : field.defaultValue;
      switch (field.type) {
        case 'switch':
          _settingSwitches[field.key] = _boolOf(value);
        case 'select':
          final text = value?.toString();
          _settingSelects[field.key] = field.options.any((o) => o.value == text) ? text : field.options.firstOrNull?.value;
        default:
          _settingControllers[field.key] = TextEditingController(text: value?.toString() ?? '');
          if (field.type == 'password') _obscure[field.key] = true;
      }
    }
  }

  /// auth/ui 段数据：任一段失败只在该段显示错误，不拖垮整页
  /// （设置段不依赖运行时调用，照常可用）。
  Future<void> _loadAuthAndUi() async {
    final runtime = _runtime;
    if (runtime == null) return;
    if (_hasAuth) {
      try {
        await _refreshAuthMethods(selectFirst: _profile == null);
        await _refreshProfile();
        // 已登录时收起登录表单（切换账号再点开），未登录默认展开第一种方式。
        if (_profile != null && mounted) {
          setState(() {
            _selectedMethodId = null;
            _authDraft.setForm(null, const {});
            _authAccumulated = {};
          });
        }
      } catch (e) {
        LogUtil.v('插件[${runtime.meta.id}] 读取登录方式失败: $e');
        if (mounted) setState(() => _authError = _errorText(e));
      }
    }
    if (_hasUi) {
      try {
        await _refreshUiActions();
      } catch (e) {
        LogUtil.v('插件[${runtime.meta.id}] 读取操作列表失败: $e');
        if (mounted) setState(() => _uiError = _errorText(e));
      }
    }
  }

  String _errorText(Object e) {
    if (e is PluginCallException && e.message.isNotEmpty) return e.message;
    return _t('操作失败，请稍后重试', 'Something went wrong. Please try again.');
  }

  // ---- 设置段 ----

  Future<void> _saveSettings() async {
    final meta = _meta;
    if (meta == null || _savingSettings) return;
    final values = <String, dynamic>{};
    for (final field in _settingFields) {
      switch (field.type) {
        case 'switch':
          values[field.key] = _settingSwitches[field.key] ?? false;
        case 'select':
          final selected = _settingSelects[field.key];
          if (selected != null) {
            // 选项声明值可能是数字/布尔，存回声明的原始类型，
            // 插件 hg.settings.get 拿到的类型与 default 一致。
            values[field.key] = field.options.where((o) => o.value == selected).firstOrNull?.raw ?? selected;
          }
        case 'number':
          final text = _settingControllers[field.key]?.text.trim() ?? '';
          if (text.isEmpty) break; // 清空 = 移除该键，回落 default
          final parsed = num.tryParse(text);
          if (parsed == null) {
            AppToast.error(_t('「${field.label}」需要填数字', '"${field.label}" must be a number'));
            return;
          }
          var value = parsed;
          if (field.min != null && value < field.min!) value = field.min!;
          if (field.max != null && value > field.max!) value = field.max!;
          values[field.key] = value == value.truncateToDouble() ? value.toInt() : value.toDouble();
        default:
          final text = _settingControllers[field.key]?.text ?? '';
          // 清空文本 = 移除该键，回落 meta default，不固化空串。
          if (text.isNotEmpty) values[field.key] = text;
      }
    }
    setState(() => _savingSettings = true);
    try {
      await PluginStore.savePluginSettings(meta.id, values);
      AppToast.success(_t('设置已保存', 'Settings saved'));
      // 协议要求改设置后重建插件：本页运行时也换新，
      // 后续登录/操作吃到新设置；首页会话由 save 里的通知重建。
      await _reloadRuntime();
    } catch (e) {
      LogUtil.v('插件设置保存失败 ${meta.id}: $e');
      AppToast.error(_errorText(e));
    } finally {
      if (mounted) setState(() => _savingSettings = false);
    }
  }

  Future<void> _resetSettings() async {
    final meta = _meta;
    if (meta == null || _savingSettings) return;
    setState(() => _savingSettings = true);
    try {
      await PluginStore.savePluginSettings(meta.id, const {});
      if (mounted) setState(() => _initSettingDraft(meta));
      AppToast.success(_t('已恢复默认设置', 'Settings reset to defaults'));
      await _reloadRuntime();
    } catch (e) {
      AppToast.error(_errorText(e));
    } finally {
      if (mounted) setState(() => _savingSettings = false);
    }
  }

  Future<void> _reloadRuntime() async {
    final meta = _meta;
    if (meta == null) return;
    try {
      final source = await PluginStore.loadPluginSource(widget.info);
      final runtime = await PluginRuntime.load(source, settings: PluginStore.loadPluginSettings(meta.id));
      if (!mounted) {
        runtime.dispose();
        return;
      }
      _runtime?.dispose();
      setState(() {
        _runtime = runtime;
        _authError = null;
        _uiError = null;
      });
      await _loadAuthAndUi();
    } catch (e) {
      LogUtil.v('插件设置保存后重建运行时失败 ${meta.id}: $e');
    }
  }

  // ---- 登录段 ----

  Future<void> _refreshAuthMethods({bool selectFirst = false}) async {
    final runtime = _runtime;
    if (runtime == null || !_hasAuth) return;
    final value = await runtime.call('auth', 'getMethods', {}, timeout: const Duration(seconds: 30));
    final methods = <_Method>[];
    var registerUrl = '';
    if (value is Map) {
      registerUrl = (value['registerUrl'] ?? '').toString();
      final raw = value['methods'];
      if (raw is List) methods.addAll(raw.whereType<Map>().map((e) => _Method.parse(e.cast<String, dynamic>())));
    } else if (value is List) {
      // 兼容直接返回数组的写法。
      methods.addAll(value.whereType<Map>().map((e) => _Method.parse(e.cast<String, dynamic>())));
    }
    if (!mounted) return;
    setState(() {
      _authMethods = methods.where((m) => m.id.isNotEmpty).toList();
      _registerUrl = registerUrl;
      _authError = null;
      final selected = _authMethods.where((m) => m.id == _selectedMethodId).firstOrNull;
      if (selected != null) {
        // 刷新后（如换验证码）用新表单替换，保留已填值。
        _authDraft.setForm(selected.form, {..._authAccumulated, ..._authDraft.collect()});
      } else if (selectFirst && _authMethods.isNotEmpty) {
        _selectedMethodId = _authMethods.first.id;
        _authAccumulated = {};
        _authDraft.setForm(_authMethods.first.form, const {});
      }
    });
  }

  Future<void> _refreshProfile() async {
    final runtime = _runtime;
    if (runtime == null || !_hasAuth) return;
    try {
      final value = await runtime.call('auth', 'getProfile', {}, timeout: const Duration(seconds: 30));
      if (mounted) setState(() => _profile = value is Map ? value.cast<String, dynamic>() : null);
    } on PluginCallException catch (e) {
      // 会话失效按未登录展示，不在页面上报错打扰。
      LogUtil.v('插件[${runtime.meta.id}] 读取登录资料失败: $e');
      if (mounted) setState(() => _profile = null);
    }
  }

  void _selectAuthMethod(_Method method) {
    if (_authBusy) return;
    if (method.form == null) {
      // 无表单方式（如网页登录）：直接 submit，插件在里面
      // 调 hg.webview.open；宿主未实现 webview 时插件会抛错，
      // 错误原样显示在登录段。
      setState(() {
        _selectedMethodId = method.id;
        _authAccumulated = {};
        _authDraft.setForm(null, const {});
      });
      unawaited(_submitAuth(method));
      return;
    }
    setState(() {
      final collapsing = _selectedMethodId == method.id;
      _selectedMethodId = collapsing ? null : method.id;
      _authAccumulated = {};
      _authDraft.setForm(collapsing ? null : method.form, const {});
      _authError = null;
    });
  }

  Future<void> _submitAuth(_Method method) async {
    final runtime = _runtime;
    if (runtime == null || _authBusy) return;
    final missing = _authDraft.firstMissingRequired();
    if (missing != null) {
      setState(() => _authError = _t('请填写「${missing.label}」', 'Please fill in "${missing.label}"'));
      return;
    }
    final values = {..._authAccumulated, ..._authDraft.collect()};
    setState(() {
      _authBusy = true;
      _authError = null;
    });
    try {
      final result = await runtime.call('auth', 'submit', {'methodId': method.id, 'values': values}, timeout: const Duration(seconds: 60));
      if (!mounted) return;
      final map = result is Map ? result.cast<String, dynamic>() : const <String, dynamic>{};
      final nextForm = _FormSpec.parse(map['form']);
      if (map['status'] == 'next' || (map['status'] == null && nextForm != null)) {
        // 多步：此前各步的值与本步合并后一起提交（协议 §12）。
        setState(() {
          _authAccumulated = values;
          _authDraft.setForm(nextForm, values);
        });
        return;
      }
      final user = map['user'] ?? map['profile'];
      setState(() {
        _profile = user is Map ? user.cast<String, dynamic>() : _profile;
        _selectedMethodId = null;
        _authAccumulated = {};
        _authDraft.setForm(null, const {});
      });
      AppToast.success(_t('登录成功', 'Signed in'));
      // 工厂可能缓存令牌，通知首页重建源会话吃到登录态。
      PluginStore.notifyPluginRuntimeChanged();
      await _refreshProfile();
    } catch (e) {
      // AUTH_INVALID 等：表单内显示错误，保留已填内容。
      LogUtil.v('插件[${runtime.meta.id}] 登录提交失败: $e');
      if (mounted) setState(() => _authError = _errorText(e));
    } finally {
      if (mounted) setState(() => _authBusy = false);
    }
  }

  Future<void> _logout() async {
    final runtime = _runtime;
    if (runtime == null || _authBusy) return;
    setState(() {
      _authBusy = true;
      _authError = null;
    });
    try {
      await runtime.call('auth', 'logout', {}, timeout: const Duration(seconds: 30));
      AppToast.success(_t('已退出登录', 'Signed out'));
    } catch (e) {
      LogUtil.v('插件[${runtime.meta.id}] 退出登录失败: $e');
      if (mounted) setState(() => _authError = _errorText(e));
    } finally {
      // 协议要求插件即使上游失败也完成本地清理；无论成败都
      // 重新查询资料与登录方式（新验证码），以插件实际状态为准。
      await _refreshProfile();
      try {
        await _refreshAuthMethods(selectFirst: _profile == null);
      } catch (_) {}
      PluginStore.notifyPluginRuntimeChanged();
      if (mounted) setState(() => _authBusy = false);
    }
  }

  Future<void> _openRegisterUrl() async {
    final uri = Uri.tryParse(_registerUrl);
    if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) return;
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  // ---- 操作段 ----

  Future<void> _refreshUiActions() async {
    final runtime = _runtime;
    if (runtime == null || !_hasUi) return;
    final value = await runtime.call('ui', 'getActions', {}, timeout: const Duration(seconds: 30));
    final actions = <_Method>[];
    final raw = value is Map ? value['actions'] : value;
    if (raw is List) actions.addAll(raw.whereType<Map>().map((e) => _Method.parse(e.cast<String, dynamic>())));
    if (!mounted) return;
    setState(() {
      _uiActions = actions.where((a) => a.id.isNotEmpty).toList();
      _uiError = null;
      final selected = _uiActions.where((a) => a.id == _selectedActionId).firstOrNull;
      if (selected != null) {
        _uiDraft.setForm(selected.form, {..._uiAccumulated, ..._uiDraft.collect()});
      } else if (_uiActions.length == 1) {
        _selectedActionId = _uiActions.first.id;
        _uiAccumulated = {};
        _uiDraft.setForm(_uiActions.first.form, const {});
      }
    });
  }

  void _selectUiAction(_Method action) {
    if (_uiBusy) return;
    if (action.form == null) {
      setState(() {
        _selectedActionId = action.id;
        _uiAccumulated = {};
        _uiDraft.setForm(null, const {});
      });
      unawaited(_submitUi(action));
      return;
    }
    setState(() {
      final collapsing = _selectedActionId == action.id;
      _selectedActionId = collapsing ? null : action.id;
      _uiAccumulated = {};
      _uiDraft.setForm(collapsing ? null : action.form, const {});
      _uiError = null;
    });
  }

  Future<void> _submitUi(_Method action) async {
    final runtime = _runtime;
    if (runtime == null || _uiBusy) return;
    final missing = _uiDraft.firstMissingRequired();
    if (missing != null) {
      setState(() => _uiError = _t('请填写「${missing.label}」', 'Please fill in "${missing.label}"'));
      return;
    }
    final values = {..._uiAccumulated, ..._uiDraft.collect()};
    setState(() {
      _uiBusy = true;
      _uiError = null;
    });
    try {
      final result = await runtime.call('ui', 'submit', {'actionId': action.id, 'values': values}, timeout: const Duration(seconds: 60));
      if (!mounted) return;
      final map = result is Map ? result.cast<String, dynamic>() : const <String, dynamic>{};
      final nextForm = _FormSpec.parse(map['form']);
      if (map['status'] == 'next' || (map['status'] == null && nextForm != null)) {
        setState(() {
          _uiAccumulated = values;
          _uiDraft.setForm(nextForm, values);
        });
        return;
      }
      final message = (map['message'] ?? '').toString();
      AppToast.success(message.isNotEmpty ? message : _t('操作完成', 'Done'));
      setState(() {
        _selectedActionId = null;
        _uiAccumulated = {};
        _uiDraft.setForm(null, const {});
      });
      PluginStore.notifyPluginRuntimeChanged();
      // 动作可能改变账号/参数，刷新动作列表与登录资料。
      try {
        await _refreshUiActions();
      } catch (_) {}
      if (_hasAuth) await _refreshProfile();
    } catch (e) {
      LogUtil.v('插件[${runtime.meta.id}] 操作提交失败: $e');
      if (mounted) setState(() => _uiError = _errorText(e));
    } finally {
      if (mounted) setState(() => _uiBusy = false);
    }
  }

  // ---- 界面 ----

  @override
  Widget build(BuildContext context) {
    final meta = _meta;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        title: Text(meta?.name.isNotEmpty == true ? meta!.name : widget.info.name),
        centerTitle: false,
        // TV 无返回键，靠遥控返回，与订阅管理页一致。
        leading: EnvUtil.isTV() ? const SizedBox.shrink() : null,
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const AppLoadingIndicator(size: 36),
            const SizedBox(height: 16),
            Text(_t('正在加载插件…', 'Loading plugin…'), style: const TextStyle(color: Colors.white54, fontSize: 14)),
          ],
        ),
      );
    }
    if (_loadError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _loadError!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white70, fontSize: 15, height: 1.5),
              ),
              const SizedBox(height: 20),
              _actionButton(label: _t('重试', 'Retry'), icon: Icons.refresh, filled: true, onPressed: () => unawaited(_load())),
            ],
          ),
        ),
      );
    }
    final sections = <Widget>[
      if (_settingFields.isNotEmpty) _buildSettingsSection(),
      if (_hasAuth) _buildAuthSection(),
      if (_hasUi && (_uiActions.isNotEmpty || _uiError != null)) _buildUiSection(),
    ];
    if (sections.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Text(
            _t('该插件没有可设置的选项，也不需要登录', 'This plugin has no settings and needs no sign-in'),
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white54, fontSize: 15, height: 1.5),
          ),
        ),
      );
    }
    return ListView(
      padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(context).padding.bottom + 24),
      children: [
        for (var i = 0; i < sections.length; i++) ...[if (i > 0) const SizedBox(height: 16), sections[i]],
      ],
    );
  }

  /// 分组卡片：与设置页同底色/圆角，图标徽标 + 标题头。
  Widget _section({required IconData icon, required String title, String? subtitle, required List<Widget> children}) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
      decoration: BoxDecoration(color: SettingPaneStyle.panelColor, borderRadius: BorderRadius.circular(18)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              SettingIconBadge(icon: icon),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: const TextStyle(fontSize: 16, color: Colors.white)),
                    if (subtitle != null) ...[
                      const SizedBox(height: 3),
                      Text(subtitle, style: const TextStyle(fontSize: 13, height: 1.45, color: Colors.white54)),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          ...children,
        ],
      ),
    );
  }

  Widget _buildSettingsSection() {
    return _section(
      icon: Icons.tune,
      title: _t('插件设置', 'Plugin Settings'),
      children: [
        for (final field in _settingFields) ...[
          _buildField(field, controllers: _settingControllers, switches: _settingSwitches, selects: _settingSelects),
          const SizedBox(height: 14),
        ],
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            _actionButton(label: _t('恢复默认', 'Reset'), onPressed: _savingSettings ? null : () => unawaited(_resetSettings())),
            const SizedBox(width: 12),
            _actionButton(
              label: _t('保存设置', 'Save'),
              icon: Icons.check,
              filled: true,
              busy: _savingSettings,
              onPressed: _savingSettings ? null : () => unawaited(_saveSettings()),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildAuthSection() {
    final profile = _profile;
    return _section(
      icon: Icons.account_circle_outlined,
      title: _t('登录账号', 'Account'),
      subtitle: profile == null ? _t('登录后可使用该源的账号功能', 'Sign in to use account features of this source') : null,
      children: [
        if (profile != null) ...[_buildProfile(profile), const SizedBox(height: 14)],
        if (_authMethods.isEmpty && _authError == null)
          Text(_t('该插件未提供登录方式', 'This plugin offers no sign-in method'), style: const TextStyle(color: Colors.white54, fontSize: 14)),
        for (final method in _authMethods) ...[
          _methodRow(
            method,
            selected: _selectedMethodId == method.id,
            busy: _authBusy && _selectedMethodId == method.id,
            onTap: () => _selectAuthMethod(method),
          ),
          if (_selectedMethodId == method.id && _authDraft.form != null) ...[
            const SizedBox(height: 14),
            _buildDraftForm(
              _authDraft,
              busy: _authBusy,
              submitLabel: _authDraft.form!.submitLabel ?? method.label,
              onSubmit: () => unawaited(_submitAuth(method)),
              onRefreshCaptcha: () async {
                try {
                  await _refreshAuthMethods();
                } catch (e) {
                  if (mounted) setState(() => _authError = _errorText(e));
                }
              },
            ),
          ],
          const SizedBox(height: 10),
        ],
        if (_authError != null) _errorLine(_authError!),
        if (_registerUrl.isNotEmpty)
          Align(
            alignment: Alignment.centerRight,
            child: _actionButton(label: _t('注册账号', 'Register'), icon: Icons.open_in_new, onPressed: () => unawaited(_openRegisterUrl())),
          ),
      ],
    );
  }

  Widget _buildProfile(Map<String, dynamic> profile) {
    final name = (profile['name'] ?? profile['nickname'] ?? profile['username'] ?? profile['id'] ?? '').toString();
    final description = (profile['description'] ?? '').toString();
    final avatar = VodImageRef.fromValue(profile['avatar']);
    final stats = profile['stats'] is Map ? (profile['stats'] as Map).cast<String, dynamic>() : const <String, dynamic>{};
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.04), borderRadius: BorderRadius.circular(14)),
      child: Row(
        children: [
          CircleAvatar(
            radius: 24,
            backgroundColor: AppTheme.accent.withValues(alpha: 0.16),
            backgroundImage: avatar.url.isNotEmpty ? NetworkImage(avatar.url, headers: avatar.headers) : null,
            child: avatar.url.isEmpty ? Icon(Icons.person, color: AppTheme.accent) : null,
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name.isNotEmpty ? name : _t('已登录', 'Signed in'),
                  style: const TextStyle(fontSize: 16, color: Colors.white),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (description.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    description,
                    style: const TextStyle(fontSize: 13, color: Colors.white54),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
                if (stats.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 12,
                    children: [
                      for (final entry in stats.entries)
                        Text('${entry.key} ${entry.value}', style: const TextStyle(fontSize: 12.5, color: Colors.white54)),
                    ],
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 12),
          _actionButton(label: _t('退出登录', 'Sign Out'), busy: _authBusy, onPressed: _authBusy ? null : () => unawaited(_logout())),
        ],
      ),
    );
  }

  Widget _buildUiSection() {
    return _section(
      icon: Icons.touch_app_outlined,
      title: _t('插件操作', 'Plugin Actions'),
      children: [
        for (final action in _uiActions) ...[
          _methodRow(
            action,
            selected: _selectedActionId == action.id,
            busy: _uiBusy && _selectedActionId == action.id,
            onTap: () => _selectUiAction(action),
          ),
          if (_selectedActionId == action.id && _uiDraft.form != null) ...[
            const SizedBox(height: 14),
            _buildDraftForm(
              _uiDraft,
              busy: _uiBusy,
              submitLabel: _uiDraft.form!.submitLabel ?? action.label,
              onSubmit: () => unawaited(_submitUi(action)),
              onRefreshCaptcha: () async {
                try {
                  await _refreshUiActions();
                } catch (e) {
                  if (mounted) setState(() => _uiError = _errorText(e));
                }
              },
            ),
          ],
          const SizedBox(height: 10),
        ],
        if (_uiError != null) _errorLine(_uiError!),
      ],
    );
  }

  /// 登录方式 / 动作选择行：整行焦点（弱化高亮），选中主题色淡底+细描边。
  Widget _methodRow(_Method method, {required bool selected, required bool busy, required VoidCallback onTap}) {
    return TvFocusEffect(
      focusRadius: 14,
      focusScale: false,
      highlight: _rowHighlight,
      onSelect: busy ? null : onTap,
      child: Material(
        color: selected ? AppTheme.accent.withValues(alpha: 0.14) : Colors.white.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: busy ? null : onTap,
          hoverColor: AppTheme.accent.withValues(alpha: 0.08),
          child: Container(
            constraints: const BoxConstraints(minHeight: 56),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: selected ? AppTheme.accent.withValues(alpha: 0.55) : Colors.transparent),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(method.label, style: const TextStyle(fontSize: 15.5, color: Colors.white)),
                      if (method.description.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(method.description, style: const TextStyle(fontSize: 13, height: 1.45, color: Colors.white54)),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                if (busy)
                  const AppLoadingIndicator(size: 20, strokeWidth: 2.2)
                else
                  Icon(
                    method.form == null ? Icons.arrow_forward : (selected ? Icons.expand_less : Icons.expand_more),
                    size: 22,
                    color: selected ? AppTheme.accent : Colors.white38,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// auth/ui 动态表单：标题/说明 + 字段 + 提交按钮。
  Widget _buildDraftForm(
    _FormDraft draft, {
    required bool busy,
    required String submitLabel,
    required VoidCallback onSubmit,
    required Future<void> Function() onRefreshCaptcha,
  }) {
    final form = draft.form!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (form.title.isNotEmpty) ...[
          Text(
            form.title,
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: Colors.white),
          ),
          const SizedBox(height: 6),
        ],
        if (form.description.isNotEmpty) ...[
          Text(form.description, style: const TextStyle(fontSize: 13, height: 1.5, color: Colors.white54)),
          const SizedBox(height: 12),
        ],
        for (final field in form.fields) ...[
          _buildField(
            field,
            controllers: draft.controllers,
            switches: draft.switches,
            selects: draft.selects,
            onRefreshCaptcha: field.type == 'captcha' ? onRefreshCaptcha : null,
          ),
          const SizedBox(height: 14),
        ],
        Align(
          alignment: Alignment.centerRight,
          child: _actionButton(label: submitLabel, filled: true, busy: busy, onPressed: busy ? null : onSubmit),
        ),
      ],
    );
  }

  Widget _errorLine(String message) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Text(message, style: TextStyle(fontSize: 13.5, height: 1.5, color: AppTheme.accent)),
    );
  }

  /// 整行宽控件弱化高亮，与源设置开关行同款（淡填充 + 主题色环，无白边）。
  DpadHighlight get _rowHighlight => DpadHighlight(
    duration: const Duration(milliseconds: 240),
    curve: Curves.easeOutCubic,
    padding: const EdgeInsets.all(1),
    effects: [
      DpadHighlightSpotlightEffect(color: AppTheme.accent, opacity: 0.08),
      DpadHighlightRingEffect(color: AppTheme.accent, width: 2, borderRadius: 14, pressedScale: 0.98),
    ],
  );

  /// 按钮：TV 走 TvFocusEffect 微光+放大，桌面 hover 主题色淡底，无白边。
  Widget _actionButton({required String label, IconData? icon, bool filled = false, bool busy = false, required VoidCallback? onPressed}) {
    final style = filled
        ? FilledButton.styleFrom(
            backgroundColor: AppTheme.bright,
            foregroundColor: Colors.white,
            disabledBackgroundColor: AppTheme.bright.withValues(alpha: 0.5),
            disabledForegroundColor: Colors.white70,
            minimumSize: const Size(0, 46),
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
          )
        : TextButton.styleFrom(
            foregroundColor: AppTheme.accent,
            disabledForegroundColor: AppTheme.accent.withValues(alpha: 0.5),
            minimumSize: const Size(0, 46),
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
          ).copyWith(
            backgroundColor: WidgetStateProperty.resolveWith(
              (states) => states.contains(WidgetState.focused) || states.contains(WidgetState.hovered)
                  ? AppTheme.accent.withValues(alpha: 0.16)
                  : Colors.transparent,
            ),
          );
    final child = busy
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              AppLoadingIndicator(size: 18, strokeWidth: 2.2, color: filled ? Colors.white : null),
              const SizedBox(width: 10),
              Text(label),
            ],
          )
        : Text(label);
    final button = filled
        ? (icon == null || busy
              ? FilledButton(style: style, onPressed: onPressed, child: child)
              : FilledButton.icon(style: style, onPressed: onPressed, icon: Icon(icon, size: 18), label: child))
        : (icon == null || busy
              ? TextButton(style: style, onPressed: onPressed, child: child)
              : TextButton.icon(style: style, onPressed: onPressed, icon: Icon(icon, size: 18), label: child));
    return TvFocusEffect(focusRadius: 13, onSelect: onPressed, child: button);
  }

  /// 单个字段渲染：设置段与 auth/ui 表单共用。
  Widget _buildField(
    _Field field, {
    required Map<String, TextEditingController> controllers,
    required Map<String, bool> switches,
    required Map<String, String?> selects,
    Future<void> Function()? onRefreshCaptcha,
  }) {
    if (field.type == 'hidden') return const SizedBox.shrink();
    if (field.type == 'switch') return _buildSwitchField(field, switches);
    final label = _fieldLabel(field);
    final Widget input;
    if (field.type == 'select') {
      input = _buildSelectField(field, selects);
    } else if (field.type == 'captcha') {
      input = Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: _buildTextField(field, controllers)),
          if (field.imageUrl.isNotEmpty) ...[const SizedBox(width: 12), _captchaImage(field, onRefreshCaptcha)],
        ],
      );
    } else {
      input = _buildTextField(field, controllers);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        label,
        const SizedBox(height: 8),
        input,
        if (field.description.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(field.description, style: const TextStyle(fontSize: 12.5, height: 1.45, color: Colors.white38)),
        ],
      ],
    );
  }

  Widget _fieldLabel(_Field field) {
    return Text.rich(
      TextSpan(
        text: field.label,
        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white54, letterSpacing: 0.6),
        children: [
          if (field.required)
            TextSpan(
              text: ' *',
              style: TextStyle(color: AppTheme.accent),
            ),
        ],
      ),
    );
  }

  Widget _buildSwitchField(_Field field, Map<String, bool> switches) {
    final value = switches[field.key] ?? false;
    void toggle(bool next) => setState(() => switches[field.key] = next);
    return TvFocusEffect(
      focusRadius: 14,
      focusScale: false,
      highlight: _rowHighlight,
      onSelect: () => toggle(!value),
      child: Material(
        color: Colors.white.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => toggle(!value),
          hoverColor: AppTheme.accent.withValues(alpha: 0.08),
          child: Container(
            constraints: const BoxConstraints(minHeight: 60),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(field.label, style: const TextStyle(fontSize: 15.5, color: Colors.white)),
                      if (field.description.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(field.description, style: const TextStyle(fontSize: 13, height: 1.45, color: Colors.white54)),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Switch(
                  activeTrackColor: AppTheme.bright,
                  activeThumbColor: Colors.white,
                  inactiveTrackColor: Colors.white24,
                  inactiveThumbColor: Colors.white70,
                  trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
                  value: value,
                  onChanged: toggle,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  InputDecoration _inputDecoration(_Field field, {Widget? suffixIcon}) {
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(13),
      borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.12)),
    );
    return InputDecoration(
      hintText: field.placeholder.isNotEmpty ? field.placeholder : null,
      hintStyle: const TextStyle(color: Colors.white38, fontSize: 14.5),
      filled: true,
      fillColor: Colors.white.withValues(alpha: 0.04),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
      border: border,
      enabledBorder: border,
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(13),
        borderSide: BorderSide(color: AppTheme.accent, width: 1.6),
      ),
      suffixIcon: suffixIcon,
    );
  }

  Widget _buildTextField(_Field field, Map<String, TextEditingController> controllers) {
    final controller = controllers.putIfAbsent(field.key, () => TextEditingController());
    final isPassword = field.type == 'password';
    final obscure = isPassword && (_obscure[field.key] ?? true);
    // TV 上文本框靠 Material 焦点 + 方向键到达，关掉 dpad 飞移高亮防双框，
    // 聚焦靠主题色描边（与添加订阅输入框同款）。
    return DpadHighlightTheme(
      data: DpadHighlight.none,
      child: TextField(
        controller: controller,
        obscureText: obscure,
        autocorrect: false,
        enableSuggestions: false,
        maxLines: field.multiline ? 4 : 1,
        minLines: field.multiline ? 3 : 1,
        keyboardType: switch (field.type) {
          'email' => TextInputType.emailAddress,
          'number' => const TextInputType.numberWithOptions(decimal: true, signed: true),
          'otp' || 'captcha' => TextInputType.number,
          _ => field.multiline ? TextInputType.multiline : TextInputType.text,
        },
        inputFormatters: switch (field.type) {
          'otp' => [FilteringTextInputFormatter.digitsOnly],
          'number' => [FilteringTextInputFormatter.allow(RegExp(r'^-?\d*\.?\d*$'))],
          _ => null,
        },
        textInputAction: field.multiline ? TextInputAction.newline : TextInputAction.next,
        cursorColor: AppTheme.accent,
        style: const TextStyle(fontSize: 15, color: Colors.white),
        decoration: _inputDecoration(
          field,
          suffixIcon: isPassword
              ? IconButton(
                  icon: Icon(obscure ? Icons.visibility_off_outlined : Icons.visibility_outlined, size: 20, color: Colors.white54),
                  onPressed: () => setState(() => _obscure[field.key] = !obscure),
                )
              : null,
        ),
      ),
    );
  }

  Widget _buildSelectField(_Field field, Map<String, String?> selects) {
    final value = selects[field.key];
    return DpadHighlightTheme(
      data: DpadHighlight.none,
      child: DropdownButtonFormField<String>(
        key: ValueKey('plugin-select-${field.key}-$value'),
        initialValue: field.options.any((o) => o.value == value) ? value : null,
        isExpanded: true,
        dropdownColor: const Color(0xFF1C2029),
        iconEnabledColor: Colors.white54,
        focusColor: AppTheme.accent.withValues(alpha: 0.16),
        style: const TextStyle(fontSize: 15, color: Colors.white),
        decoration: _inputDecoration(field),
        items: [
          for (final option in field.options)
            DropdownMenuItem(
              value: option.value,
              child: Text(option.label, overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged: (next) => setState(() => selects[field.key] = next),
      ),
    );
  }

  Widget _captchaImage(_Field field, Future<void> Function()? onRefresh) {
    final image = ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: Image.network(
        field.imageUrl,
        headers: field.imageHeaders,
        width: 118,
        height: 52,
        fit: BoxFit.contain,
        errorBuilder: (context, error, stackTrace) => Container(
          width: 118,
          height: 52,
          alignment: Alignment.center,
          color: Colors.white.withValues(alpha: 0.06),
          child: const Icon(Icons.image_not_supported_outlined, size: 20, color: Colors.white38),
        ),
      ),
    );
    if (onRefresh == null) return image;
    // 点验证码图刷新（重新拉登录方式拿新题面）。
    return TvFocusEffect(
      focusRadius: 10,
      onSelect: () => unawaited(onRefresh()),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        clipBehavior: Clip.antiAlias,
        child: InkWell(onTap: () => unawaited(onRefresh()), hoverColor: AppTheme.accent.withValues(alpha: 0.08), child: image),
      ),
    );
  }
}

bool _boolOf(dynamic value) {
  if (value is bool) return value;
  if (value is num) return value != 0;
  final text = value?.toString().toLowerCase();
  return text == 'true' || text == '1' || text == 'yes' || text == 'on';
}

class _Option {
  /// 提交/保存用的字符串形态。
  final String value;
  final String label;

  /// 声明的原始值（设置段保存时还原类型）。
  final dynamic raw;

  const _Option({required this.value, required this.label, required this.raw});
}

/// 字段声明（meta.settings 项与 auth/ui FormField 同构解析，
/// 兼容社区插件的别名字段名）。
class _Field {
  final String key;
  final String type; // text/password/switch/number/select/email/otp/hidden/captcha
  final String label;
  final String description;
  final String placeholder;
  final bool required;
  final List<_Option> options;
  final num? min;
  final num? max;

  /// 设置段的 default / 表单段的预填 value。
  final dynamic defaultValue;
  final bool multiline;
  final String imageUrl;
  final Map<String, String> imageHeaders;

  const _Field({
    required this.key,
    required this.type,
    required this.label,
    this.description = '',
    this.placeholder = '',
    this.required = false,
    this.options = const [],
    this.min,
    this.max,
    this.defaultValue,
    this.multiline = false,
    this.imageUrl = '',
    this.imageHeaders = const {},
  });

  factory _Field.parse(Map<String, dynamic> raw, {bool settings = false}) {
    final key = (raw['key'] ?? raw['id'] ?? raw['name'] ?? '').toString();
    final rawType = (raw['type'] ?? 'text').toString().toLowerCase();
    final type = switch (rawType) {
      'switch' || 'bool' || 'boolean' || 'toggle' || 'checkbox' => 'switch',
      'select' || 'dropdown' || 'enum' || 'choice' || 'radio' => 'select',
      'password' => 'password',
      'number' || 'int' || 'integer' || 'float' || 'double' => 'number',
      'email' => 'email',
      'otp' || 'code' || 'sms' => 'otp',
      'hidden' => 'hidden',
      'captcha' => 'captcha',
      _ => 'text',
    };
    final image = VodImageRef.fromValue(raw['image'] ?? raw['captchaImage'] ?? raw['imageUrl']);
    return _Field(
      key: key,
      type: type,
      label: (raw['label'] ?? raw['title'] ?? raw['name'] ?? key).toString(),
      description: (raw['description'] ?? raw['desc'] ?? raw['subtitle'] ?? '').toString(),
      placeholder: (raw['placeholder'] ?? raw['hintText'] ?? '').toString(),
      required: raw['required'] == true,
      options: _parseOptions(raw['options'] ?? raw['choices'] ?? raw['items']),
      min: raw['min'] is num ? raw['min'] as num : num.tryParse('${raw['min'] ?? ''}'),
      max: raw['max'] is num ? raw['max'] as num : num.tryParse('${raw['max'] ?? ''}'),
      defaultValue: settings
          ? (raw['default'] ?? raw['defaultValue'] ?? raw['value'])
          : (raw['value'] ?? raw['default'] ?? raw['defaultValue']),
      multiline: rawType == 'textarea' || rawType == 'multiline' || raw['multiline'] == true,
      imageUrl: image.url,
      imageHeaders: image.headers,
    );
  }

  static List<_Option> _parseOptions(dynamic raw) {
    final options = <_Option>[];
    if (raw is Map) {
      // {value: label} 形态。
      raw.forEach((k, v) => options.add(_Option(value: k.toString(), label: v.toString(), raw: k)));
      return options;
    }
    if (raw is! List) return options;
    for (final entry in raw) {
      if (entry is Map) {
        final map = entry.cast<String, dynamic>();
        final value = map['value'] ?? map['id'] ?? map['key'];
        if (value == null) continue;
        options.add(_Option(value: value.toString(), label: (map['label'] ?? map['title'] ?? map['name'] ?? value).toString(), raw: value));
      } else if (entry != null) {
        options.add(_Option(value: entry.toString(), label: entry.toString(), raw: entry));
      }
    }
    return options;
  }
}

class _FormSpec {
  final String title;
  final String description;
  final String? submitLabel;
  final List<_Field> fields;

  const _FormSpec({this.title = '', this.description = '', this.submitLabel, required this.fields});

  /// 解析 Form；兼容直接给 fields 数组、或 {form:{...}} 外壳。
  static _FormSpec? parse(dynamic raw) {
    if (raw is List) {
      return _FormSpec(
        fields: raw.whereType<Map>().map((e) => _Field.parse(e.cast<String, dynamic>())).where((f) => f.key.isNotEmpty).toList(),
      );
    }
    if (raw is! Map) return null;
    final map = raw.cast<String, dynamic>();
    if (map['form'] is Map && map['fields'] == null) return parse(map['form']);
    final rawFields = map['fields'];
    if (rawFields is! List) return null;
    final submitLabel = (map['submitLabel'] ?? map['submitText'] ?? '').toString();
    return _FormSpec(
      title: (map['title'] ?? '').toString(),
      description: (map['description'] ?? map['desc'] ?? '').toString(),
      submitLabel: submitLabel.isEmpty ? null : submitLabel,
      fields: rawFields.whereType<Map>().map((e) => _Field.parse(e.cast<String, dynamic>())).where((f) => f.key.isNotEmpty).toList(),
    );
  }
}

/// 登录方式 / ui 动作（同构：id + label + 可选 form）。
class _Method {
  final String id;
  final String label;
  final String description;
  final _FormSpec? form;

  const _Method({required this.id, required this.label, this.description = '', this.form});

  factory _Method.parse(Map<String, dynamic> raw) {
    final id = (raw['id'] ?? raw['methodId'] ?? raw['actionId'] ?? raw['key'] ?? '').toString();
    return _Method(
      id: id,
      label: (raw['label'] ?? raw['title'] ?? raw['name'] ?? id).toString(),
      description: (raw['description'] ?? raw['desc'] ?? '').toString(),
      form: _FormSpec.parse(raw['form']),
    );
  }
}

/// auth/ui 一步表单的草稿：换表单（下一步/换方式/刷新验证码）时
/// 按预填值重建 controller，已填值靠 collect 合并保留。
class _FormDraft {
  _FormSpec? form;
  final Map<String, TextEditingController> controllers = {};
  final Map<String, bool> switches = {};
  final Map<String, String?> selects = {};

  void setForm(_FormSpec? next, Map<String, String> prefill) {
    for (final controller in controllers.values) {
      controller.dispose();
    }
    controllers.clear();
    switches.clear();
    selects.clear();
    form = next;
    if (next == null) return;
    for (final field in next.fields) {
      final value = field.defaultValue?.toString() ?? prefill[field.key] ?? '';
      switch (field.type) {
        case 'switch':
          switches[field.key] = _boolOf(field.defaultValue ?? prefill[field.key]);
        case 'select':
          selects[field.key] = field.options.any((o) => o.value == value) ? value : field.options.firstOrNull?.value;
        case 'hidden':
          break;
        default:
          controllers[field.key] = TextEditingController(text: value);
      }
    }
  }

  /// 收集提交值（协议恒为字符串到字符串的 Map）。
  Map<String, String> collect() {
    final values = <String, String>{};
    final current = form;
    if (current == null) return values;
    for (final field in current.fields) {
      values[field.key] = switch (field.type) {
        'hidden' => field.defaultValue?.toString() ?? '',
        'switch' => (switches[field.key] ?? false).toString(),
        'select' => selects[field.key] ?? '',
        // 验证码/短信码/邮箱/数字去掉首尾空格，账号密码原样提交。
        'otp' || 'captcha' || 'email' || 'number' => (controllers[field.key]?.text ?? '').trim(),
        _ => controllers[field.key]?.text ?? '',
      };
    }
    return values;
  }

  _Field? firstMissingRequired() {
    final current = form;
    if (current == null) return null;
    final values = collect();
    for (final field in current.fields) {
      if (!field.required || field.type == 'switch' || field.type == 'hidden') continue;
      if ((values[field.key] ?? '').trim().isEmpty) return field;
    }
    return null;
  }

  void dispose() {
    for (final controller in controllers.values) {
      controller.dispose();
    }
    controllers.clear();
  }
}
