import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../entity/sub_scribe_model.dart';
import '../util/app_theme.dart';
import '../util/env_util.dart';
import '../generated/l10n.dart';
import '../setting/setting_pane_style.dart';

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

  String _calcLinkName() {
    if (widget.model.link == 'default') {
      return S.current.defaultText;
    }
    if (widget.model.link!.contains('?')) {
      final tl = Uri.parse(widget.model.link!).queryParameters['tl'];
      if (tl != null) {
        return tl;
      }
    }
    if (widget.model.local == true) {
      return p.basename(widget.model.link ?? '');
    }
    return widget.model.link!.split('?').first.split('/').last.toString();
  }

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
    );
  }

  @override
  Widget build(BuildContext context) {
    final compact = widget.compact;
    return Container(
      padding: compact
          ? const EdgeInsets.only(top: 12, left: 12, right: 6, bottom: 8)
          : const EdgeInsets.only(top: 12, left: 12, right: 10, bottom: 8),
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
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  _calcLinkName(),
                  style: const TextStyle(fontSize: 16, color: Colors.white),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (widget.model.local == true) ...[
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(color: AppTheme.accent.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(999)),
                  child: Text(S.current.vodLocal, style: TextStyle(color: AppTheme.accent, fontSize: 12)),
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.only(left: 54),
            child: Text(
              '${S.current.createTime}：${widget.model.time}',
              style: const TextStyle(color: Colors.white54, fontSize: 13),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (compact) const Spacer() else const SizedBox(height: 12),
          if (compact) const SizedBox(height: 6),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Spacer(),
              if (widget.model.link != 'default' && widget.model.local != true)
                TextButton(
                  style: _buttonStyle(),
                  onPressed: () async {
                    final sureNode = FocusNode();
                    final newLink = await showDialog<String>(
                      context: context,
                      builder: (context) {
                        final controller = TextEditingController(text: widget.model.link);
                        return AlertDialog(
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                          backgroundColor: const Color(0xFF1F242D),
                          title: Text(S.current.edit, style: const TextStyle(color: Colors.white, fontSize: 20)),
                          content: SingleChildScrollView(
                            child: TextField(
                              autofocus: true,
                              cursorColor: AppTheme.accent,
                              controller: controller,
                              maxLines: null,
                              textInputAction: TextInputAction.done,
                              style: const TextStyle(color: Colors.white),
                              scrollPadding: const EdgeInsets.only(bottom: 200),
                              decoration: InputDecoration(
                                hintText: S.current.addFiledHintText,
                                hintStyle: const TextStyle(color: Colors.white70),
                                enabledBorder: OutlineInputBorder(
                                  borderSide: const BorderSide(color: Colors.white30),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                focusedBorder: OutlineInputBorder(
                                  borderSide: BorderSide(color: AppTheme.accent),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                              ),
                              onSubmitted: (value) {
                                sureNode.requestFocus();
                              },
                              onEditingComplete: () {
                                sureNode.requestFocus();
                              },
                            ),
                          ),
                          actions: [
                            TextButton(
                              style: _buttonStyle(),
                              autofocus: false,
                              onPressed: () {
                                Navigator.pop(context);
                              },
                              child: Text(S.current.dialogCancel, style: const TextStyle(fontSize: 14)),
                            ),
                            TextButton(
                              style: _buttonStyle(),
                              autofocus: false,
                              focusNode: sureNode,
                              onPressed: () {
                                Navigator.pop(context, controller.text.trim());
                              },
                              child: Text(S.current.dialogConfirm, style: const TextStyle(fontSize: 14)),
                            ),
                          ],
                        );
                      },
                    );
                    if (newLink != null && newLink.isNotEmpty) {
                      widget.onEdit?.call(newLink);
                    }
                  },
                  child: Text(S.current.edit),
                ),
              if (!widget.active && widget.model.link != 'default')
                TextButton(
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
                            TextButton(
                              style: _buttonStyle(),
                              autofocus: EnvUtil.isTV(),
                              onPressed: () {
                                Navigator.pop(context, false);
                              },
                              child: Text(S.current.dialogCancel, style: const TextStyle(fontSize: 17)),
                            ),
                            TextButton(
                              style: _buttonStyle(),
                              onPressed: () {
                                Navigator.pop(context, true);
                              },
                              child: Text(S.current.dialogConfirm, style: const TextStyle(fontSize: 17)),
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
              TextButton(
                // 使用中是当前选中态：主题色加粗，与普通按钮区分。
                style: _buttonStyle(emphasized: widget.active),
                onFocusChange: _onFocusChange,
                onPressed: !widget.active ? widget.onUse : () {},
                child: Text(widget.active ? S.current.inUse : S.current.setDefault),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
