import 'package:flutter/foundation.dart';
import 'package:sp_util/sp_util.dart';

import '../util/app_theme.dart';
import '../util/font_util.dart';
import '../util/github_proxy.dart';

class ThemeProvider extends ChangeNotifier {
  String _fontFamily = 'system';

  /// 当前字体显示名（字体清单里的 font_name），设置页字体行尾展示用。
  String _fontDisplayName = '';
  double _textScaleFactor = 1.0;
  String _fontUrl = '';
  bool _useLightVersionCheck = true;
  bool _useAutoUpdate = false;
  bool _useLeftRightSelect = false;
  int _prePlaySerialNum = 1;
  int _timeoutSwitchLine = 15;
  String? _remoteControlLink = '';
  String _themeColorId = AppTheme.colors.first.id;

  bool get useLeftRightSelect => _useLeftRightSelect;
  bool get useAutoUpdate => _useAutoUpdate;
  bool get useLightVersionCheck => _useLightVersionCheck;

  /// 数据代理模式（关/自动，默认自动）。
  DataProxyMode get dataProxyMode => GithubProxy.mode;
  String get fontFamily => _fontFamily;
  String get fontDisplayName => _fontDisplayName;
  double get textScaleFactor => _textScaleFactor;
  String get fontUrl => _fontUrl;
  int get prePlaySerialNum => _prePlaySerialNum;
  int get timeoutSwitchLine => _timeoutSwitchLine;
  bool get isOpenRemoteControl => _remoteControlLink != null && _remoteControlLink!.isNotEmpty;

  /// 远程配置生效即锁定订阅/数据代理/外观三链路：
  /// 本地修改一律拒绝，删除远程配置后自动解锁。
  /// 远程配置自身应用走 fromRemote 绕过。
  bool get isRemoteLocked => isOpenRemoteControl;
  String? get remoteControlLink => _remoteControlLink;
  String get themeColorId => _themeColorId;
  AppThemeColor get themeColor => AppTheme.byId(_themeColorId);

  ThemeProvider() {
    _useAutoUpdate = SpUtil.getBool('autoUpdate', defValue: false)!;
    _useLightVersionCheck = SpUtil.getBool('lightVersionCheck', defValue: true)!;
    _fontFamily = SpUtil.getString('appFontFamily', defValue: 'system')!;
    _fontDisplayName = SpUtil.getString('appFontDisplayName', defValue: '')!;
    _fontUrl = SpUtil.getString('appFontUrl', defValue: '')!;
    _textScaleFactor = SpUtil.getDouble('fontScale', defValue: 1.0)!;
    _prePlaySerialNum = SpUtil.getInt('prePlaySerialNum', defValue: 1)!;
    _timeoutSwitchLine = SpUtil.getInt('timeoutSwitchLine', defValue: 15)!;
    _remoteControlLink = SpUtil.getString('remoteControlLink', defValue: '');
    // 主题色构造即载入并同步静态色板，首帧就是用户选的颜色。
    _themeColorId = AppTheme.byId(SpUtil.getString('themeColor', defValue: AppTheme.colors.first.id)).id;
    AppTheme.apply(_themeColorId);
    if (_fontFamily != 'system') {
      FontUtil().loadFont(_fontUrl, _fontFamily);
    }
  }

  void setThemeColor(String id, {bool fromRemote = false}) {
    if (isRemoteLocked && !fromRemote) return;
    final color = AppTheme.byId(id);
    if (color.id == _themeColorId) return;
    SpUtil.putString('themeColor', color.id);
    _themeColorId = color.id;
    AppTheme.apply(color.id);
    notifyListeners();
  }

  void setFontFamily(String fontFamilyName, [String fontFullUrl = '', String fontDisplayName = '', bool fromRemote = false]) {
    if (isRemoteLocked && !fromRemote) return;
    SpUtil.putString('appFontFamily', fontFamilyName);
    SpUtil.putString('appFontUrl', fontFullUrl);
    SpUtil.putString('appFontDisplayName', fontDisplayName);
    _fontFamily = fontFamilyName;
    _fontUrl = fontFullUrl;
    _fontDisplayName = fontDisplayName;
    notifyListeners();
  }

  /// 字体清单加载后补齐当前字体的显示名（老用户没存过显示名时），
  /// 只补名不换字体；已有同名不重复通知。
  void syncFontDisplayName(String fontKey, String fontDisplayName) {
    if (fontKey != _fontFamily || fontDisplayName.isEmpty || fontDisplayName == _fontDisplayName) return;
    SpUtil.putString('appFontDisplayName', fontDisplayName);
    _fontDisplayName = fontDisplayName;
    notifyListeners();
  }

  void setTextScale(double textScaleFactor, {bool fromRemote = false}) {
    if (isRemoteLocked && !fromRemote) return;
    SpUtil.putDouble('fontScale', textScaleFactor);
    _textScaleFactor = textScaleFactor;
    notifyListeners();
  }

  void setLightVersionCheck(bool isOpen) {
    SpUtil.putBool('lightVersionCheck', isOpen);
    _useLightVersionCheck = isOpen;
    notifyListeners();
  }

  void setDataProxyMode(DataProxyMode mode, {bool fromRemote = false}) {
    if (isRemoteLocked && !fromRemote) return;
    GithubProxy.setMode(mode);
    notifyListeners();
  }

  void setAutoUpdate(bool isOpen) {
    SpUtil.putBool('autoUpdate', isOpen);
    _useAutoUpdate = isOpen;
    notifyListeners();
  }

  void setLeftRightSelect(bool isOpen) {
    SpUtil.putBool('leftRightSelect', isOpen);
    _useLeftRightSelect = isOpen;
    notifyListeners();
  }

  void setPrePlaySerialNum(int serialNum) {
    SpUtil.putInt('prePlaySerialNum', serialNum);
    _prePlaySerialNum = serialNum;
    notifyListeners();
  }

  void setTimeoutSwitchLine(int val) {
    SpUtil.putInt('timeoutSwitchLine', val);
    _timeoutSwitchLine = val;
    notifyListeners();
  }

  void setRemoteControlLink(String? link) {
    SpUtil.putString('remoteControlLink', link ?? '');
    _remoteControlLink = link;
    if (link == null || link.isEmpty) {
      // 删除远程配置连同已应用标记一起清掉，之后重新添加
      // 同一份配置也会重新应用。
      SpUtil.remove('remoteDtaId');
    }
    notifyListeners();
  }
}
