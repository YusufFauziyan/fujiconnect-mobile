import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_state.dart';
import 'screens/connect_screen.dart';
import 'screens/docs_screen.dart';
import 'screens/photos_screen.dart';
import 'screens/remote_screen.dart';
import 'theme.dart';
import 'widgets.dart';
import 'widgets/floating_bottom_nav.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // MI-GAN eraser weights (MIT): its notice ships with them and shows on the licenses page.
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks(['MI-GAN'], await rootBundle.loadString('assets/models/MIGAN-LICENSE.txt'));
  });
  final state = AppState(await SharedPreferences.getInstance());
  final prevOnError = FlutterError.onError;
  FlutterError.onError = (details) {
    state.logAppError('ui', details.exceptionAsString());
    prevOnError?.call(details);
  };
  ErrorWidget.builder = (details) => Card(
    child: Padding(
      padding: const EdgeInsets.all(14),
      child: Row(
        children: [
          const Icon(Icons.error_outline_rounded, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              formatErrorMessage(details.exception),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13),
            ),
          ),
        ],
      ),
    ),
  );
  runApp(AppScope(notifier: state, child: const FujiConnectApp()));
}

/// Gives every widget below access to the shared [AppState] and rebuilds them when it changes.
class AppScope extends InheritedNotifier<AppState> {
  const AppScope({super.key, required super.notifier, required super.child});

  static AppState of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppScope>()!.notifier!;

  /// Without subscribing to changes (for callbacks).
  static AppState read(BuildContext context) => context.getInheritedWidgetOfExactType<AppScope>()!.notifier!;
}

class FujiConnectApp extends StatelessWidget {
  const FujiConnectApp({super.key});

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    return MaterialApp(
      title: 'FujiConnect',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.light),
      darkTheme: buildTheme(Brightness.dark),
      themeMode: state.dark ? ThemeMode.dark : ThemeMode.light,
      home: const Shell(),
    );
  }
}

class Shell extends StatefulWidget {
  const Shell({super.key});

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  final _pageController = PageController();
  int _tab = 0;
  double _pageOffset = 0;
  Timer? _modeSyncTimer;

  static const _tabs = [
    NavTabItem(icon: Icons.wifi_rounded, label: 'Connect', title: 'Connect'),
    NavTabItem(icon: Icons.photo_library_outlined, label: 'Photos', title: 'Camera photos'),
    NavTabItem(icon: Icons.camera_outlined, label: 'Remote', title: 'Remote'),
  ];

  @override
  void initState() {
    super.initState();
    _pageController.addListener(() {
      final p = _pageController.page;
      if (p != null && p != _pageOffset) {
        setState(() => _pageOffset = p);
      }
    });
  }

  @override
  void dispose() {
    _modeSyncTimer?.cancel();
    _pageController.dispose();
    super.dispose();
  }

  void _scheduleModeSync(int tab) {
    _modeSyncTimer?.cancel();
    // Remote mode only starts from its button; the gallery needs it off, so Photos still stops it.
    if (tab != 1) return;
    // Wait briefly so animating Connect -> Remote over Photos doesn't toggle Photos on the way.
    _modeSyncTimer = Timer(const Duration(milliseconds: 220), () {
      if (!mounted) return;
      final state = AppScope.read(context);
      if (!state.wifiConnected || state.remoteSwitching) return;
      if (state.wifi.remoteActive) {
        state.setRemote(false).catchError((e) {
          if (mounted) showError(context, 'Gallery mode: $e');
        });
      }
    });
  }

  void _selectTab(int index) {
    if (index == _tab) {
      // Tapping the open Photos tab again jumps back to the top, like iOS.
      if (index == 1) PhotosScreen.scrollToTop.value++;
      return;
    }
    _pageController.animateToPage(
      index,
      duration: const Duration(milliseconds: 420),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final t = context.tokens;
    final scheme = Theme.of(context).colorScheme;
    final connectedName = state.wifi.connected ? state.wifi.cameraName : state.ble?.name;
    final connected = connectedName != null;

    return Scaffold(
      extendBody: true,
      appBar: AppBar(
        flexibleSpace: ClipRect(
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
            child: const SizedBox.expand(),
          ),
        ),
        titleSpacing: 16,
        title: GestureDetector(
          onTap: () => _selectTab(0),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const _BrandMark(),
              const SizedBox(width: 8),
              Text.rich(
                TextSpan(
                  style: TextStyle(
                    fontFamily: 'Geist',
                    fontSize: 16.8,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.4,
                    color: scheme.onSurface,
                  ),
                  children: [
                    const TextSpan(text: 'Fuji'),
                    TextSpan(
                      text: 'Connect',
                      style: TextStyle(color: scheme.primary),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          _ConnectionPill(
            connected: connected,
            label: connectedName ?? 'Not connected',
            onTap: () => _selectTab(0),
          ),
          IconButton(
            tooltip: 'Documentation',
            onPressed: () =>
                Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const DocsScreen())),
            icon: Icon(Icons.menu_book_outlined, size: 19, color: t.mutedForeground),
          ),
          IconButton(
            tooltip: state.dark ? 'Light mode' : 'Dark mode',
            onPressed: state.toggleDark,
            icon: Icon(state.dark ? Icons.light_mode_outlined : Icons.dark_mode_outlined, size: 20),
          ),
          const SizedBox(width: 4),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Divider(height: 1, color: t.border),
        ),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 576), // max-w-xl
          child: PageView(
            controller: _pageController,
            onPageChanged: (i) {
              setState(() => _tab = i);
              _scheduleModeSync(i);
            },
            children: [
              _KeepAlive(child: ConnectScreen(onOpenPhotos: () => _selectTab(1))),
              const _KeepAlive(child: PhotosScreen()),
              const _KeepAlive(child: RemoteScreen()),
            ],
          ),
        ),
      ),
      bottomNavigationBar: FloatingBottomNav(
        items: _tabs,
        activeIndex: _tab,
        pageOffset: _pageOffset,
        onSelect: _selectTab,
      ),
    );
  }
}

class _BrandMark extends StatelessWidget {
  const _BrandMark();

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return Container(
      width: 26,
      height: 26,
      decoration: BoxDecoration(
        color: const Color(0xFF101318),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: t.border),
      ),
      child: Stack(
        children: [
          const Positioned(
            left: 5.5,
            top: 2,
            child: Text(
              'F',
              style: TextStyle(
                fontFamily: 'Playfair Display',
                fontSize: 16,
                fontWeight: FontWeight.w700,
                height: 1.15,
                color: Color(0xFFF5F7FA),
              ),
            ),
          ),
          Positioned(
            right: 5,
            bottom: 5.5,
            child: Container(
              width: 4.5,
              height: 4.5,
              decoration: const BoxDecoration(color: Color(0xFF75A9F7), shape: BoxShape.circle),
            ),
          ),
        ],
      ),
    );
  }
}

class _ConnectionPill extends StatelessWidget {
  const _ConnectionPill({required this.connected, required this.label, required this.onTap});

  final bool connected;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final scheme = Theme.of(context).colorScheme;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: connected ? t.success.withValues(alpha: 0.12) : t.muted,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: t.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                color: connected ? t.success : t.mutedForeground,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 110),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: connected ? scheme.onSurface : t.mutedForeground,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _KeepAlive extends StatefulWidget {
  const _KeepAlive({required this.child});
  final Widget child;

  @override
  State<_KeepAlive> createState() => _KeepAliveState();
}

class _KeepAliveState extends State<_KeepAlive> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}
