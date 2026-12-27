import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../widget/app_focusable.dart';
import '../widget/icon_label.dart';

import 'package:dpad/dpad.dart';
import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:encrypt/encrypt.dart' as encrypt_pkg;
import 'package:material_ui/material_ui.dart';

import '../generated/l10n.dart';
import '../plugin/plugin_models.dart';
import '../util/app_theme.dart';
import '../util/env_util.dart';
import '../widget/app_loading.dart';
import '../widget/app_toast.dart';

export '../widget/app_loading.dart';
export '../widget/app_toast.dart' show AppToastKind;
import 'episode_groups.dart';

/// 影视界面的三种形态，和直播源同一套分工：
/// - [phonePortrait] 手机竖屏：触摸优先，顶部栏 + 右上角设置，
///   没有遥控器，不按遥控焦点设计；
/// - [phoneLandscape] 手机横屏：大屏布局，左侧栏导航，
///   触摸与方向键都能用；
/// - [tv] 安卓 TV：永远大屏遥控 UI，焦点高亮放大、字号间距更大。
enum VodForm { phonePortrait, phoneLandscape, tv }

VodForm vodFormOf(BuildContext context) {
  if (EnvUtil.isTV()) return VodForm.tv;
  // 桌面端按大屏布局处理（键鼠操作，不走遥控焦点），手机按横竖屏切换。
  if (!EnvUtil.isMobile) return VodForm.tv;
  return MediaQuery.orientationOf(context) == Orientation.portrait ? VodForm.phonePortrait : VodForm.phoneLandscape;
}

extension VodFormX on VodForm {
  bool get isPortrait => this == VodForm.phonePortrait;
  bool get isTv => this == VodForm.tv;

  /// 遥控焦点只给安卓 TV；桌面键鼠、手机触摸都不占焦点。
  bool get usesRemoteFocus => EnvUtil.isTV();

  /// 页面左右边距：电视要留安全区，竖屏贴边。
  double get pagePadding => switch (this) {
    VodForm.phonePortrait => 16,
    VodForm.phoneLandscape => 24,
    VodForm.tv => 48,
  };

  /// 海报网格列数（旧入口，竖屏/兜底用）。
  /// 横屏/TV 首页请用 [VodLandscapeMetrics.posterColumnsFor]，
  /// 它按内容区宽度（扣侧栏与边距）和目标卡宽推导，不写死列数。
  int posterColumns(double width) => switch (this) {
    VodForm.phonePortrait => 3,
    VodForm.phoneLandscape => width > 1000 ? 6 : 5,
    VodForm.tv => width > 1500 ? 7 : 6,
  };
}

/// 横屏首页布局指标：按可用宽高分档，兼顾大小屏幕。
///
/// 断点策略（逻辑像素）：
/// - 手机小横屏（高 < 430，如 640×360、844×390、915×412）：
///   顶栏高 62、边距 16，栏目卡约 112 宽，
///   一屏能看到一整栏 + 下一栏标题，不被大卡挤压；
/// - 手机大横屏/小平板（宽 < 1050 且高 < 620）：
///   顶栏高 68、边距 20、卡约 138；
/// - 平板横屏（高 ≥ 620 或宽 ≥ 1100）：顶栏高 68、边距 28、卡约 152，
///   字号间距放大，不显空；
/// - 安卓 TV 720p 档（高 ≤ 600，常见 960×540）：顶栏高 70、边距 36、
///   卡约 150；1080p 档（高 ≤ 800）：顶栏高 72、边距 44、卡约 164；
///   更大：顶栏高 80、边距 52、卡约 180。TV 保留安全边距与大字号，
///   遥控焦点尺寸不缩水。
///
/// 网格列数不写死：以目标卡宽反推列数并钳制，卡宽落在
/// 104–196 之间，小屏不挤成细条、大屏不稀疏成巨卡。
class VodLandscapeMetrics {
  final VodForm form;
  final Size screen;

  /// 是否小高度横屏（手机横屏）：纵向空间最紧，优先压缩纵向占用。
  final bool compactHeight;

  final double brandSize;
  final double pagePadding;
  final double sourceBarHeight;
  final double chipBarHeight;
  final double chipFontSize;
  final double chipHPadding;
  final double actionIconSize;
  final double actionLabelSize;
  final double brandTitleSize;
  final double sectionTitleSize;
  final double cardTitleSize;
  final double cardSubtitleSize;
  final double gridSpacing;
  final double gridMainSpacing;

  /// 网格目标卡宽（反推列数用）。
  final double targetCardWidth;

  const VodLandscapeMetrics._({
    required this.form,
    required this.screen,
    required this.compactHeight,
    required this.brandSize,
    required this.pagePadding,
    required this.sourceBarHeight,
    required this.chipBarHeight,
    required this.chipFontSize,
    required this.chipHPadding,
    required this.actionIconSize,
    required this.actionLabelSize,
    required this.brandTitleSize,
    required this.sectionTitleSize,
    required this.cardTitleSize,
    required this.cardSubtitleSize,
    required this.gridSpacing,
    required this.gridMainSpacing,
    required this.targetCardWidth,
  });

  factory VodLandscapeMetrics.of(BuildContext context) =>
      VodLandscapeMetrics.resolve(vodFormOf(context), MediaQuery.sizeOf(context), textScale: MediaQuery.textScalerOf(context).scale(1));

  /// Tab 胶囊实际高度：文字行高（字号×1.3）+ 上下内边距 9×2 + 描边 2×2。
  /// 顶栏/胶囊条高度必须容纳它 × 焦点放大 1.07 + 上下光晕留白，
  /// 否则横滑列表的视口会把胶囊上下裁掉（各档数值按此验算）。
  double get chipHeight => chipFontSize * 1.3 + 22;

  VodLandscapeMetrics _withBarHeights(double source, double chip) => VodLandscapeMetrics._(
    form: form,
    screen: screen,
    compactHeight: compactHeight,
    brandSize: brandSize,
    pagePadding: pagePadding,
    sourceBarHeight: source,
    chipBarHeight: chip,
    chipFontSize: chipFontSize,
    chipHPadding: chipHPadding,
    actionIconSize: actionIconSize,
    actionLabelSize: actionLabelSize,
    brandTitleSize: brandTitleSize,
    sectionTitleSize: sectionTitleSize,
    cardTitleSize: cardTitleSize,
    cardSubtitleSize: cardSubtitleSize,
    gridSpacing: gridSpacing,
    gridMainSpacing: gridMainSpacing,
    targetCardWidth: targetCardWidth,
  );

  factory VodLandscapeMetrics.resolve(VodForm form, Size screen, {double textScale = 1}) {
    final metrics = VodLandscapeMetrics._resolveTier(form, screen);
    // 用户调大字号时胶囊文字变高，顶栏/胶囊条同步抬高防裁切（封顶 1.25 倍）。
    final scale = textScale.isFinite ? textScale.clamp(1.0, 1.25) : 1.0;
    if (scale <= 1.0) return metrics;
    return metrics._withBarHeights(metrics.sourceBarHeight * scale, metrics.chipBarHeight * scale);
  }

  factory VodLandscapeMetrics._resolveTier(VodForm form, Size screen) {
    final w = screen.width.isFinite && screen.width > 0 ? screen.width : 800.0;
    final h = screen.height.isFinite && screen.height > 0 ? screen.height : 400.0;
    final size = Size(w, h);
    if (form.isTv) {
      if (h <= 600) {
        return VodLandscapeMetrics._(
          form: form,
          screen: size,
          compactHeight: false,
          brandSize: 36,
          pagePadding: 36,
          sourceBarHeight: 56,
          chipBarHeight: 54,
          chipFontSize: 15,
          chipHPadding: 18,
          actionIconSize: 26,
          actionLabelSize: 14,
          brandTitleSize: 18,
          sectionTitleSize: 21,
          cardTitleSize: 16,
          cardSubtitleSize: 13,
          gridSpacing: 16,
          gridMainSpacing: 20,
          targetCardWidth: 150,
        );
      }
      if (h <= 800) {
        return VodLandscapeMetrics._(
          form: form,
          screen: size,
          compactHeight: false,
          brandSize: 40,
          pagePadding: 44,
          sourceBarHeight: 58,
          chipBarHeight: 56,
          chipFontSize: 16,
          chipHPadding: 20,
          actionIconSize: 28,
          actionLabelSize: 15,
          brandTitleSize: 19,
          sectionTitleSize: 23,
          cardTitleSize: 17,
          cardSubtitleSize: 14,
          gridSpacing: 18,
          gridMainSpacing: 22,
          targetCardWidth: 164,
        );
      }
      return VodLandscapeMetrics._(
        form: form,
        screen: size,
        compactHeight: false,
        brandSize: 44,
        pagePadding: 52,
        sourceBarHeight: 62,
        chipBarHeight: 60,
        chipFontSize: 17,
        chipHPadding: 22,
        actionIconSize: 30,
        actionLabelSize: 16,
        brandTitleSize: 20,
        sectionTitleSize: 24,
        cardTitleSize: 17,
        cardSubtitleSize: 14,
        gridSpacing: 20,
        gridMainSpacing: 24,
        targetCardWidth: 180,
      );
    }
    if (form.isPortrait) {
      // 竖屏不走横屏指标，给一组与旧版一致的兜底值，避免误用时变形。
      return VodLandscapeMetrics._(
        form: form,
        screen: size,
        compactHeight: false,
        brandSize: 32,
        pagePadding: 16,
        sourceBarHeight: 56,
        chipBarHeight: 52,
        chipFontSize: 14,
        chipHPadding: 16,
        actionIconSize: 22,
        actionLabelSize: 13,
        brandTitleSize: 15,
        sectionTitleSize: 18,
        cardTitleSize: 14,
        cardSubtitleSize: 12,
        gridSpacing: 12,
        gridMainSpacing: 16,
        targetCardWidth: 128,
      );
    }
    // 手机横屏三档。
    if (h < 430 || w < 760) {
      return VodLandscapeMetrics._(
        form: form,
        screen: size,
        compactHeight: true,
        brandSize: 28,
        pagePadding: 16,
        sourceBarHeight: 52,
        chipBarHeight: 50,
        chipFontSize: 13,
        chipHPadding: 13,
        actionIconSize: 20,
        actionLabelSize: 11,
        brandTitleSize: 13,
        sectionTitleSize: 16,
        cardTitleSize: 13,
        cardSubtitleSize: 11.5,
        gridSpacing: 10,
        gridMainSpacing: 14,
        targetCardWidth: 124,
      );
    }
    if (w < 1050 && h < 620) {
      return VodLandscapeMetrics._(
        form: form,
        screen: size,
        compactHeight: false,
        brandSize: 30,
        pagePadding: 20,
        sourceBarHeight: 56,
        chipBarHeight: 54,
        chipFontSize: 14,
        chipHPadding: 15,
        actionIconSize: 22,
        actionLabelSize: 12,
        brandTitleSize: 14,
        sectionTitleSize: 17,
        cardTitleSize: 14,
        cardSubtitleSize: 12,
        gridSpacing: 12,
        gridMainSpacing: 16,
        targetCardWidth: 138,
      );
    }
    return VodLandscapeMetrics._(
      form: form,
      screen: size,
      compactHeight: false,
      brandSize: 34,
      pagePadding: 28,
      sourceBarHeight: 56,
      chipBarHeight: 54,
      chipFontSize: 14,
      chipHPadding: 16,
      actionIconSize: 24,
      actionLabelSize: 13,
      brandTitleSize: 16,
      sectionTitleSize: 19,
      cardTitleSize: 15,
      cardSubtitleSize: 12.5,
      gridSpacing: 14,
      gridMainSpacing: 18,
      targetCardWidth: 152,
    );
  }

  /// 内容区可用宽（顶栏布局内容全宽，只扣左右边距），网格/栏目行估算用。
  double get contentWidth => (screen.width - pagePadding * 2).clamp(200.0, double.infinity);

  /// 卡片文字区高度（海报下间距 8 + 标题 + 副标题 + 底部留白 6），
  /// 栏目行高/网格宽高比共用。标题左右各留 8 内边距，
  /// 聚焦/悬停描边框住整卡时文字不紧贴框线。
  double get cardTextHeight => 8 + cardTitleSize * 1.25 + cardSubtitleSize * 1.3 + 6;

  /// 海报网格列数：按内容宽与目标卡宽反推，钳制 3–8 列。
  int posterColumnsFor(double availableWidth) {
    final avail = availableWidth.isFinite && availableWidth > 0 ? availableWidth : contentWidth;
    final cols = ((avail + gridSpacing) / (targetCardWidth + gridSpacing)).round();
    return cols.clamp(form.isTv ? 4 : 3, 9);
  }

  /// 网格实际卡宽（列数定下后均分）。
  double gridCardWidth(double availableWidth) {
    final cols = posterColumnsFor(availableWidth);
    return (availableWidth - gridSpacing * (cols - 1)) / cols;
  }

  /// 网格宽高比：海报 2:3 + 文字区，卡越宽文字占比越小，不写死 0.60
  /// （写死时小卡海报被压扁、大卡底部留空）。
  double gridAspectFor(double cardWidth) => cardWidth / (cardWidth * 1.5 + cardTextHeight);

  /// 栏目横滑行卡宽：按可见张数均分并钳制，下一张露边提示可滑。
  double sectionCardWidthFor(double availableWidth) {
    final avail = availableWidth.isFinite && availableWidth > 0 ? availableWidth : contentWidth;
    // 可见张数随内容宽走（目标卡宽反推 + 0.35 张露边），
    // 小屏约 5 张、大屏 7 张以上，卡宽始终接近目标值。
    final visible = (avail + gridSpacing) / (targetCardWidth + gridSpacing) + 0.35;
    final raw = (avail - gridSpacing * (visible - 1)) / visible;
    return raw.clamp(104.0, form.isTv ? 196.0 : 168.0);
  }

  /// 栏目行高：海报 2:3 + 文字区，与实际卡宽联动不裁副标题。
  double sectionRailHeightFor(double cardWidth) => cardWidth * 1.5 + cardTextHeight;

  /// 影视直播频道网格列数：频道卡是横卡，目标宽比海报大。
  int liveColumnsFor(double availableWidth) {
    final target = form.isTv ? 300.0 : (compactHeight ? 248.0 : 272.0);
    final cols = ((availableWidth + 14) / (target + 14)).round();
    return cols.clamp(2, 5);
  }
}

/// 影视深色配色，首页/详情/播放控制层统一。
abstract final class VodColors {
  static const background = Color(0xFF0B0D10);
  static const surface = Color(0xFF161A20);
  static const surfaceHigh = Color(0xFF1F242D);

  /// 强调色跟随用户主题色（设置-外观-主题色），不再写死红。
  /// accent 深底文字/图标/下划线，brandRed 深档徽标/骨架，
  /// brandRedBright 实心填充档（白字可读）；名字保留兼容既有调用。
  static Color get accent => AppTheme.accent;
  static Color get brandRed => AppTheme.deep;
  static Color get brandRedBright => AppTheme.bright;

  /// 猫头鹰奶白色，占位首字/徽标图标用。
  static const cream = Color(0xFFF6E7CE);
  static const score = Color(0xFFFFB020);
  static const textPrimary = Colors.white;
  static const textSecondary = Color(0xFFA9B3C0);
  static const divider = Color(0xFF232830);
}

/// 影视 UI 动效统一参数：时长克制、曲线一致，低端盒子也跑得动。
/// 只用位移/缩放/透明度，不做重模糊和大面积阴影动画。
abstract final class VodMotion {
  static const fast = Duration(milliseconds: 180);
  static const normal = Duration(milliseconds: 260);
  static const slow = Duration(milliseconds: 340);
  static const curve = Curves.easeOutCubic;

  /// 系统开了「减少动画」时直接到位，不播动画。
  static bool reduced(BuildContext context) => MediaQuery.disableAnimationsOf(context);
  static Duration duration(BuildContext context, Duration value) => reduced(context) ? Duration.zero : value;
}

/// 触摸按压反馈：按下缩到 0.96，松开/取消回弹。
/// 用 Listener 旁听指针，不抢子件的点击/滚动手势。
class VodPressable extends StatefulWidget {
  final Widget child;
  final double pressedScale;
  final bool enabled;
  const VodPressable({super.key, required this.child, this.pressedScale = 0.96, this.enabled = true});

  @override
  State<VodPressable> createState() => _VodPressableState();
}

class _VodPressableState extends State<VodPressable> {
  bool _pressed = false;

  void _set(bool value) {
    if (widget.enabled && _pressed != value) setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (_) => _set(true),
      onPointerUp: (_) => _set(false),
      onPointerCancel: (_) => _set(false),
      child: AnimatedScale(
        scale: _pressed ? widget.pressedScale : 1.0,
        duration: VodMotion.duration(context, const Duration(milliseconds: 130)),
        curve: VodMotion.curve,
        child: widget.child,
      ),
    );
  }
}

/// 内容入场：淡入 + 轻微上浮，按序号错开一点。
/// 同一个 [id] 只播一次，列表滚动回收重建时不再反复触发；
/// 序号太靠后（首屏之外）直接显示，避免滚动时一片片闪。
class VodFadeSlideIn extends StatefulWidget {
  final Widget child;
  final int index;

  /// 入场去重标识（如源+栏目+条目 id）；为空时每次构建都播。
  final String? id;
  const VodFadeSlideIn({super.key, required this.child, this.index = 0, this.id});

  @override
  State<VodFadeSlideIn> createState() => _VodFadeSlideInState();
}

class _VodFadeSlideInState extends State<VodFadeSlideIn> with SingleTickerProviderStateMixin {
  static final Set<String> _seen = {};
  AnimationController? _controller;
  late final bool _animate;

  @override
  void initState() {
    super.initState();
    final id = widget.id;
    _animate = widget.index < 12 && (id == null || !_seen.contains(id));
    if (id != null) {
      if (_seen.length > 600) _seen.clear();
      _seen.add(id);
    }
    if (_animate) {
      _controller = AnimationController(vsync: this, duration: const Duration(milliseconds: 420))..forward();
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (!_animate || controller == null || VodMotion.reduced(context)) return widget.child;
    // 每个序号延迟约 45ms 开始，整体仍在半秒内收尾。
    final start = (widget.index * 0.11).clamp(0.0, 0.55);
    final animation = CurvedAnimation(
      parent: controller,
      curve: Interval(start, 1, curve: VodMotion.curve),
    );
    return FadeTransition(
      opacity: animation,
      child: SlideTransition(
        position: Tween(begin: const Offset(0, 0.045), end: Offset.zero).animate(animation),
        child: widget.child,
      ),
    );
  }
}

/// 页面转场：淡入 + 轻微上浮缩放，返回时反向。
/// 首页→详情、详情→播放共用，替代默认生硬跳转。
class VodPageRoute<T> extends PageRouteBuilder<T> {
  VodPageRoute({required WidgetBuilder builder})
    : super(
        transitionDuration: VodMotion.slow,
        reverseTransitionDuration: const Duration(milliseconds: 260),
        pageBuilder: (context, animation, secondaryAnimation) => builder(context),
        transitionsBuilder: (context, animation, secondaryAnimation, child) {
          if (VodMotion.reduced(context)) return child;
          final curved = CurvedAnimation(parent: animation, curve: VodMotion.curve, reverseCurve: Curves.easeInCubic);
          return FadeTransition(
            opacity: curved,
            child: SlideTransition(
              position: Tween(begin: const Offset(0, 0.035), end: Offset.zero).animate(curved),
              child: ScaleTransition(scale: Tween(begin: 0.985, end: 1.0).animate(curved), child: child),
            ),
          );
        },
      );
}

/// 猫头鹰标志小图（应用内 logo 资产）：只作品牌标识用（横屏顶栏、
/// 无台标频道兜底），占位/空状态/错误状态已改用 VodPlaceholders 生成图。
/// 全站固定 cacheWidth 192，图片缓存只解码一份，海报墙再多占位也不重复解码；
/// [opacity] 走颜色调制压暗，不加 Opacity 图层，低端盒子更省。
class VodOwlMark extends StatelessWidget {
  final double size;
  final double opacity;
  const VodOwlMark({super.key, required this.size, this.opacity = 1});

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * 0.24),
      child: Image.asset(
        'assets/images/logo.png',
        width: size,
        height: size,
        cacheWidth: 192,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        color: opacity >= 1 ? null : Color.fromRGBO(255, 255, 255, opacity),
        colorBlendMode: opacity >= 1 ? null : BlendMode.modulate,
      ),
    );
  }
}

/// 生成的占位图资产（暗调红系品牌图，非 logo 水印）：
/// 海报加载/失败=胶片播放、视频加载=复古电视、空/错误=月夜电视。
/// 已按实际使用尺寸压缩为 WebP（海报 400×600、加载 800×450、空状态 480×480，
/// 单张 10KB 内），解码内存小。图片是固定红调品牌色，切换主题色时不跟随，
/// 与 logo 红底同理。assets/images/ 已在 pubspec 整目录登记。
abstract final class VodPlaceholders {
  static const poster = 'assets/images/placeholder_poster.webp';
  static const videoLoading = 'assets/images/placeholder_video_loading.webp';
  static const empty = 'assets/images/placeholder_empty.webp';
}

/// 占位图统一呈现：铺满裁切 + 圆角，固定解码宽避免重复解码。
class VodPlaceholderImage extends StatelessWidget {
  final String asset;
  final double? width;
  final double? height;
  final double radius;
  final int cacheWidth;
  const VodPlaceholderImage({super.key, required this.asset, this.width, this.height, this.radius = 0, this.cacheWidth = 400});

  @override
  Widget build(BuildContext context) {
    final image = Image.asset(asset, width: width, height: height, cacheWidth: cacheWidth, fit: BoxFit.cover, gaplessPlayback: true);
    return radius > 0 ? ClipRRect(borderRadius: BorderRadius.circular(radius), child: image) : image;
  }
}

/// 骨架屏：海报形状的占位块 + 统一微光斜扫（AppShimmer）。
/// 占位块本身静态，不逐块动画，低端盒子也流畅；
/// 系统减少动画时完全静态。
class VodSkeleton extends StatelessWidget {
  /// 竖屏首页栏目行骨架（标题条 + 一行海报），false 为海报网格骨架。
  final bool sectionRows;

  /// 分类页首次加载：竖屏在网格上方预留与真实分类条同高的占位，
  /// 分类数据回来后内容不被分类条顶下去跳动。横屏分类 Tab 在
  /// 顶栏主位，内容区不占位。
  final bool categoryBar;
  const VodSkeleton({super.key, this.sectionRows = false, this.categoryBar = false});

  Widget _block({double? width, double? height, double radius = 8, Widget? child}) {
    return Container(
      width: width,
      height: height,
      // 带一点主题色暖意的深色块，和海报占位渐变同调。
      decoration: BoxDecoration(
        color: Color.alphaBlend(VodColors.brandRed.withValues(alpha: 0.16), VodColors.surface),
        borderRadius: BorderRadius.circular(radius),
      ),
      alignment: Alignment.center,
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    final metrics = VodLandscapeMetrics.of(context);
    // 卡片文字区与真实卡片同高（大屏 metrics.cardTextHeight，
    // 竖屏栏目卡 6 + 标题行 + 副标题行 ≈ 40），骨架行高才和
    // 真实栏目行/网格行对齐，加载完成不跳动。
    final textHeight = form.isPortrait ? 40.0 : metrics.cardTextHeight;
    Widget card() {
      // 与真实海报卡同构：海报 Expanded 占满剩余高度，文字区定高。
      // 大屏卡先内缩预留放大空间，内缩后可用高比「海报 2:3 + 文字区」
      // 少约文字区的 5%（约 2.2px），海报若按 AspectRatio 定高，
      // Column 就会底部溢出这 2.2px；Expanded 让海报吸收差值。
      // 竖屏卡海报下间距 6（portraitHome 卡），大屏 8，与真实卡一致。
      final gap = form.isPortrait ? 6.0 : 8.0;
      final bottom = form.isPortrait ? 0.0 : 6.0;
      final blockTotal = textHeight - gap - 4 - bottom;
      final column = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: _block(radius: form.isPortrait ? 8 : 12)),
          SizedBox(height: gap),
          // 标题块左右内边距与真实卡标题一致（大屏各 8），不贴边。
          Padding(
            padding: EdgeInsets.symmetric(horizontal: form.isPortrait ? 0 : 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _block(height: blockTotal * 0.55, radius: 4),
                const SizedBox(height: 4),
                FractionallySizedBox(widthFactor: 0.6, child: _block(height: blockTotal * 0.45, radius: 4)),
              ],
            ),
          ),
          if (bottom > 0) SizedBox(height: bottom),
        ],
      );
      // 大屏与真实卡同底面，加载完成不跳底色。
      if (form.isPortrait) return column;
      return DecoratedBox(
        decoration: BoxDecoration(color: VodColors.surface, borderRadius: BorderRadius.circular(12)),
        child: ClipRRect(borderRadius: BorderRadius.circular(12), child: column),
      );
    }

    // 按内容区实际高度算要画几栏/几行，铺满整个内容区：
    // 固定 3 栏/2 行在大屏（桌面高窗、TV）下半屏是空的。
    // 多画一栏/一行让底部露半截，与真实列表可滚动的观感一致；
    // 高度无界时（不应发生）退回旧的固定数量。
    if (sectionRows) {
      // 与真实栏目行同形：边距/标题高/标题到行距/卡宽/行高
      // 全部对齐 _HomeSectionsView 大屏与竖屏两套真实排布。
      final pad = form.isPortrait ? 12.0 : metrics.pagePadding;
      final topPad = form.isPortrait ? 14.0 : (metrics.compactHeight ? 12.0 : 18.0);
      final headerHeight = form.isPortrait ? 18.0 : metrics.sectionTitleSize;
      final headerGap = form.isPortrait ? 10.0 : (metrics.compactHeight ? 8.0 : 12.0);
      // 栏间距：竖屏栏底 18；大屏下一栏标题的顶部内边距即栏间距。
      final sectionGap = form.isPortrait ? 18.0 : topPad;
      return LayoutBuilder(
        builder: (context, constraints) {
          final avail = constraints.maxWidth - pad * 2;
          final cardWidth = form.isPortrait ? (avail - 16) / 3.15 : metrics.sectionCardWidthFor(avail);
          final spacing = form.isPortrait ? 8.0 : metrics.gridSpacing;
          final railHeight = cardWidth * 1.5 + textHeight;
          final sectionExtent = headerHeight + headerGap + railHeight + sectionGap;
          final sections = constraints.maxHeight.isFinite
              ? ((constraints.maxHeight - topPad + sectionExtent) / sectionExtent).ceil().clamp(2, 10)
              : 3;
          // 横向张数铺到右边缘并露半张，和真实横滑行一致。
          final count = ((constraints.maxWidth - pad + spacing) / (cardWidth + spacing)).ceil().clamp(3, 14);
          final list = ListView(
            physics: const NeverScrollableScrollPhysics(),
            padding: EdgeInsets.only(top: topPad, bottom: 20),
            children: [
              for (var section = 0; section < sections; section++) ...[
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: pad),
                  child: Row(
                    children: [
                      Container(
                        width: 4,
                        height: headerHeight,
                        decoration: BoxDecoration(color: VodColors.accent, borderRadius: BorderRadius.circular(2)),
                      ),
                      SizedBox(width: form.isPortrait ? 8 : 10),
                      _block(width: 96, height: headerHeight * 0.72, radius: 4),
                    ],
                  ),
                ),
                SizedBox(height: headerGap),
                SizedBox(
                  height: railHeight,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    physics: const NeverScrollableScrollPhysics(),
                    padding: EdgeInsets.symmetric(horizontal: pad),
                    itemCount: count,
                    separatorBuilder: (_, _) => SizedBox(width: spacing),
                    itemBuilder: (context, index) => SizedBox(
                      width: cardWidth,
                      // 与真实海报卡预留的聚焦放大内缩一致，加载完成不跳动。
                      child: form.isPortrait
                          ? card()
                          : Padding(
                              padding: VodFocusShell.focusReserveInsets(width: cardWidth, height: railHeight, form: form),
                              child: card(),
                            ),
                    ),
                  ),
                ),
                SizedBox(height: sectionGap),
              ],
            ],
          );
          return AppShimmer(child: list);
        },
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final pad = form.isPortrait ? form.pagePadding : metrics.pagePadding;
        final topPad = form.isPortrait ? 14.0 : (metrics.compactHeight ? 10.0 : 14.0);
        final avail = constraints.maxWidth - pad * 2;
        final columns = form.isPortrait ? form.posterColumns(constraints.maxWidth) : metrics.posterColumnsFor(avail);
        final crossSpacing = form.isPortrait ? 12.0 : metrics.gridSpacing;
        final mainSpacing = form.isPortrait ? 16.0 : metrics.gridMainSpacing;
        final cardWidth = (avail - crossSpacing * (columns - 1)) / columns;
        final cellHeight = cardWidth * 1.5 + textHeight;
        final rows = constraints.maxHeight.isFinite
            ? ((constraints.maxHeight - topPad + cellHeight + mainSpacing) / (cellHeight + mainSpacing)).ceil().clamp(2, 12)
            : 2;
        final grid = GridView.builder(
          physics: const NeverScrollableScrollPhysics(),
          padding: EdgeInsets.fromLTRB(pad, topPad, pad, 20),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            crossAxisSpacing: crossSpacing,
            mainAxisSpacing: mainSpacing,
            childAspectRatio: cardWidth / cellHeight,
          ),
          itemCount: columns * rows,
          itemBuilder: (context, index) => form.isPortrait
              ? card()
              : Padding(
                  padding: VodFocusShell.focusReserveInsets(width: cardWidth, height: cellHeight, form: form),
                  child: card(),
                ),
        );
        // 分类页竖屏：网格上方预留真实分类条同高（48 + 底边框）占位，
        // Tab 块与真实文字 Tab 同排布，数据回来不跳动。
        final Widget content = categoryBar && form.isPortrait
            ? Column(
                children: [
                  Container(
                    height: 48,
                    decoration: const BoxDecoration(
                      border: Border(bottom: BorderSide(color: VodColors.divider)),
                    ),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      physics: const NeverScrollableScrollPhysics(),
                      padding: EdgeInsets.symmetric(horizontal: pad, vertical: 4),
                      child: Row(
                        children: [
                          for (final width in [52.0, 68.0, 56.0, 76.0, 60.0]) ...[
                            Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                _block(width: width, height: 16, radius: 4),
                                const SizedBox(height: 5),
                                Container(
                                  width: width == 52 ? 22 : 0,
                                  height: 3,
                                  decoration: BoxDecoration(color: VodColors.accent, borderRadius: BorderRadius.circular(2)),
                                ),
                              ],
                            ),
                            const SizedBox(width: 20),
                          ],
                        ],
                      ),
                    ),
                  ),
                  Expanded(child: grid),
                ],
              )
            : grid;
        return AppShimmer(child: content);
      },
    );
  }
}

/// 带按压回弹的图标按钮（搜索/设置/播放控制层通用）。
class VodIconButton extends StatelessWidget {
  final IconData icon;
  final String? tooltip;
  final VoidCallback? onPressed;
  final Color? color;
  final double size;
  const VodIconButton({super.key, required this.icon, this.tooltip, this.onPressed, this.color, this.size = 24});

  @override
  Widget build(BuildContext context) {
    return TvFocusEffect(
      // IconButton 圆形钮：微光/高亮走圆形框，不用固定 14 矩形框。
      focusRadius: 999,
      onSelect: onPressed,
      semanticLabel: tooltip,
      child: VodPressable(
        pressedScale: 0.88,
        enabled: onPressed != null,
        child: IconButton(
          tooltip: tooltip,
          onPressed: onPressed,
          icon: AnimatedSwitcher(
            duration: VodMotion.duration(context, VodMotion.fast),
            transitionBuilder: (child, animation) => ScaleTransition(
              scale: animation,
              child: FadeTransition(opacity: animation, child: child),
            ),
            child: Icon(icon, key: ValueKey(icon), size: size, color: color),
          ),
        ),
      ),
    );
  }
}

/// 胶囊选项（源 Tab / 分类 / 线路 / 选集通用）。
/// TV 可遥控聚焦，桌面悬停、手机触摸，呈现一致。
class VodChip extends StatelessWidget {
  final String title;
  final bool selected;
  final bool autofocus;

  /// 出现即抢焦，透传 AppFocusable.grabFocus。
  final bool grabFocus;

  /// 区域入口项：从区域外进入时显式落焦到它（如内容区走到顶
  /// 上移落回选中的源 Tab，而不是上方就近的 Tab）。
  final bool entry;

  /// 外部焦点节点（清理后把焦点落回剩余入口等场景）；竖屏触摸不占焦点，忽略。
  final FocusNode? focusNode;
  final bool enabled;
  final IconData? icon;
  final VoidCallback? onTap;

  /// 大屏遥控焦点变化回调（源 Tab 居中滚动用）；竖屏不触发。
  final ValueChanged<bool>? onFocusChange;

  /// 横滑 Tab/胶囊行传 true：TV 焦点落入时自动横向居中滚动，
  /// 后面的 Tab 提前露出来，不用手滑。竖屏触摸不占焦点，
  /// 点选居中由行自己处理。
  final bool centerOnFocus;

  /// TV 方向键拦截（返回 true 表示已处理）：标题行右侧按钮等
  /// 空间导航够不到的位置，靠显式落焦与相邻行互通。
  final bool Function(TraversalDirection direction)? onDirection;

  /// 横屏首页按屏幕档位传字号/横向内边距；不传走旧默认（详情/播放页不变）。
  final double? fontSize;
  final double? hPadding;

  /// 纵向内边距；详情页播放钮传 15 与竖屏同高（图标 24 + 上下 15 = 54）。
  final double? vPadding;

  /// 图标尺寸；不传走旧默认 16（详情页播放钮传 24 与竖屏一致）。
  final double? iconSize;

  /// 圆角半径；不传走旧默认 999 胶囊（详情页播放钮传 12 与竖屏一致），
  /// 焦点框/微光同此半径贴合形状。
  final double? borderRadius;

  /// 长按钮（外层给固定宽度）时内容居中；默认内容贴左
  /// 按文字宽度收缩。只在有确定宽度约束时传 true。
  final bool centerContent;

  /// 文字超宽省略（详情大屏播放钮 min/max 自适应宽度时传 true）；
  /// 默认 false，其他 Chip 行为不变。
  final bool flexibleLabel;
  const VodChip({
    super.key,
    required this.title,
    this.selected = false,
    this.autofocus = false,
    this.grabFocus = false,
    this.entry = false,
    this.focusNode,
    this.enabled = true,
    this.icon,
    this.onTap,
    this.onFocusChange,
    this.centerOnFocus = false,
    this.onDirection,
    this.fontSize,
    this.hPadding,
    this.vPadding,
    this.iconSize,
    this.borderRadius,
    this.centerContent = false,
    this.flexibleLabel = false,
  });

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    Widget chip(bool focused, [bool pressed = false]) {
      final bg = !enabled
          ? VodColors.surface
          : selected
          ? VodColors.brandRedBright
          : focused
          ? VodColors.surfaceHigh
          : VodColors.surface;
      final fg = !enabled
          ? VodColors.textSecondary.withValues(alpha: 0.72)
          : selected || focused
          ? Colors.white
          : VodColors.textSecondary;
      return AnimatedScale(
        // TV 遥控焦点由飞移高亮贴边呈现，组件不再自放大，
        // 否则组件长出高亮框、高亮内缩成双层（详情 Play 钮）。
        // 长按钮放大 1.07 会横向溢出，只保留按下反馈。
        scale: pressed ? 0.94 : (focused && !form.usesRemoteFocus && !centerContent ? 1.07 : 1.0),
        duration: VodMotion.duration(context, const Duration(milliseconds: 180)),
        curve: VodMotion.curve,
        child: AnimatedContainer(
          duration: VodMotion.duration(context, VodMotion.normal),
          curve: VodMotion.curve,
          alignment: centerContent ? Alignment.center : null,
          padding: EdgeInsets.symmetric(horizontal: hPadding ?? (form.isTv ? 22 : 16), vertical: vPadding ?? 9),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(borderRadius ?? 999),
            boxShadow: focused && !form.usesRemoteFocus
                ? [BoxShadow(color: VodColors.accent.withValues(alpha: 0.45), blurRadius: 18)]
                : null,
          ),
          child: IconLabel(
            icon: icon,
            iconSize: iconSize ?? 16,
            label: title,
            flexible: flexibleLabel,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: fg,
              fontSize: fontSize ?? (form.isTv ? 17 : 14),
              fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
            ),
          ),
        ),
      );
    }

    if (form.isPortrait) {
      return VodPressable(
        pressedScale: 0.94,
        enabled: enabled,
        child: InkWell(onTap: enabled ? onTap : null, borderRadius: BorderRadius.circular(borderRadius ?? 999), child: chip(false)),
      );
    }
    return AppFocusable(
      // 焦点框/微光与本体同圆角（默认胶囊 999，播放钮 12），高亮贴边。
      focusRadius: borderRadius ?? 999,
      autofocus: autofocus,
      grabFocus: grabFocus,
      entry: entry,
      focusNode: focusNode,
      tapToSelect: false,
      onFocusChange: onFocusChange,
      centerHorizontalOnFocus: centerOnFocus,
      onDirection: onDirection,
      onSelect: enabled ? onTap : null,
      builder: (context, state, child) => GestureDetector(onTap: enabled ? onTap : null, child: chip(state.focused, state.pressed)),
      child: GestureDetector(onTap: enabled ? onTap : null, child: chip(false)),
    );
  }
}

/// 大屏交互外壳：海报卡、频道卡等共用。TV 遥控聚焦，
/// 桌面悬停放大，手机触摸；竖屏直接返回子件。
class VodFocusShell extends StatelessWidget {
  final bool autofocus;
  final VoidCallback? onTap;

  /// 外部焦点节点（显式落焦回首张卡等场景）；竖屏触摸忽略。
  final FocusNode? focusNode;

  /// TV 方向键拦截（返回 true 表示已处理），见 [VodChip.onDirection]。
  final bool Function(TraversalDirection direction)? onDirection;

  /// 长按（触摸长按 / 安卓 TV 遥控长按确认键）回调，如海报快捷菜单。
  /// 传入后遥控确认改为松手触发（dpad 区分短按/长按的既有机制），
  /// 焦点移动不受影响；不传则保持原有按下即触发。
  final VoidCallback? onLongPress;
  final double radius;

  /// 固定格子（海报网格/栏目行/频道网格）里预留聚焦放大空间：
  /// 先按格子尺寸内缩，放大 1.05 后正好回到格子边界，
  /// 不被列表视口或相邻格子裁剪。内容自适应宽度的按钮不开启。
  final bool reserveFocusScaleSpace;
  final Widget child;
  const VodFocusShell({
    super.key,
    this.autofocus = false,
    this.onTap,
    this.focusNode,
    this.onDirection,
    this.onLongPress,
    this.radius = 12,
    this.reserveFocusScaleSpace = false,
    required this.child,
  });

  /// 聚焦/悬停放大倍率（TV 遥控与桌面悬停一致）。
  static const double focusScale = 1.05;

  /// 聚焦/悬停时向上位移量：只放大 + 上移，不加微光阴影。
  static double focusLift(VodForm form) => form.isTv ? 8.0 : 6.0;

  /// 固定格子里为「放大 + 上移」预留的内缩：
  /// 左右按放大反推；底部同旧内缩，顶部再多留上移量，
  /// 放大上移后顶边正好落在格子边界内，不被视口/相邻格子裁剪。
  /// 骨架屏共用同一计算，加载完成不跳动。
  static EdgeInsets focusReserveInsets({required double width, required double height, required VodForm form}) {
    // TV 遥控聚焦不自放大/上移（飞移高亮贴边），不再预留内缩，
    // 否则海报卡比焦点框小一圈、框内留缝；桌面悬停放大仍预留。
    if (form.usesRemoteFocus) return EdgeInsets.zero;
    final insetX = width.isFinite ? width * (focusScale - 1) / (focusScale + 1) : 0.0;
    if (!height.isFinite) return EdgeInsets.symmetric(horizontal: insetX);
    final insetBottom = height * (focusScale - 1) / (focusScale + 1);
    // 顶边 = insetTop - (focusScale-1)/2 × 内容高 - 上移量 = 0 反推 insetTop。
    final insetTop = (focusLift(form) + (focusScale - 1) / 2 * (height - insetBottom)) / (1 + (focusScale - 1) / 2);
    return EdgeInsets.fromLTRB(insetX, insetTop, insetX, insetBottom);
  }

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    if (form.isPortrait) {
      // 竖屏纯触摸：按下缩放回弹，松开恢复。
      return VodPressable(
        enabled: onTap != null,
        child: InkWell(onTap: onTap, onLongPress: onLongPress, borderRadius: BorderRadius.circular(radius), child: child),
      );
    }
    return AppFocusable(
      // 微光容器与卡片同圆角（显式 highlight 另按放大后同心圆角），
      // 高亮形状探测先命中微光轮廓时也贴卡片边。
      focusRadius: radius,
      autofocus: autofocus,
      focusNode: focusNode,
      onDirection: onDirection,
      // 与全局一致外扩 1 包住内容（2px 环骑在放大后卡片边缘，
      // 上下左右均匀贴合无缝隙）；这里只额外按放大后卡片圆角
      // + 外扩量给同心圆角，四角不跑出。
      highlight: form.usesRemoteFocus
          ? DpadHighlight(
              duration: const Duration(milliseconds: 240),
              curve: Curves.easeOutCubic,
              padding: const EdgeInsets.all(1),
              nudgeOffset: 8,
              effects: [
                DpadHighlightSpotlightEffect(color: VodColors.accent, opacity: 0.16, borderRadius: radius * 1.06 + 1),
                DpadHighlightRingEffect(color: VodColors.accent, width: 2, pressedScale: 0.98, borderRadius: radius * 1.06 + 1),
              ],
            )
          : null,
      // 触摸走内层 GestureDetector，避免一次点击触发两次叠页。
      tapToSelect: false,
      onSelect: onTap,
      onLongSelect: onLongPress,
      builder: (context, state, _) {
        final duration = VodMotion.duration(context, const Duration(milliseconds: 210));
        // 动画只保留放大 + 向上位移，不加微光阴影；
        // TV 遥控聚焦与桌面鼠标悬停一致（state.focused 两种含义同效）。
        final scaled = TweenAnimationBuilder<double>(
          // TV 同 VodChip：飞移高亮贴边，组件不自放大/上移，
          // 否则剧集卡长出高亮框、焦点框内缩圆角不一致。
          tween: Tween(end: state.focused && !state.pressed && !form.usesRemoteFocus ? -focusLift(form) : 0.0),
          duration: duration,
          curve: VodMotion.curve,
          builder: (context, lift, child) => Transform.translate(offset: Offset(0, lift), child: child),
          child: AnimatedScale(
            scale: state.pressed ? 0.97 : (state.focused && !form.usesRemoteFocus ? focusScale : 1.0),
            duration: duration,
            curve: VodMotion.curve,
            child: GestureDetector(
              onTap: onTap,
              onLongPress: onLongPress,
              child: AnimatedContainer(
                duration: VodMotion.duration(context, VodMotion.normal),
                curve: VodMotion.curve,
                decoration: BoxDecoration(borderRadius: BorderRadius.circular(radius)),
                child: child,
              ),
            ),
          ),
        );
        if (!reserveFocusScaleSpace) return scaled;
        // 内缩量按放大 + 上移反推，放大上移后正好落在格子边界内，
        // 不被固定空间裁掉（见 focusReserveInsets）。
        return LayoutBuilder(
          builder: (context, constraints) {
            return Padding(
              padding: focusReserveInsets(width: constraints.maxWidth, height: constraints.maxHeight, form: form),
              child: scaled,
            );
          },
        );
      },
      child: child,
    );
  }
}

/// 一个选集按钮的数据（详情页/播放页共用）。
class VodEpisodeChoice {
  final String label;
  final bool current;
  final bool locked;
  final bool autofocus;
  final VoidCallback? onTap;
  const VodEpisodeChoice({required this.label, this.current = false, this.locked = false, this.autofocus = false, this.onTap});
}

/// 选集流式布局：按钮宽度按集名实测宽度动态生成，不写死列宽。
/// 短集名（如「第1集」）紧凑成小按钮一行排多个；
/// 长集名（如日期命名）按钮自动变宽、单行完整显示，不省略；
/// 集名长到超过整行宽度时按钮继续加宽、独占一行，
/// 整个选集区横向滚动读全，文字永不换行、不截断。
/// 不等宽排布，安卓 TV 遥控按空间位置移动焦点，
/// 上下行按钮宽度不一也能正常落焦。
class VodEpisodeFlow extends StatelessWidget {
  final List<VodEpisodeChoice> choices;
  final double fontSize;
  final double minHeight;

  /// 短集名按钮最小宽度（触摸/遥控目标），长集名按文字加宽。
  final double minWidth;
  final Color currentColor;
  const VodEpisodeFlow({
    super.key,
    required this.choices,
    required this.fontSize,
    required this.minHeight,
    required this.minWidth,
    required this.currentColor,
  });

  /// 按集名实测宽度算按钮宽：文字宽 + 左右内边距，不设上限，
  /// 集名再长按钮也加宽到单行放得下。
  double _buttonWidth(BuildContext context, VodEpisodeChoice choice) {
    final painter = TextPainter(
      text: TextSpan(
        text: choice.label,
        style: TextStyle(fontSize: fontSize, fontWeight: choice.current ? FontWeight.w700 : FontWeight.normal),
      ),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    return EpisodeButtonWidth.resolve(labelWidth: painter.width, minWidth: minWidth);
  }

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        // 右侧留 6 给当前/锁定角标探出不被裁切。
        final available = constraints.maxWidth.isFinite ? constraints.maxWidth - 6 : minWidth;
        final widths = [for (final choice in choices) _buttonWidth(context, choice)];
        // 按可用宽度手动分行（Wrap 会把超宽子项钳到行宽导致文字换行）：
        // 普通按钮一行排多个，超宽集名按钮独占一行且宽度不钳制。
        final rows = <List<int>>[];
        var row = <int>[];
        var rowWidth = 0.0;
        for (var i = 0; i < choices.length; i++) {
          final width = widths[i];
          if (row.isNotEmpty && rowWidth + 10 + width > available) {
            rows.add(row);
            row = [];
            rowWidth = 0;
          }
          rowWidth += (row.isEmpty ? 0 : 10) + width;
          row.add(i);
        }
        if (row.isNotEmpty) rows.add(row);
        var contentWidth = available;
        for (final r in rows) {
          var w = 0.0;
          for (var j = 0; j < r.length; j++) {
            w += (j == 0 ? 0 : 10) + widths[r[j]];
          }
          if (w > contentWidth) contentWidth = w;
        }
        final column = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var r = 0; r < rows.length; r++) ...[
              if (r > 0) const SizedBox(height: 10),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var j = 0; j < rows[r].length; j++) ...[
                    if (j > 0) const SizedBox(width: 10),
                    SizedBox(width: widths[rows[r][j]], child: _button(context, form, choices[rows[r][j]])),
                  ],
                ],
              ),
            ],
          ],
        );
        return Padding(
          padding: const EdgeInsets.only(top: 6),
          // 有超宽集名时整个选集区横向滚动，单行文字横向读全；
          // 没有超宽时不套滚动区，手势与焦点行为和原来一致。
          child: contentWidth > available
              ? SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                  child: SizedBox(
                    width: contentWidth + 6,
                    child: Padding(padding: const EdgeInsets.only(right: 6), child: column),
                  ),
                )
              : Padding(padding: const EdgeInsets.only(right: 6), child: column),
        );
      },
    );
  }

  Widget _button(BuildContext context, VodForm form, VodEpisodeChoice choice) {
    return VodFocusShell(
      radius: 10,
      autofocus: choice.autofocus,
      onTap: choice.locked ? null : choice.onTap,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          AnimatedContainer(
            duration: VodMotion.duration(context, VodMotion.normal),
            curve: VodMotion.curve,
            constraints: BoxConstraints(minHeight: minHeight),
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: choice.current ? currentColor : VodColors.surfaceHigh,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              choice.label,
              // 单行完整显示：按钮宽已按集名实测加宽，
              // 不换行、不省略、不截断。
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.visible,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: fontSize,
                height: 1.25,
                fontWeight: choice.current ? FontWeight.w700 : FontWeight.normal,
                color: choice.locked
                    ? VodColors.textSecondary.withValues(alpha: 0.75)
                    : choice.current
                    ? Colors.white
                    : VodColors.textPrimary,
              ),
            ),
          ),
          if (choice.locked || choice.current) _badge(locked: choice.locked, isTv: form.isTv),
        ],
      ),
    );
  }

  /// 当前集/锁定角标：探出按钮右上角，不占文字宽度。
  Widget _badge({required bool locked, required bool isTv}) {
    final size = isTv ? 20.0 : 18.0;
    return Positioned(
      top: -5,
      right: -5,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: locked ? const Color(0xFF2A3038) : Colors.white,
          shape: BoxShape.circle,
          border: locked ? Border.all(color: VodColors.divider) : null,
          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.35), blurRadius: 4, offset: const Offset(0, 1))],
        ),
        child: Icon(
          locked ? Icons.lock_outline : Icons.play_arrow,
          size: isTv ? 13 : 12,
          color: locked ? VodColors.textSecondary : VodColors.accent,
        ),
      ),
    );
  }
}

/// 分区标题：红色竖条 + 标题 + 数量。
class VodSectionHeader extends StatelessWidget {
  final String title;
  final int? count;
  const VodSectionHeader({super.key, required this.title, this.count});

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    final metrics = VodLandscapeMetrics.of(context);
    final titleSize = form.isPortrait ? 18.0 : metrics.sectionTitleSize;
    return Row(
      children: [
        Container(
          width: 4,
          height: titleSize,
          decoration: BoxDecoration(color: VodColors.accent, borderRadius: BorderRadius.circular(2)),
        ),
        const SizedBox(width: 10),
        Flexible(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: titleSize, fontWeight: FontWeight.w700, color: VodColors.textPrimary),
          ),
        ),
        if (count != null) ...[
          const SizedBox(width: 8),
          Text(
            '$count',
            style: TextStyle(fontSize: form.isTv ? 15 : 13, color: VodColors.textSecondary),
          ),
        ],
      ],
    );
  }
}

/// 空状态统一呈现：月夜电视占位图 + 语义图标小徽标 + 文案，带可选操作按钮。
class VodEmptyState extends StatelessWidget {
  final IconData icon;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;
  const VodEmptyState({super.key, required this.icon, required this.message, this.actionLabel, this.onAction});

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    final metrics = VodLandscapeMetrics.of(context);
    // 小横屏高度紧：占位图缩小并可滚动，避免空状态溢出。
    final imageSize = metrics.compactHeight ? 110.0 : (form.isTv ? 220.0 : 180.0);
    return Center(
      child: SingleChildScrollView(
        padding: EdgeInsets.symmetric(horizontal: 40, vertical: metrics.compactHeight ? 12 : 0),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                VodPlaceholderImage(asset: VodPlaceholders.empty, width: imageSize, height: imageSize, radius: 20, cacheWidth: 480),
                Positioned(
                  right: -10,
                  bottom: -10,
                  child: Container(
                    padding: const EdgeInsets.all(7),
                    decoration: BoxDecoration(
                      color: VodColors.surfaceHigh,
                      shape: BoxShape.circle,
                      border: Border.all(color: VodColors.divider),
                    ),
                    child: Icon(icon, size: 18, color: VodColors.cream),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(color: VodColors.textSecondary, height: 1.5),
            ),
            if (actionLabel != null && onAction != null) ...[
              const SizedBox(height: 20),
              VodChip(title: actionLabel!, autofocus: true, grabFocus: true, onTap: onAction),
            ],
          ],
        ),
      ),
    );
  }
}

/// 封面/海报图统一组件：占位图 → 加载完成淡入 → 失败兜底图。
///
/// 加载中、失败、无海报时统一用胶片播放竖版占位图铺满，
/// 海报区不叠标题首字（主流海报墙做法，标题在海报下方展示）。
/// 头像/频道台标等传了自定义 [fallbackIcon] 的小图不用海报占位图，
/// 保持图标兜底（人物头像失败时显示姓名首字）。
/// [cacheWidth] 限制解码尺寸，低端盒子内存更稳（海报 360、
/// 横版大图 1280、头像 120 左右即可）。
class VodCoverImage extends StatelessWidget {
  final String url;

  /// 封面防盗链头（Referer/User-Agent 等），请求图片时带上。
  final Map<String, String> headers;

  /// 图片变换（如 aes-cbc 解密），有则走自定义 provider 解密后显示。
  final VodImageTransform? transform;
  final BoxFit fit;
  final double? width;
  final double? height;
  final int? cacheWidth;

  /// 仅人物头像等自定义图标小图失败时取首字；海报不显示首字。
  final String fallbackText;
  final IconData fallbackIcon;
  const VodCoverImage({
    super.key,
    required this.url,
    this.headers = const {},
    this.transform,
    this.fit = BoxFit.cover,
    this.width,
    this.height,
    this.cacheWidth,
    this.fallbackText = '',
    this.fallbackIcon = Icons.movie_outlined,
  });

  Widget _placeholder({required bool failed}) {
    final initial = fallbackText.trim().characters.firstOrNull;
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.alphaBlend(VodColors.brandRed.withValues(alpha: 0.22), VodColors.surface),
            VodColors.surface,
            Color.alphaBlend(VodColors.brandRed.withValues(alpha: 0.14), VodColors.background),
          ],
          stops: const [0, 0.55, 1],
        ),
      ),
      alignment: Alignment.center,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final shortest = constraints.biggest.shortestSide;
          final m = shortest.isFinite && shortest > 0 ? shortest : 120.0;
          // 头像/台标等自定义图标的小图：保持图标/首字，只换主题配色。
          if (fallbackIcon != Icons.movie_outlined) {
            return failed && initial != null
                ? Text(
                    initial,
                    style: TextStyle(
                      fontSize: (m * 0.42).clamp(14, 34),
                      fontWeight: FontWeight.w700,
                      color: VodColors.cream.withValues(alpha: 0.85),
                    ),
                  )
                : Icon(
                    fallbackIcon,
                    size: (m * 0.5).clamp(16, 40),
                    color: VodColors.cream.withValues(alpha: failed ? 0.75 : 0.45),
                  );
          }
          // 海报统一占位图铺满整个封面区，加载/失败/无图都不叠首字。
          return const SizedBox.expand(
            child: VodPlaceholderImage(asset: VodPlaceholders.poster, width: double.infinity, height: double.infinity, cacheWidth: 400),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (url.isEmpty) return _placeholder(failed: true);
    final imageTransform = transform;
    if (imageTransform != null && imageTransform.isAesCbc) {
      final provider = _AesCbcImageProvider(url: url, headers: headers, transform: imageTransform);
      return Image(
        image: cacheWidth == null ? provider : ResizeImage(provider, width: cacheWidth),
        fit: fit,
        width: width,
        height: height,
        // 首帧没到之前显示渐变占位，到了淡入，不硬蹦。
        frameBuilder: _frameBuilder,
        errorBuilder: (_, _, _) => _placeholder(failed: true),
      );
    }
    return Image.network(
      url,
      headers: headers.isEmpty ? null : headers,
      fit: fit,
      width: width,
      height: height,
      cacheWidth: cacheWidth,
      frameBuilder: _frameBuilder,
      errorBuilder: (_, _, _) => _placeholder(failed: true),
    );
  }

  Widget _frameBuilder(BuildContext context, Widget child, int? frame, bool wasSynchronouslyLoaded) {
    if (wasSynchronouslyLoaded) return child;
    return Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(child: _placeholder(failed: false)),
        AnimatedOpacity(
          opacity: frame == null ? 0 : 1,
          duration: VodMotion.duration(context, VodMotion.normal),
          curve: VodMotion.curve,
          child: child,
        ),
      ],
    );
  }
}

/// aes-cbc 加密封面：带防盗链头下载密文，解密后交给图片解码。
/// key/iv 为 base64，padding none 不去填充、pkcs7（默认）去填充。
class _AesCbcImageProvider extends ImageProvider<_AesCbcImageProvider> {
  final String url;
  final Map<String, String> headers;
  final VodImageTransform transform;
  const _AesCbcImageProvider({required this.url, required this.headers, required this.transform});

  @override
  Future<_AesCbcImageProvider> obtainKey(ImageConfiguration configuration) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(_AesCbcImageProvider key, ImageDecoderCallback decode) {
    return MultiFrameImageStreamCompleter(codec: _loadCodec(decode), scale: 1);
  }

  Future<ui.Codec> _loadCodec(ImageDecoderCallback decode) async {
    final client = HttpClient();
    try {
      final request = await client.getUrl(Uri.parse(url));
      headers.forEach(request.headers.set);
      final response = await request.close();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException('封面下载失败 ${response.statusCode}', uri: Uri.parse(url));
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in response) {
        builder.add(chunk);
      }
      final plain = _decrypt(builder.takeBytes());
      final buffer = await ui.ImmutableBuffer.fromUint8List(plain);
      return await decode(buffer);
    } finally {
      client.close(force: true);
    }
  }

  Uint8List _decrypt(Uint8List data) {
    Uint8List decodeBase64(String text) {
      final normalized = text.trim().replaceAll('-', '+').replaceAll('_', '/');
      final remainder = normalized.length % 4;
      return base64Decode(remainder == 0 ? normalized : normalized + '=' * (4 - remainder));
    }

    final padding = transform.padding.toLowerCase() == 'none' ? null : 'PKCS7';
    final encrypter = encrypt_pkg.Encrypter(
      encrypt_pkg.AES(encrypt_pkg.Key(decodeBase64(transform.key)), mode: encrypt_pkg.AESMode.cbc, padding: padding),
    );
    return Uint8List.fromList(encrypter.decryptBytes(encrypt_pkg.Encrypted(data), iv: encrypt_pkg.IV(decodeBase64(transform.iv))));
  }

  @override
  bool operator ==(Object other) =>
      other is _AesCbcImageProvider &&
      url == other.url &&
      transform == other.transform &&
      headers.length == other.headers.length &&
      headers.entries.every((e) => other.headers[e.key] == e.value);

  @override
  int get hashCode => Object.hash(url, transform, Object.hashAll(headers.entries.map((e) => Object.hash(e.key, e.value))));
}

/// 滚动预加载相邻封面：列表构建到哪就提前解码后面几张，
/// 滑过去直接显示。全局去重 + 总量封顶，避免低端盒子爆内存；
/// 预加载失败静默（正式显示时还会走兜底图）。
abstract final class VodCoverPrecache {
  static final Set<String> _done = {};
  static const int _cap = 240;

  static void precache(BuildContext context, Iterable<VodImageRef> refs, {int cacheWidth = 360}) {
    for (final ref in refs) {
      if (ref.url.isEmpty || _done.contains(ref.url)) continue;
      if (_done.length >= _cap) _done.clear();
      _done.add(ref.url);
      final transform = ref.transform;
      final ImageProvider provider = transform != null && transform.isAesCbc
          ? _AesCbcImageProvider(url: ref.url, headers: ref.headers, transform: transform)
          : NetworkImage(ref.url, headers: ref.headers.isEmpty ? null : ref.headers);
      precacheImage(ResizeImage(provider, width: cacheWidth), context, onError: (_, _) {});
    }
  }
}

/// 把插件/网络/播放异常翻成统一的友好文案（错误页、错误条、Toast 共用）。
///
/// 只按错误类别输出本地化文案，绝不透传原始异常：插件内部错误码、
/// 英文技术报错、URL、堆栈等只进日志，不上界面。分类顺序：
/// 状态码（404/410 不存在 → 401 需登录 → 403 拒绝访问 → 429 限流 → 5xx 服务异常）
/// → 超时 → 登录 → 拒绝访问 → 限流 → 解析 → 格式不支持 → 无可播放内容 →
/// 订阅无效 → 源不可用 → 服务异常 → 网络 → 内部断开 → 兜底。
/// 状态码是服务端明确答复，必须先于解析/网络判定：
/// 404 的 HTML 页既不是解析失败，更不是网络错误。
String vodFriendlyError(Object error) {
  final text = error.toString();
  final lower = text.toLowerCase();
  bool has(List<String> keys) => keys.any((k) => lower.contains(k.toLowerCase()));
  bool hasStatus(String pattern) => RegExp('\\b(?:$pattern)\\b').hasMatch(lower);

  if (has(['NOT_FOUND']) || hasStatus('404|410')) return S.current.vodErrorResourceNotFound;
  if (hasStatus('401')) return S.current.vodErrorLoginRequired;
  if (hasStatus('403')) return S.current.vodErrorForbidden;
  if (hasStatus('429')) return S.current.vodErrorRateLimited;
  if (hasStatus('5\\d\\d')) return S.current.vodErrorServer;
  // 超时先于网络：Dio 超时文案里也带 connection 字样。
  if (has(['TIMEOUT', 'timed out', 'timeout', '超时'])) return S.current.vodSourceTimeout;
  if (has(['AUTH_REQUIRED', 'UNAUTHORIZED', 'unauthorized', '需要登录', '请先登录', '登录失效', '未登录'])) {
    return S.current.vodErrorLoginRequired;
  }
  // 403/FORBIDDEN 多为防盗链或地区限制，不是没登录，文案分开。
  if (has(['FORBIDDEN', 'forbidden'])) return S.current.vodErrorForbidden;
  if (has(['RATE_LIMIT', 'too many requests', '请求过于频繁', '访问频繁'])) return S.current.vodErrorRateLimited;
  if (has(['RESOLVER_REQUIRED', 'RESOLVER_INVALID', '需要解析器'])) return S.current.vodErrorResolverNeeded;
  if (has([
    'UPSTREAM_CHANGED',
    'PARSE',
    'FormatException',
    'formatexception',
    'json',
    '解析失败',
    '无法解析',
    '数据格式',
    '响应不是合法',
    'not valid json',
    'unexpected character',
    'unexpected end',
  ])) {
    return S.current.vodErrorParseFailed;
  }
  if (has([
    'UNSUPPORTED',
    'PARSING_CONTAINER',
    'PARSING_MANIFEST',
    'DECODING_FORMAT',
    'DECODER_INIT',
    'DECODING_FAILED',
    'unsupported',
    'not supported',
    'invalid or unsupported media',
    '格式不支持',
    '不支持此功能',
    '不支持该',
    '协议版本过高',
  ])) {
    return S.current.vodErrorUnsupported;
  }
  if (has(['没有可播放', 'no playable', '暂无可播放', '无可播放'])) return S.current.vodErrorNoPlayable;
  if (has(['订阅内容不是有效', '没有可用源', '请输入 http', 'invalid subscription', 'no available source'])) {
    return S.current.vodErrorInvalidSubscription;
  }
  if (has(['SOURCE_UNAVAILABLE', 'not found', '已失效', '不存在', '已被删除', '源加载失败', '插件加载失败', '插件初始化失败', '插件缺少', '插件 meta', 'load_failed'])) {
    return S.current.vodErrorSourceUnavailable;
  }
  if (has(['UPSTREAM_ERROR', 'bad gateway', 'service unavailable', '服务器响应异常', '上游'])) {
    return S.current.vodErrorServer;
  }
  if (has([
    'NETWORK',
    'SocketException',
    'socketexception',
    'connection',
    'network',
    '下载失败',
    '网络请求失败',
    '网络异常',
    'failed host lookup',
    'connection refused',
    'connection reset',
    'handshake',
    'certificate',
  ])) {
    return S.current.vodNetworkError;
  }
  if (has(['INTERNAL', '插件已卸载', '插件执行失败', '插件调用失败', 'internal'])) return S.current.vodSourceDisconnected;
  // 其余一律兜底，不把原文贴到界面上。
  return S.current.vodLoadFailedRetry;
}

/// 统一错误状态（首页/详情/搜索/分类共用）：月夜电视占位图 + 断网徽标 + 标题 + 原因 + 重试。
/// 重试按钮大屏可遥控聚焦（autofocus），竖屏触摸。
class VodErrorState extends StatelessWidget {
  final String? title;
  final Object? error;
  final VoidCallback? onRetry;
  const VodErrorState({super.key, this.title, this.error, this.onRetry});

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    final imageSize = form.isTv ? 220.0 : 180.0;
    // 竖排完整高度：插图 + 间距 + 标题 + 原因 + 重试按钮（约数，含徽标外溢）。
    final fullHeight = imageSize + 20 + 30 + (error != null ? 8 + 24 : 0) + (onRetry != null ? 22 + 40 : 0) + 16;
    return LayoutBuilder(
      builder: (context, constraints) {
        // 横屏剩余高度放不下竖排（如手机横屏顶栏下只剩 ~260）：
        // 改横排紧凑版——插图缩小在左，标题/原因/重试在右，
        // 全部完整显示不溢出。竖屏与高度充足的大屏保持原竖排。
        final compact = !form.isPortrait && constraints.maxHeight.isFinite && constraints.maxHeight < fullHeight;
        if (compact) {
          final compactImage = (constraints.maxHeight - 36).clamp(96.0, 150.0);
          return Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 12),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _illustration(compactImage),
                  const SizedBox(width: 28),
                  Flexible(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 380),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title ?? S.current.vodLoadFailed,
                            style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700, color: VodColors.textPrimary),
                          ),
                          if (error != null) ...[
                            const SizedBox(height: 6),
                            Text(
                              vodFriendlyError(error!),
                              style: const TextStyle(fontSize: 14, color: VodColors.textSecondary, height: 1.45),
                            ),
                          ],
                          if (onRetry != null) ...[
                            const SizedBox(height: 16),
                            VodChip(title: S.current.vodRetry, icon: Icons.refresh, autofocus: true, grabFocus: true, onTap: onRetry),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        }
        return Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 40),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _illustration(imageSize),
                const SizedBox(height: 20),
                Text(
                  title ?? S.current.vodLoadFailed,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: form.isTv ? 24 : 18, fontWeight: FontWeight.w700, color: VodColors.textPrimary),
                ),
                if (error != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    vodFriendlyError(error!),
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: form.isTv ? 17 : 14, color: VodColors.textSecondary, height: 1.5),
                  ),
                ],
                if (onRetry != null) ...[
                  const SizedBox(height: 22),
                  VodChip(title: S.current.vodRetry, icon: Icons.refresh, autofocus: true, grabFocus: true, onTap: onRetry),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _illustration(double size) {
    return Stack(
      clipBehavior: Clip.none,
      children: [
        VodPlaceholderImage(asset: VodPlaceholders.empty, width: size, height: size, radius: 20, cacheWidth: 480),
        Positioned(
          right: -10,
          bottom: -10,
          child: Container(
            padding: const EdgeInsets.all(7),
            decoration: BoxDecoration(color: VodColors.brandRed, shape: BoxShape.circle),
            child: const Icon(Icons.cloud_off_outlined, size: 18, color: VodColors.cream),
          ),
        ),
      ],
    );
  }
}

/// 保留已加载内容时的顶部错误条：内容不白屏，错误可见可重试。
class VodInlineError extends StatelessWidget {
  final Object error;
  final VoidCallback? onRetry;
  const VodInlineError({super.key, required this.error, this.onRetry});

  @override
  Widget build(BuildContext context) {
    final form = vodFormOf(context);
    return Container(
      margin: EdgeInsets.fromLTRB(form.isPortrait ? 12 : form.pagePadding, 10, form.isPortrait ? 12 : form.pagePadding, 4),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: VodColors.brandRedBright.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: VodColors.brandRedBright.withValues(alpha: 0.45)),
      ),
      child: Row(
        children: [
          Icon(Icons.cloud_off_outlined, size: 20, color: VodColors.brandRedBright),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              vodFriendlyError(error),
              style: TextStyle(fontSize: form.isTv ? 16 : 13, color: VodColors.textPrimary, height: 1.35),
            ),
          ),
          if (onRetry != null) ...[const SizedBox(width: 10), VodChip(title: S.current.vodRetry, icon: Icons.refresh, onTap: onRetry)],
        ],
      ),
    );
  }
}

/// 轻提示（收藏成功、源不可用等）：统一走全应用 AppToast，
/// 深色胶囊 + 主题色图标，不抢焦点，遥控操作不受影响。
void showVodToast(BuildContext context, String message, {AppToastKind kind = AppToastKind.info}) {
  AppToast.show(message, kind: kind);
}

/// 回到顶部按钮（竖屏纵滚用）：淡入淡出 + 轻微上浮，
/// 位置避开手势条安全区。显隐由调用方按滚动偏移控制。
class VodBackToTopButton extends StatelessWidget {
  final bool visible;
  final VoidCallback onTap;
  const VodBackToTopButton({super.key, required this.visible, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      ignoring: !visible,
      child: AnimatedSlide(
        offset: visible ? Offset.zero : const Offset(0, 0.35),
        duration: VodMotion.duration(context, VodMotion.normal),
        curve: VodMotion.curve,
        child: AnimatedOpacity(
          opacity: visible ? 1 : 0,
          duration: VodMotion.duration(context, VodMotion.normal),
          curve: VodMotion.curve,
          child: VodPressable(
            pressedScale: 0.9,
            child: Material(
              color: VodColors.surfaceHigh,
              shape: const CircleBorder(side: BorderSide(color: VodColors.divider)),
              elevation: 6,
              clipBehavior: Clip.antiAlias,
              child: IconButton(
                tooltip: S.current.vodBackToTop,
                onPressed: onTap,
                icon: const Icon(Icons.arrow_upward, color: Colors.white),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
