import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import '../main.dart';
import '../protocol/ptpip.dart';
import '../theme.dart';
import '../widgets.dart';

/// Same list as the web app's ISO_VALUES (web/src/lib/services/camera/exposure.ts), numbers only.
const _isoValues = [
  125,
  160,
  200,
  250,
  320,
  400,
  500,
  640,
  800,
  1000,
  1250,
  1600,
  2000,
  2500,
  3200,
  4000,
  5000,
  6400,
  8000,
  10000,
  12800,
];

// Camera scales in 1/3 stops, as the dials step: index distance = number of camera steps.
const _shutterSecs = <double>[
  30,
  25,
  20,
  15,
  13,
  10,
  8,
  6.5,
  5,
  4,
  3.2,
  2.5,
  2,
  1.6,
  1.3,
  1,
  0.8,
  0.6,
  0.5,
  0.4,
  0.3,
  1 / 4,
  1 / 5,
  1 / 6,
  1 / 8,
  1 / 10,
  1 / 13,
  1 / 15,
  1 / 20,
  1 / 25,
  1 / 30,
  1 / 40,
  1 / 50,
  1 / 60,
  1 / 80,
  1 / 100,
  1 / 125,
  1 / 160,
  1 / 200,
  1 / 250,
  1 / 320,
  1 / 400,
  1 / 500,
  1 / 640,
  1 / 800,
  1 / 1000,
  1 / 1250,
  1 / 1600,
  1 / 2000,
  1 / 2500,
  1 / 3200,
  1 / 4000,
  1 / 5000,
  1 / 6400,
  1 / 8000,
  1 / 10000,
  1 / 12800,
  1 / 16000,
  1 / 20000,
  1 / 25000,
  1 / 32000,
];
const _apertures = <double>[
  1,
  1.1,
  1.2,
  1.4,
  1.6,
  1.8,
  2,
  2.2,
  2.5,
  2.8,
  3.2,
  3.6,
  4,
  4.5,
  5,
  5.6,
  6.4,
  7.1,
  8,
  9,
  10,
  11,
  13,
  14,
  16,
  18,
  20,
  22,
];
final _evs = [for (var i = -15; i <= 15; i++) (i / 3 * 10).round() / 10];

String _shutterLabel(double s) =>
    s >= 0.3 ? '${s == s.roundToDouble() ? s.toInt() : s}"' : '1/${(1 / s).round()}';
String _num(double v) => v == v.roundToDouble() ? '${v.toInt()}' : '$v';

double? _shutterValue(String? text) {
  if (text == null) return null;
  if (text.startsWith('1/')) {
    final d = double.tryParse(text.substring(2));
    return d == null || d == 0 ? null : 1 / d;
  }
  return double.tryParse(text);
}

/// Index of the scale entry nearest to `v` (log distance, so 1/4000 and 1/3200 are told apart).
int _nearest(List<double> scale, double v, {bool log = true}) {
  var best = 0;
  for (var i = 1; i < scale.length; i++) {
    double d(double x) => log ? (math.log(x.abs() + 1e-9) - math.log(v.abs() + 1e-9)).abs() : (x - v).abs();
    if (d(scale[i]) < d(scale[best])) best = i;
  }
  return best;
}

// The app's dark-mode primary and its on-colour (theme.dart): the camera view is always dark.
const _accent = Color(0xFF75A9F7);
const _onAccent = Color(0xFF0B1220);

String _ev(double? v) => v == null
    ? '–'
    : '${v > 0
          ? '+'
          : v < 0
          ? '−'
          : '±'}${v.abs()}';

/// The Remote tab: a launch pad. Wi-Fi remote mode starts only when "Go live" is tapped, and runs
/// in a full-screen camera view; with only Bluetooth the shutter works here without live view.
class RemoteScreen extends StatelessWidget {
  const RemoteScreen({super.key});

  static Future<void> openLive(BuildContext context) => Navigator.of(context).push(
    PageRouteBuilder<void>(
      fullscreenDialog: true,
      transitionDuration: const Duration(milliseconds: 260),
      pageBuilder: (_, _, _) => const LiveCameraScreen(),
      transitionsBuilder: (_, a, _, child) => FadeTransition(opacity: a, child: child),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final wifi = state.wifiConnected;
    final ble = state.ble != null;
    final t = context.tokens;
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, tabBarClearance),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(28),
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(28),
            border: Border.all(color: t.border),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [scheme.surface, scheme.surface, t.primarySoft],
            ),
          ),
          child: Stack(
            children: [
              Positioned.fill(
                child: CustomPaint(painter: _GridPainter(opacity: 0.08, color: scheme.onSurface)),
              ),
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'REMOTE',
                        style: TextStyle(
                          fontFamily: 'Geist Mono',
                          letterSpacing: 6,
                          fontSize: 12,
                          color: scheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        wifi
                            ? 'Ready when you are.'
                            : ble
                            ? 'Bluetooth shutter'
                            : 'No camera yet',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 28,
                          height: 1.1,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.8,
                          color: scheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        wifi
                            ? 'Full-screen live view, shutter and exposure over Wi-Fi.\nPhoto browsing pauses while you shoot.'
                            : ble
                            ? 'Fire the shutter over Bluetooth (no live view).\nOpen the camera Wi-Fi on Connect for live view.'
                            : 'Connect the camera on the Connect tab first.',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 13.5, height: 1.4, color: t.mutedForeground),
                      ),
                      const SizedBox(height: 28),
                      if (wifi)
                        _NeonButton(
                          label: state.wifi.remoteActive ? 'Back to live view' : 'Go live',
                          icon: Icons.videocam_rounded,
                          busy: state.remoteSwitching,
                          onTap: () => openLive(context),
                        )
                      else if (ble)
                        _BleShutter(state: state),
                      if (wifi) ...[const SizedBox(height: 14), _PingButton(state: state)],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// "Check connection": one timed request to the camera, so a dead or busy session shows up
/// before going live.
class _PingButton extends StatefulWidget {
  const _PingButton({required this.state});
  final AppState state;

  @override
  State<_PingButton> createState() => _PingButtonState();
}

class _PingButtonState extends State<_PingButton> {
  bool _busy = false;
  String? _result;
  bool _ok = false;

  Future<void> _ping() async {
    setState(() {
      _busy = true;
      _result = null;
    });
    try {
      final r = await widget.state.wifi.ping();
      _ok = true;
      _result =
          'Camera answered in ${r.ms} ms'
          '${r.queued > 300 ? ' (waited ${(r.queued / 1000).toStringAsFixed(1)} s behind other work)' : ''}';
    } catch (e) {
      _ok = false;
      _result = 'No answer: ${formatErrorMessage(e)}';
      widget.state.logAppError('ping', e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        TextButton.icon(
          onPressed: _busy ? null : _ping,
          icon: _busy
              ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.network_ping_rounded, size: 18),
          label: const Text('Check connection'),
        ),
        if (_result != null)
          Text(
            _result!,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12.5, color: _ok ? t.success : scheme.error),
          ),
      ],
    );
  }
}

class _BleShutter extends StatefulWidget {
  const _BleShutter({required this.state});
  final AppState state;

  @override
  State<_BleShutter> createState() => _BleShutterState();
}

class _BleShutterState extends State<_BleShutter> {
  bool _busy = false;

  Future<void> _shoot() async {
    final cam = widget.state.ble;
    if (cam == null) return;
    setState(() => _busy = true);
    HapticFeedback.mediumImpact();
    try {
      await cam.capture();
      if (mounted) {
        showInfo(context, 'Photo taken. It is saved on the camera’s card.');
      }
    } catch (e) {
      if (mounted) showError(context, 'Capture failed: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) =>
      _ShutterButton(busy: _busy, onTap: _shoot, ring: Theme.of(context).colorScheme.onSurface);
}

class _NeonButton extends StatelessWidget {
  const _NeonButton({required this.label, required this.icon, required this.onTap, this.busy = false});
  final String label;
  final IconData icon;
  final VoidCallback onTap;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return FilledButton.icon(
      onPressed: busy ? null : onTap,
      style: FilledButton.styleFrom(
        backgroundColor: scheme.primary,
        foregroundColor: scheme.onPrimary,
        disabledBackgroundColor: scheme.primary.withValues(alpha: 0.4),
        minimumSize: const Size(200, 56),
        shape: const StadiumBorder(),
        textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, letterSpacing: -0.2),
      ),
      icon: busy
          ? SizedBox.square(
              dimension: 18,
              child: CircularProgressIndicator(strokeWidth: 2, color: scheme.onPrimary),
            )
          : Icon(icon),
      label: Text(label),
    );
  }
}

enum _Param { shutter, aperture, ev, iso }

/// Full-screen live view. Turns Wi-Fi remote mode on when it opens and off when it closes.
class LiveCameraScreen extends StatefulWidget {
  const LiveCameraScreen({super.key});

  @override
  State<LiveCameraScreen> createState() => _LiveCameraScreenState();
}

class _LiveCameraScreenState extends State<LiveCameraScreen> {
  late final AppState _state;
  RemoteExposure _exp = const RemoteExposure();
  _Param? _open;
  bool _busy = false;
  bool _capturing = false;
  bool _polling = false;
  bool _stalled = false;
  bool _restarting = false;
  bool _grid = false;
  int _timerSecs = 0; // self-timer: 0 (off), 2, 3, 5 or 10
  int? _countdown; // seconds left while the self-timer runs
  Timer? _countTimer;
  bool _flash = false;
  int _shots = 0;
  String? _startError;
  Timer? _poll;
  Timer? _watchdog;

  @override
  void initState() {
    super.initState();
    _state = AppScope.read(context);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
    _poll = Timer.periodic(const Duration(seconds: 2), (_) => _refresh());
    _watchdog = Timer.periodic(const Duration(seconds: 1), (_) => _checkFrames());
  }

  Future<void> _start() async {
    try {
      await _state.setRemote(true);
      await _refresh();
    } catch (e) {
      if (mounted) setState(() => _startError = formatErrorMessage(e));
    }
  }

  @override
  void dispose() {
    _poll?.cancel();
    _watchdog?.cancel();
    _countTimer?.cancel();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    // Back to browsing photos; errors are logged by the app state.
    unawaited(_state.setRemote(false).catchError((Object e) => _state.logAppError('remote', e)));
    super.dispose();
  }

  Future<void> _refresh() async {
    // One poll at a time, and none while a shot or a change holds the camera.
    if (_polling || _capturing || _busy || !_state.wifi.remoteActive) return;
    _polling = true;
    try {
      final e = await _state.wifi.exposure();
      if (mounted) setState(() => _exp = e);
    } catch (_) {
      /* session gone; the disconnected overlay shows it */
    } finally {
      _polling = false;
    }
  }

  /// No frame for 3 s while live: the camera stopped streaming (often after a shot).
  void _checkFrames() {
    final last = _state.wifi.lastFrameAt;
    final stalled =
        _state.wifi.remoteActive &&
        !_capturing &&
        !_restarting &&
        last != null &&
        DateTime.now().difference(last) > const Duration(seconds: 3);
    if (stalled != _stalled && mounted) setState(() => _stalled = stalled);
  }

  Future<void> _resume() async {
    setState(() => _restarting = true);
    try {
      await _state.setRemote(false);
      await _state.setRemote(true);
      await _refresh();
    } catch (e) {
      if (mounted) showError(context, 'Live view: $e');
    } finally {
      if (mounted) {
        setState(() {
          _restarting = false;
          _stalled = false;
        });
      }
    }
  }

  /// Shutter press: shoots now, or starts the self-timer; pressing during the countdown cancels it.
  void _press() {
    if (_countdown != null) {
      _countTimer?.cancel();
      setState(() => _countdown = null);
      HapticFeedback.lightImpact();
      return;
    }
    if (_timerSecs == 0) {
      _shoot();
      return;
    }
    setState(() => _countdown = _timerSecs);
    HapticFeedback.selectionClick();
    _countTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return t.cancel();
      final left = _countdown! - 1;
      if (left <= 0) {
        t.cancel();
        setState(() => _countdown = null);
        _shoot();
      } else {
        HapticFeedback.selectionClick();
        setState(() => _countdown = left);
      }
    });
  }

  Future<void> _shoot() async {
    if (_capturing || !_state.wifi.remoteActive) return;
    setState(() {
      _capturing = true;
      _flash = true;
    });
    HapticFeedback.heavyImpact();
    Future.delayed(const Duration(milliseconds: 120), () {
      if (mounted) setState(() => _flash = false);
    });
    try {
      await _state.wifi.capture();
      if (mounted) setState(() => _shots++);
    } catch (e) {
      if (mounted) showError(context, 'Capture failed: $e');
    } finally {
      // Give the stream a fresh 3 s before the watchdog judges it.
      _state.wifi.lastFrameAt = DateTime.now();
      if (mounted) setState(() => _capturing = false);
    }
  }

  Future<void> _change(Future<void> Function() run, String what) async {
    if (_busy) return;
    setState(() => _busy = true);
    HapticFeedback.selectionClick();
    try {
      await run();
    } catch (e) {
      // The camera refuses when a dial on the body sets this value.
      if (mounted) {
        showError(context, '$what: $e. Check the dial on the camera.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    await _refresh();
  }

  String _value(_Param p) => switch (p) {
    _Param.shutter => _exp.shutterSpeed ?? '–',
    _Param.aperture => _exp.aperture != null ? 'f/${_exp.aperture}' : '–',
    _Param.ev => _ev(_exp.exposureCompensation),
    _Param.iso => _exp.iso == null ? '–' : '${_exp.iso}${_exp.isoAuto ? ' A' : ''}',
  };

  static const _labels = {_Param.shutter: 'S', _Param.aperture: 'F', _Param.ev: 'EV', _Param.iso: 'ISO'};

  ExposureStep? _stepFor(_Param p) => switch (p) {
    _Param.shutter => ExposureStep.shutterSpeed,
    _Param.aperture => ExposureStep.aperture,
    _Param.ev => ExposureStep.exposureCompensation,
    _Param.iso => null,
  };

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final live = state.wifi.remoteActive;
    final lost = !state.wifiConnected;
    final starting = !live && _startError == null && !lost;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          fit: StackFit.expand,
          children: [
            // Live view, edge to edge.
            StreamBuilder<Uint8List>(
              stream: state.wifi.frames,
              builder: (context, snap) => snap.data == null
                  ? const SizedBox.shrink()
                  : Image.memory(snap.data!, gaplessPlayback: true, fit: BoxFit.contain),
            ),
            if (_grid) const IgnorePointer(child: CustomPaint(painter: _GridPainter(opacity: 0.35))),
            if (_countdown != null)
              IgnorePointer(
                child: Center(
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 200),
                    transitionBuilder: (c, a) => ScaleTransition(
                      scale: Tween(begin: 1.4, end: 1.0).animate(a),
                      child: FadeTransition(opacity: a, child: c),
                    ),
                    child: Text(
                      '$_countdown',
                      key: ValueKey(_countdown),
                      style: const TextStyle(
                        fontFamily: 'Geist Mono',
                        fontSize: 120,
                        fontWeight: FontWeight.w700,
                        color: _accent,
                        shadows: [Shadow(blurRadius: 24, color: Colors.black54)],
                      ),
                    ),
                  ),
                ),
              ),
            IgnorePointer(
              child: AnimatedOpacity(
                opacity: _flash ? 0.85 : 0,
                duration: const Duration(milliseconds: 90),
                child: const ColoredBox(color: Colors.white),
              ),
            ),
            if (lost)
              _Overlay(
                icon: Icons.wifi_off_rounded,
                text: 'Camera disconnected.\nReconnect on the Connect tab.',
                action: 'Close',
                onAction: () => Navigator.of(context).pop(),
              )
            else if (_startError != null)
              _Overlay(
                icon: Icons.error_outline_rounded,
                text: 'Could not start live view:\n$_startError',
                action: 'Try again',
                onAction: () {
                  setState(() => _startError = null);
                  _start();
                },
              )
            else if (starting || _restarting)
              const _Overlay(icon: null, text: 'Going live…')
            else if (_stalled)
              _Overlay(
                icon: Icons.pause_circle_outline_rounded,
                text: 'Live view paused by the camera.',
                action: 'Resume',
                onAction: _resume,
              ),
            // Top bar.
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                  child: Row(
                    children: [
                      _GlassIcon(
                        icon: Icons.close_rounded,
                        tooltip: 'Close',
                        onTap: () => Navigator.of(context).pop(),
                      ),
                      const SizedBox(width: 10),
                      _Glass(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _LiveDot(on: live && !_stalled),
                            const SizedBox(width: 7),
                            Text(
                              live ? 'LIVE' : 'OFF',
                              style: const TextStyle(
                                fontFamily: 'Geist Mono',
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 1.5,
                                color: Colors.white,
                              ),
                            ),
                            const SizedBox(width: 8),
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 120),
                              child: Text(
                                state.wifi.cameraName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 12, color: Colors.white70),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Spacer(),
                      GestureDetector(
                        onTap: _countdown != null
                            ? null
                            : () => setState(
                                () => _timerSecs = switch (_timerSecs) {
                                  0 => 2,
                                  2 => 3,
                                  3 => 5,
                                  5 => 10,
                                  _ => 0,
                                },
                              ),
                        child: Semantics(
                          button: true,
                          label: 'Self-timer ${_timerSecs == 0 ? 'off' : '$_timerSecs seconds'}',
                          child: _Glass(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  _timerSecs == 0 ? Icons.timer_off_outlined : Icons.timer_outlined,
                                  size: 20,
                                  color: _timerSecs == 0 ? Colors.white : _accent,
                                ),
                                if (_timerSecs > 0) ...[
                                  const SizedBox(width: 5),
                                  Text(
                                    '${_timerSecs}s',
                                    style: const TextStyle(
                                      fontFamily: 'Geist Mono',
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                      color: _accent,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      _GlassIcon(
                        icon: _grid ? Icons.grid_on_rounded : Icons.grid_off_rounded,
                        tooltip: 'Grid',
                        active: _grid,
                        onTap: () => setState(() => _grid = !_grid),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            // Controls.
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 14),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      AnimatedSize(
                        duration: const Duration(milliseconds: 180),
                        curve: Curves.easeOutCubic,
                        child: _open == null ? const SizedBox(width: double.infinity) : _adjuster(state),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          for (final p in _Param.values) ...[
                            if (p != _Param.shutter) const SizedBox(width: 8),
                            Expanded(
                              child: _ParamChip(
                                label: _labels[p]!,
                                value: _value(p),
                                selected: _open == p,
                                onTap: live ? () => setState(() => _open = _open == p ? null : p) : null,
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 18),
                      Row(
                        children: [
                          Expanded(
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: _Glass(
                                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                                child: Text(
                                  '$_shots shot${_shots == 1 ? '' : 's'}',
                                  style: const TextStyle(
                                    fontFamily: 'Geist Mono',
                                    fontSize: 12,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          _ShutterButton(
                            busy: _capturing,
                            counting: _countdown != null,
                            onTap: live && !_restarting ? _press : null,
                          ),
                          const Expanded(child: SizedBox()),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The open control as a strip of values: swipe to browse, tap one to set it. The active value
  /// sits in the middle unless it is near either end of the scale.
  Widget _adjuster(AppState state) {
    final p = _open!;
    final List<String> labels;
    final int? current;
    switch (p) {
      case _Param.iso:
        labels = [for (final v in _isoValues) '$v'];
        current = _exp.iso == null || _exp.isoAuto
            ? null
            : _nearest([for (final v in _isoValues) v.toDouble()], _exp.iso!.toDouble());
      case _Param.shutter:
        labels = [for (final v in _shutterSecs) _shutterLabel(v)];
        final v = _shutterValue(_exp.shutterSpeed);
        current = v == null ? null : _nearest(_shutterSecs, v);
      case _Param.aperture:
        labels = [for (final v in _apertures) 'f/${_num(v)}'];
        current = _exp.aperture == null ? null : _nearest(_apertures, _exp.aperture!);
      case _Param.ev:
        labels = [for (final v in _evs) _ev(v)];
        current = _exp.exposureCompensation == null
            ? null
            : _nearest(_evs, _exp.exposureCompensation!, log: false);
    }
    return _Glass(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: _ValueStrip(
        key: ValueKey(p),
        labels: labels,
        current: current,
        enabled: !_busy,
        onPick: (i) => _change(() async {
          if (p == _Param.iso) return state.wifi.setIso(_isoValues[i]);
          final from = current;
          if (from == null) throw StateError('current value unknown');
          // ponytail: assumes "up" moves right along these scales (slower→faster shutter, wider→
          // narrower aperture, −→+ EV); flip per control if the camera turns out to step the other way.
          for (var n = 0; n < (i - from).abs(); n++) {
            await state.wifi.step(_stepFor(p)!, up: i > from);
          }
        }, _labels[p]!),
      ),
    );
  }
}

class _ValueStrip extends StatefulWidget {
  const _ValueStrip({
    super.key,
    required this.labels,
    required this.current,
    required this.enabled,
    required this.onPick,
  });
  final List<String> labels;
  final int? current;
  final bool enabled;
  final ValueChanged<int> onPick;

  @override
  State<_ValueStrip> createState() => _ValueStripState();
}

class _ValueStripState extends State<_ValueStrip> {
  static const _itemW = 68.0;
  final _scroll = ScrollController();
  int? _pending; // tapped, waiting for the camera to confirm

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _center(animate: false));
  }

  @override
  void didUpdateWidget(_ValueStrip old) {
    super.didUpdateWidget(old);
    if (old.current != widget.current) {
      _pending = null;
      WidgetsBinding.instance.addPostFrameCallback((_) => _center(animate: true));
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Scrolls the active value to the middle; the clamp keeps the first and last values at the edges.
  void _center({required bool animate}) {
    final i = _pending ?? widget.current;
    if (i == null || !_scroll.hasClients) return;
    final pos = _scroll.position;
    final target = (i * _itemW + _itemW / 2 - pos.viewportDimension / 2).clamp(0.0, pos.maxScrollExtent);
    animate
        ? _scroll.animateTo(target, duration: const Duration(milliseconds: 220), curve: Curves.easeOutCubic)
        : _scroll.jumpTo(target);
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 44,
    child: ListView.builder(
      controller: _scroll,
      scrollDirection: Axis.horizontal,
      itemExtent: _itemW,
      itemCount: widget.labels.length,
      itemBuilder: (_, i) {
        final on = i == (_pending ?? widget.current);
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: !widget.enabled || i == widget.current
              ? null
              : () {
                  setState(() => _pending = i);
                  _center(animate: true);
                  widget.onPick(i);
                },
          child: Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: on ? _accent : Colors.transparent,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                widget.labels[i],
                maxLines: 1,
                style: TextStyle(
                  fontFamily: 'Geist Mono',
                  fontSize: on ? 14 : 13,
                  fontWeight: on ? FontWeight.w700 : FontWeight.w500,
                  color: on ? _onAccent : Colors.white70,
                ),
              ),
            ),
          ),
        );
      },
    ),
  );
}

class _Glass extends StatelessWidget {
  const _Glass({required this.child, this.padding = EdgeInsets.zero});
  final Widget child;
  final EdgeInsets padding;
  static const radius = 999.0;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(radius),
    child: BackdropFilter(
      filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
      child: Container(
        padding: padding,
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.38),
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
        ),
        child: child,
      ),
    ),
  );
}

class _GlassIcon extends StatelessWidget {
  const _GlassIcon({required this.icon, required this.tooltip, required this.onTap, this.active = false});
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool active;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: tooltip,
    child: GestureDetector(
      onTap: onTap,
      child: _Glass(
        padding: const EdgeInsets.all(10),
        child: Icon(icon, size: 20, color: active ? _accent : Colors.white),
      ),
    ),
  );
}

class _ParamChip extends StatelessWidget {
  const _ParamChip({required this.label, required this.value, required this.selected, this.onTap});
  final String label;
  final String value;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: '$label $value',
    child: GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(vertical: 9),
        decoration: BoxDecoration(
          color: selected ? _accent : Colors.black.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: selected ? _accent : Colors.white.withValues(alpha: 0.14)),
        ),
        child: Column(
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.2,
                color: selected ? _onAccent.withValues(alpha: 0.7) : Colors.white54,
              ),
            ),
            const SizedBox(height: 2),
            FittedBox(
              child: Text(
                value,
                style: TextStyle(
                  fontFamily: 'Geist Mono',
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: selected ? _onAccent : Colors.white,
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _ShutterButton extends StatefulWidget {
  const _ShutterButton({
    required this.busy,
    required this.onTap,
    this.ring = Colors.white,
    this.counting = false,
  });
  final bool busy;
  final bool counting; // self-timer running: tap cancels
  final VoidCallback? onTap;
  final Color ring;

  @override
  State<_ShutterButton> createState() => _ShutterButtonState();
}

class _ShutterButtonState extends State<_ShutterButton> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null && !widget.busy;
    return Semantics(
      button: true,
      label: 'Take photo',
      child: GestureDetector(
        onTapDown: enabled ? (_) => setState(() => _down = true) : null,
        onTapCancel: () => setState(() => _down = false),
        onTapUp: enabled
            ? (_) {
                setState(() => _down = false);
                widget.onTap!();
              }
            : null,
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 150),
          opacity: widget.onTap == null ? 0.4 : 1,
          child: Container(
            width: 84,
            height: 84,
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: widget.ring, width: 4),
            ),
            child: AnimatedScale(
              scale: _down || widget.busy ? 0.82 : 1,
              duration: const Duration(milliseconds: 110),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: widget.busy || widget.counting ? _accent : widget.ring,
                ),
                child: widget.busy
                    ? const Padding(
                        padding: EdgeInsets.all(20),
                        child: CircularProgressIndicator(strokeWidth: 2.5, color: _onAccent),
                      )
                    : null,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _LiveDot extends StatefulWidget {
  const _LiveDot({required this.on});
  final bool on;

  @override
  State<_LiveDot> createState() => _LiveDotState();
}

class _LiveDotState extends State<_LiveDot> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 900))
    ..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: widget.on ? Tween(begin: 0.35, end: 1.0).animate(_c) : const AlwaysStoppedAnimation(1),
    child: Container(
      width: 8,
      height: 8,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: widget.on ? const Color(0xFFFF3B30) : Colors.white38,
      ),
    ),
  );
}

class _Overlay extends StatelessWidget {
  const _Overlay({required this.icon, required this.text, this.action, this.onAction});
  final IconData? icon;
  final String text;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: Colors.black54,
    child: Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon == null)
              const SizedBox.square(
                dimension: 32,
                child: CircularProgressIndicator(color: _accent, strokeWidth: 3),
              )
            else
              Icon(icon, size: 40, color: Colors.white),
            const SizedBox(height: 14),
            Text(
              text,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 15, height: 1.4),
            ),
            if (action != null) ...[
              const SizedBox(height: 18),
              _NeonButton(label: action!, icon: Icons.refresh_rounded, onTap: onAction ?? () {}),
            ],
          ],
        ),
      ),
    ),
  );
}

/// Rule-of-thirds lines.
class _GridPainter extends CustomPainter {
  const _GridPainter({required this.opacity, this.color = Colors.white});
  final double opacity;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color.withValues(alpha: opacity)
      ..strokeWidth = 1;
    for (var i = 1; i < 3; i++) {
      final x = size.width * i / 3;
      final y = size.height * i / 3;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), p);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), p);
    }
  }

  @override
  bool shouldRepaint(_GridPainter old) => old.opacity != opacity || old.color != color;
}
