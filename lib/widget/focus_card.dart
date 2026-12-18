import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../entity/sub_scribe_model.dart';
import '../util/app_theme.dart';
import '../generated/l10n.dart';

class FocusCard extends StatefulWidget {
  final SubScribeModel model;
  final GestureTapCallback? onDelete;
  final GestureTapCallback? onUse;
  final ValueChanged<String>? onEdit;

  /// 是否为当前首页真正激活的订阅。不能直接用 model.selected 判断：
  /// 影视激活时，直播默认源的 selected 会保留，但它不是“使用中”。
  final bool active;

  /// 横屏两列时的紧凑排版：内边距/字号收紧，标题与时间单行省略，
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
      textStyle: emphasized ? const TextStyle(fontWeight: FontWeight.w600) : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final compact = widget.compact;
    return Container(
      padding: compact
          ? const EdgeInsets.only(top: 16, left: 16, right: 6, bottom: 8)
          : const EdgeInsets.only(top: 20, left: 20, right: 10, bottom: 12),
      decoration: BoxDecoration(
        color: widget.active ? AppTheme.bright.withValues(alpha: 0.5) : const Color(0xFF2B2D30),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        // 紧凑（两列同行等高）时撑满高度，按钮靠 Spacer 底对齐。
        mainAxisSize: compact ? MainAxisSize.max : MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (widget.model.local == true)
                Container(
                  margin: const EdgeInsets.only(right: 10),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                  // 本地标签跟随主题色深档，与影视标签同色系，不用杂色。
                  decoration: BoxDecoration(color: AppTheme.deep, borderRadius: BorderRadius.circular(4)),
                  child: Text(S.current.vodLocal, style: const TextStyle(color: Colors.white, fontSize: 12)),
                ),
              Expanded(
                child: Text(
                  _calcLinkName(),
                  style: TextStyle(fontSize: compact ? 17 : 20),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          SizedBox(height: compact ? 10 : 12),
          Text(
            '${S.current.createTime}：${widget.model.time}',
            style: TextStyle(color: Colors.white.withValues(alpha: 0.5), fontSize: compact ? 13 : 14),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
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
                          backgroundColor: const Color(0xFF393B40),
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
                          backgroundColor: const Color(0xFF393B40),
                          content: Text(S.current.dialogDeleteContent, style: const TextStyle(color: Colors.white, fontSize: 20)),
                          actions: [
                            TextButton(
                              style: _buttonStyle(),
                              autofocus: true,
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
