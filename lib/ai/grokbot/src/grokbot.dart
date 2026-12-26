import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'data/expression_data.dart';
import 'data/shape_data.dart';
import 'data/state_data.dart';
import 'geometry.dart';
import 'grokbot_painter.dart';
import 'models.dart';
import 'theme.dart';

class _ControllerBinding {
  const _ControllerBinding({required this.blink, required this.spin, required this.reset});

  final Future<void> Function() blink;
  final Future<void> Function({required int turns, required Duration duration}) spin;
  final Future<void> Function() reset;
}

/// Controls one mounted [GrokBot]'s transient animations.
///
/// Persistent values such as state, shape, and gaze remain owned by the
/// widget's declarative properties.
class GrokBotController {
  _ControllerBinding? _binding;

  /// Whether this controller is currently attached to a mounted widget.
  bool get isAttached => _binding != null;

  _ControllerBinding get _attached => _binding ?? (throw StateError('GrokBotController is not attached to a GrokBot.'));

  void _attach(_ControllerBinding binding) {
    if (_binding != null && !identical(_binding, binding)) {
      throw StateError('A GrokBotController can only control one GrokBot at a time.');
    }
    _binding = binding;
  }

  void _detach(_ControllerBinding binding) {
    if (identical(_binding, binding)) _binding = null;
  }

  /// Restarts a 320 millisecond blink animation.
  Future<void> blink() => _attached.blink();

  /// Spins by [turns] full turns over [duration].
  ///
  /// Starting another spin completes and replaces the active spin.
  Future<void> spin({int turns = 1, Duration duration = const Duration(milliseconds: 1200)}) {
    if (turns == 0) return Future<void>.value();
    if (duration <= Duration.zero) {
      throw ArgumentError.value(duration, 'duration', 'Must be greater than zero.');
    }
    return _attached.spin(turns: turns, duration: duration);
  }

  /// Cancels transient animations and restores the active state's first expression.
  ///
  /// Declarative properties supplied by the parent are not changed.
  Future<void> reset() => _attached.reset();
}

/// A pure Flutter animated GrokBot avatar.
class GrokBot extends StatefulWidget {
  /// Creates an animated avatar.
  const GrokBot({
    super.key,
    this.state = GrokBotState.idle,
    this.shape = GrokBotShape.blob,
    this.expression,
    this.gaze = Offset.zero,
    this.turn = 0,
    this.eyeScale = 1,
    this.springFrequency = 7,
    this.autoBlink = true,
    this.autoExpression = false,
    this.flipX = false,
    this.emphasis = false,
    this.showGuides = false,
    this.size,
    this.theme = const GrokBotThemeData(),
    this.controller,
    this.semanticLabel = 'GrokBot',
  }) : assert(eyeScale > 0),
       assert(springFrequency > 0),
       assert(size == null || size > 0);

  /// Selects expression pools and automatic animation cadences.
  final GrokBotState state;

  /// Selects the silhouette and face geometry correction.
  final GrokBotShape shape;

  /// Fixes a specific expression when non-null.
  final GrokBotExpression? expression;

  /// Normalized gaze in the inclusive range -1 to 1 on each axis.
  final Offset gaze;

  /// Base head turn in radians.
  final double turn;

  /// Multiplies the base eye size.
  final double eyeScale;

  /// Natural frequency used by the expression morph spring.
  final double springFrequency;

  /// Enables state-specific automatic blinking.
  final bool autoBlink;

  /// Enables state-specific expression selection when [expression] is null.
  final bool autoExpression;

  /// Mirrors the complete avatar horizontally.
  final bool flipX;

  /// Enlarges the eyes by 18 percent.
  final bool emphasis;

  /// Paints the spherical guide and projected eye centroids.
  final bool showGuides;

  /// Square side length, or null to derive it from the parent constraints.
  final double? size;

  /// Colors used by the painter.
  final GrokBotThemeData theme;

  /// Optional transient animation controller.
  final GrokBotController? controller;

  /// Accessibility label announced for the image.
  final String semanticLabel;

  @override
  State<GrokBot> createState() => _GrokBotState();
}

class _GrokBotState extends State<GrokBot> with SingleTickerProviderStateMixin {
  final math.Random _random = math.Random();
  late final Ticker _ticker;
  late final _ControllerBinding _controllerBinding;

  Timer? _blinkTimer;
  Timer? _expressionTimer;
  Duration? _lastTick;
  late List<List<Offset>> _currentRings;
  late List<List<Offset>> _targetRings;
  late GrokBotExpression _currentExpression;
  double _morph = 1;
  double _velocity = 0;
  double? _blinkSeconds;
  Completer<void>? _blinkCompleter;
  double? _spinSeconds;
  Duration _spinDuration = const Duration(milliseconds: 1200);
  int _spinTurns = 1;
  double _spinAngle = 0;
  Completer<void>? _spinCompleter;

  GrokBotStateData get _stateData => grokBotStateData[widget.state]!;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onTick);
    _controllerBinding = _ControllerBinding(blink: _beginBlink, spin: _beginSpin, reset: _reset);
    final initial = widget.expression ?? _stateData.expressions.first;
    _currentExpression = initial;
    _currentRings = grokBotExpressions[initial.index];
    _targetRings = _currentRings;
    widget.controller?._attach(_controllerBinding);
    _scheduleBlink();
    _scheduleExpression();
  }

  @override
  void didUpdateWidget(covariant GrokBot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?._detach(_controllerBinding);
      widget.controller?._attach(_controllerBinding);
    }
    if (oldWidget.state != widget.state || oldWidget.expression != widget.expression) {
      _selectExpression(widget.expression ?? _stateData.expressions.first);
    }
    if (oldWidget.state != widget.state || oldWidget.autoBlink != widget.autoBlink) {
      _scheduleBlink();
    }
    if (oldWidget.state != widget.state || oldWidget.autoExpression != widget.autoExpression || oldWidget.expression != widget.expression) {
      _scheduleExpression();
    }
  }

  Duration _randomDuration(GrokBotCadence cadence) {
    final minimum = cadence.minimum.inMilliseconds;
    final range = cadence.maximum.inMilliseconds - minimum;
    return Duration(milliseconds: minimum + (range == 0 ? 0 : _random.nextInt(range + 1)));
  }

  void _scheduleBlink() {
    _blinkTimer?.cancel();
    final cadence = _stateData.blinkCadence;
    if (!widget.autoBlink || cadence == null) return;
    _blinkTimer = Timer(_randomDuration(cadence), () {
      if (!mounted) return;
      unawaited(_beginBlink());
      _scheduleBlink();
    });
  }

  void _scheduleExpression() {
    _expressionTimer?.cancel();
    if (!widget.autoExpression || widget.expression != null) return;
    final cadence = _stateData.expressionCadence;
    _expressionTimer = Timer(_randomDuration(cadence), () {
      if (!mounted) return;
      final alternatives = _stateData.expressions.where((item) => item != _currentExpression).toList();
      _selectExpression(alternatives.isEmpty ? _stateData.expressions.first : alternatives[_random.nextInt(alternatives.length)]);
      _scheduleExpression();
    });
  }

  List<List<Offset>> _displayedRings() {
    final amount = clampDouble(_morph, 0, 1);
    return List<List<Offset>>.generate(
      2,
      (eye) =>
          List<Offset>.generate(48, (point) => Offset.lerp(_currentRings[eye][point], _targetRings[eye][point], amount)!, growable: false),
      growable: false,
    );
  }

  void _selectExpression(GrokBotExpression expression, {bool animate = true}) {
    if (expression == _currentExpression && _morph == 1) return;
    if (animate) {
      _currentRings = _displayedRings();
      _targetRings = grokBotExpressions[expression.index];
      _morph = 0;
      _velocity = 0;
      _currentExpression = expression;
      _ensureTicker();
    } else {
      _currentExpression = expression;
      _currentRings = grokBotExpressions[expression.index];
      _targetRings = _currentRings;
      _morph = 1;
      _velocity = 0;
    }
    if (mounted) setState(() {});
  }

  Future<void> _beginBlink() {
    _blinkCompleter?.complete();
    _blinkCompleter = Completer<void>();
    _blinkSeconds = 0;
    _ensureTicker();
    setState(() {});
    return _blinkCompleter!.future;
  }

  Future<void> _beginSpin({required int turns, required Duration duration}) {
    _spinCompleter?.complete();
    _spinCompleter = Completer<void>();
    _spinSeconds = 0;
    _spinDuration = duration;
    _spinTurns = turns;
    _spinAngle = 0;
    _ensureTicker();
    setState(() {});
    return _spinCompleter!.future;
  }

  Future<void> _reset() async {
    _blinkCompleter?.complete();
    _blinkCompleter = null;
    _blinkSeconds = null;
    _spinCompleter?.complete();
    _spinCompleter = null;
    _spinSeconds = null;
    _spinAngle = 0;
    _selectExpression(widget.expression ?? _stateData.expressions.first, animate: false);
    _scheduleBlink();
    _scheduleExpression();
    _stopTickerIfIdle();
    if (mounted) setState(() {});
  }

  void _ensureTicker() {
    if (_ticker.isActive) return;
    _lastTick = null;
    _ticker.start();
  }

  bool get _morphActive => (_morph - 1).abs() >= .001 || _velocity.abs() >= .001;

  void _stopTickerIfIdle() {
    if (_morphActive || _blinkSeconds != null || _spinSeconds != null) return;
    _ticker.stop();
    _lastTick = null;
  }

  void _onTick(Duration elapsed) {
    final previous = _lastTick;
    _lastTick = elapsed;
    if (previous == null) return;
    final rawDt = (elapsed - previous).inMicroseconds / Duration.microsecondsPerSecond;
    final springDt = math.min(rawDt, .1);

    if (_morphActive) {
      var remaining = springDt;
      while (remaining > 0) {
        final step = math.min(remaining, 1 / 120);
        _velocity += (-2 * widget.springFrequency * _velocity - widget.springFrequency * widget.springFrequency * (_morph - 1)) * step;
        _morph += _velocity * step;
        remaining -= step;
      }
      if ((_morph - 1).abs() < .001 && _velocity.abs() < .001) {
        _morph = 1;
        _velocity = 0;
        _currentRings = _targetRings;
      }
    }

    if (_blinkSeconds != null) {
      _blinkSeconds = _blinkSeconds! + rawDt;
      if (_blinkSeconds! >= .32) {
        _blinkSeconds = null;
        _blinkCompleter?.complete();
        _blinkCompleter = null;
      }
    }

    if (_spinSeconds != null) {
      _spinSeconds = _spinSeconds! + rawDt;
      final progress = clampDouble(_spinSeconds! / (_spinDuration.inMicroseconds / Duration.microsecondsPerSecond), 0, 1);
      _spinAngle = Curves.easeInOutCubic.transform(progress) * math.pi * 2 * _spinTurns;
      if (progress >= 1) {
        _spinSeconds = null;
        _spinAngle = 0;
        _spinCompleter?.complete();
        _spinCompleter = null;
      }
    }

    if (mounted) setState(() {});
    _stopTickerIfIdle();
  }

  double get _blinkScale {
    final seconds = _blinkSeconds;
    if (seconds == null) return 1;
    final progress = seconds / .32;
    return math.max(progress < .42 ? 1 - progress / .42 : (progress - .42) / .58, .04);
  }

  double _resolvedSize(BoxConstraints constraints) {
    if (widget.size != null) return widget.size!;
    final width = constraints.hasBoundedWidth ? constraints.maxWidth : double.infinity;
    final height = constraints.hasBoundedHeight ? constraints.maxHeight : double.infinity;
    final shortest = math.min(width, height);
    if (shortest.isFinite) return shortest;
    if (width.isFinite) return width;
    if (height.isFinite) return height;
    return grokBotBodyWidth;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final dimension = _resolvedSize(constraints);
      return Semantics(
        image: true,
        label: widget.semanticLabel,
        child: Center(
          widthFactor: 1,
          heightFactor: 1,
          child: SizedBox.square(
            dimension: dimension,
            child: RepaintBoundary(
              child: CustomPaint(
                painter: GrokBotPainter(
                  rings: _displayedRings(),
                  shape: grokBotShapeData[widget.shape]!,
                  gaze: widget.gaze,
                  turn: widget.turn + _spinAngle,
                  eyeScale: widget.eyeScale,
                  blinkScale: _blinkScale,
                  flipX: widget.flipX,
                  emphasis: widget.emphasis,
                  showGuides: widget.showGuides,
                  theme: widget.theme,
                ),
              ),
            ),
          ),
        ),
      );
    },
  );

  @override
  void dispose() {
    widget.controller?._detach(_controllerBinding);
    _blinkTimer?.cancel();
    _expressionTimer?.cancel();
    _blinkCompleter?.complete();
    _spinCompleter?.complete();
    _ticker.dispose();
    super.dispose();
  }
}
