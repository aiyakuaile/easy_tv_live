import 'package:material_ui/material_ui.dart';

import '../entity/sub_scribe_model.dart';
import '../util/app_theme.dart';
import '../util/env_util.dart';
import '../generated/l10n.dart';
import '../setting/setting_pane_style.dart';
import '../util/subscription_add_util.dart';
import 'app_focusable.dart';

class FocusCard extends StatefulWidget {
  final SubScribeModel model;
  final GestureTapCallback? onDelete;
  final GestureTapCallback? onUse;
  final ValueChanged<String>? onEdit;

  /// 是否为当前首页真正激活的订阅。不能直接用 model.selected 判断：
  /// 影视激活时，直播默认源的 selected 会保留，但它不是“使用中”。
  final bool active;

  /// 横屏多列时的紧凑排版：内边距/字号收紧，标题与时间单行省略，
  /// 按钮紧凑排布，窄卡片不溢出。竖屏单列保持原样。
  final bool compact;

  const FocusCard({
    super.key,
    required this.model,
    required this.onDelete,
    this.onUse,
    this.onEdit,
    this.active = false,
    this.compact = false,
  });

  @override
  State<FocusCard> createState() => _FocusCardState();
}

class _FocusCardState extends State<FocusCard> {
  void _onFocusChange(bool isFocus) {
    if (isFocus) {
      Scrollable.ensureVisible(context, alignment: 0.5, duration: const Duration(milliseconds: 300), curve: Curves.linear);
    }
  }

  String _calcLinkName() => SubscriptionAddUtil.displayName(widget.model);

  /// 卡片按钮统一样式：文字跟随当前主题色（与设置页一致，不固定
  /// 任何颜色）；紧凑时收内边距，三个按钮在窄卡片里也排得下。
  ButtonStyle _buttonStyle({bool emphasized = false}) {
    return TextButton.styleFrom(
      foregroundColor: AppTheme.accent,
      padding: widget.compact ? const EdgeInsets.symmetric(horizontal: 8, vertical: 4) : null,
      minimumSize: widget.compact ? const Size(0, 36) : null,
      tapTargetSize: widget.compact ? MaterialTapTargetSize.shrinkWrap : null,
      // 始终给 textStyle 且从主题 labelLarge 派生：material_ui 的
      // labelLarge 是 inherit:false，若 emphasized 时给 inherit:true 的
      // 裸 TextStyle、非 emphasized 时给 null（回落 labelLarge），
      // 使用中切换时 Material 内部 AnimatedDefaultTextStyle 插值会因
      // inherit 不一致报错。派生样式 inherit 两端一致且保留主题字体。
      textStyle: Theme.of(context).textTheme.labelLarge?.copyWith(fontWeight: emphasized ? FontWeight.w600 : FontWeight.w500),
    ).copyWith(
      backgroundColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.focused) || states.contains(WidgetState.hovered)
            ? AppTheme.accent.withValues(alpha: 0.16)
            : Colors.transparent,
      ),
      shape: const WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(13)))),
    );
  }

  @override
  Widget build(BuildContext context) {
    final compact = widget.compact;
    return Container(
      padding: const EdgeInsets.only(top: 16, left: 16, right: 16, bottom: 16),
      decoration: BoxDecoration(
        // 与设置分组卡片同底色；使用中主题色淡底 + 细描边，不整卡高饱和。
        color: widget.active ? AppTheme.accent.withValues(alpha: 0.14) : SettingPaneStyle.panelColor,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: widget.active ? AppTheme.accent.withValues(alpha: 0.55) : Colors.transparent),
      ),
      child: Column(
        // 紧凑（多列同行等高）时撑满高度，按钮靠 Spacer 底对齐。
        mainAxisSize: compact ? MainAxisSize.max : MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SettingIconBadge(icon: widget.model.local == true ? Icons.folder_outlined : Icons.live_tv_outlined),
              const SizedBox(width: 16),
              Expanded(
                child: Text(
                  _calcLinkName(),
                  style: const TextStyle(fontSize: 16, color: Colors.white),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 15),
          Padding(
            padding: const EdgeInsets.only(left: 56),
            child: Text(
              '${S.current.createTime}：${widget.model.time}',
              style: const TextStyle(color: Colors.white54, fontSize: 13),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (compact) const Spacer() else const SizedBox(height: 15),
          if (compact) const SizedBox(height: 15),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Spacer(),
              // 编辑挪到手机协助网页端，TV 卡片不再显示编辑按钮；非 TV 保留。
              if (!EnvUtil.isTV() && widget.model.link != 'default' && widget.model.local != true)
                TextButton(
                  style: _buttonStyle(),
                  onPressed: () async {
                    final newLink = await showDialog<String>(
                      context: context,
                      builder: (context) => _EditLinkDialog(link: widget.model.link ?? ''),
                    );
                    if (newLink != null && newLink.isNotEmpty) {
                      widget.onEdit?.call(newLink);
                    }
                  },
                  child: Text(S.current.edit),
                ),
              if (!widget.active && widget.model.link != 'default')
                TvFocusEffect(
                  focusRadius: 13,
                  onFocusChange: _onFocusChange,
                  onSelect: () async {
                    final isDelete = await showDialog(
                      context: context,
                      builder: (context) {
                        return AlertDialog(
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                          backgroundColor: const Color(0xFF1F242D),
                          content: Text(S.current.dialogDeleteContent, style: const TextStyle(color: Colors.white, fontSize: 20)),
                          actions: [
                            TvFocusEffect(
                              focusRadius: 13,
                              autofocus: EnvUtil.isTV(),
                              onSelect: () => Navigator.pop(context, false),
                              child: TextButton(
                                style: _buttonStyle(),
                                autofocus: EnvUtil.isTV(),
                                onPressed: () {
                                  Navigator.pop(context, false);
                                },
                                child: Text(S.current.dialogCancel, style: const TextStyle(fontSize: 17)),
                              ),
                            ),
                            TvFocusEffect(
                              focusRadius: 13,
                              onSelect: () => Navigator.pop(context, true),
                              child: TextButton(
                                style: _buttonStyle(),
                                onPressed: () {
                                  Navigator.pop(context, true);
                                },
                                child: Text(S.current.dialogConfirm, style: const TextStyle(fontSize: 17)),
                              ),
                            ),
                          ],
                        );
                      },
                    );
                    if (isDelete == true) {
                      widget.onDelete?.call();
                    }
                  },
                  child: TextButton(
                    style: _buttonStyle(),
                    onFocusChange: _onFocusChange,
                    onPressed: () async {
                      final isDelete = await showDialog(
                        context: context,
                        builder: (context) {
                          return AlertDialog(
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                            backgroundColor: const Color(0xFF1F242D),
                            content: Text(S.current.dialogDeleteContent, style: const TextStyle(color: Colors.white, fontSize: 20)),
                            actions: [
                              TvFocusEffect(
                                focusRadius: 13,
                                autofocus: EnvUtil.isTV(),
                                onSelect: () => Navigator.pop(context, false),
                                child: TextButton(
                                  style: _buttonStyle(),
                                  autofocus: EnvUtil.isTV(),
                                  onPressed: () {
                                    Navigator.pop(context, false);
                                  },
                                  child: Text(S.current.dialogCancel, style: const TextStyle(fontSize: 17)),
                                ),
                              ),
                              TvFocusEffect(
                                focusRadius: 13,
                                onSelect: () => Navigator.pop(context, true),
                                child: TextButton(
                                  style: _buttonStyle(),
                                  onPressed: () {
                                    Navigator.pop(context, true);
                                  },
                                  child: Text(S.current.dialogConfirm, style: const TextStyle(fontSize: 17)),
                                ),
                              ),
                            ],
                          );
                        },
                      );
                      if (isDelete == true) {
                        widget.onDelete?.call();
                      }
                    },
                    child: Text(S.current.delete),
                  ),
                ),
              TvFocusEffect(
                focusRadius: 13,
                onFocusChange: _onFocusChange,
                onSelect: !widget.active ? widget.onUse : () {},
                child: TextButton(
                  // 使用中是当前选中态：主题色加粗，与普通按钮区分。
                  style: _buttonStyle(emphasized: widget.active),
                  onFocusChange: _onFocusChange,
                  onPressed: !widget.active ? widget.onUse : () {},
                  child: Text(widget.active ? S.current.inUse : S.current.setDefault),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 编辑订阅链接弹窗：主体 + query 参数逐个输入框，保存时重新拼接。
class _EditLinkDialog extends StatefulWidget {
  final String link;
  const _EditLinkDialog({required this.link});

  @override
  State<_EditLinkDialog> createState() => _EditLinkDialogState();
}

class _EditLinkDialogState extends State<_EditLinkDialog> {
  late final SubscriptionLinkParts _parts = SubscriptionAddUtil.splitLink(widget.link);
  late final TextEditingController _baseController = TextEditingController(text: _parts.base);
  late final TextEditingController _tlController = TextEditingController(
    text: _parts.rawParams.where((e) => e.key == 'tl').firstOrNull?.value ?? '',
  );
  late final TextEditingController _uaController = TextEditingController(
    text: _parts.rawParams.where((e) => e.key == 'ua').firstOrNull?.value ?? '',
  );

  @override
  void dispose() {
    _baseController.dispose();
    _tlController.dispose();
    _uaController.dispose();
    super.dispose();
  }

  /// 主体与 tl/ua 可改，其余参数原文保留拼接。
  String _joined() => SubscriptionAddUtil.withTlUa(widget.link, tl: _tlController.text, ua: _uaController.text, base: _baseController.text);

  Widget _field({required String label, required TextEditingController controller, bool autofocus = false, bool readOnly = false}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: TextField(
        autofocus: autofocus,
        readOnly: readOnly,
        cursorColor: AppTheme.accent,
        controller: controller,
        maxLines: null,
        style: const TextStyle(color: Colors.white),
        decoration: InputDecoration(
          labelText: label,
          labelStyle: const TextStyle(color: Colors.white70),
          hintText: S.current.addFiledHintText,
          hintStyle: const TextStyle(color: Colors.white38),
          enabledBorder: OutlineInputBorder(
            borderSide: BorderSide(color: AppTheme.accent.withValues(alpha: 0.35)),
            borderRadius: BorderRadius.circular(10),
          ),
          focusedBorder: OutlineInputBorder(
            borderSide: BorderSide(color: AppTheme.accent),
            borderRadius: BorderRadius.circular(10),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      backgroundColor: const Color(0xFF1F242D),
      title: Text(S.current.edit, style: const TextStyle(color: Colors.white, fontSize: 20)),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _field(label: S.current.editLinkBase, controller: _baseController, autofocus: true),
              _field(label: 'tl（订阅名称）', controller: _tlController),
              _field(label: 'ua（User-Agent）', controller: _uaController),
              // 已有其他参数逐个只读展示，不遗漏、不可改。
              for (final param in _parts.rawParams)
                if (param.key != 'tl' && param.key != 'ua')
                  _field(
                    label: '${param.key}（只读）',
                    controller: TextEditingController(text: param.value),
                    readOnly: true,
                  ),
              if (_parts.fragment.isNotEmpty)
                _field(
                  label: '#fragment（只读）',
                  controller: TextEditingController(text: _parts.fragment),
                  readOnly: true,
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(S.current.dialogCancel, style: const TextStyle(fontSize: 14)),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, _joined()),
          child: Text(S.current.dialogConfirm, style: const TextStyle(fontSize: 14)),
        ),
      ],
    );
  }
}
