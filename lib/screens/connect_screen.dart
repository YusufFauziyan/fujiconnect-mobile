import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../app_state.dart';
import '../main.dart';
import '../protocol/ble_fuji.dart';
import '../theme.dart';
import '../widgets.dart';

class ConnectScreen extends StatefulWidget {
  const ConnectScreen({super.key, required this.onOpenPhotos});
  final VoidCallback onOpenPhotos;

  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends State<ConnectScreen> with WidgetsBindingObserver {
  bool _scanning = false;
  bool _bleFailed = false; // the last Bluetooth connect failed: the forget-device tip stands out
  bool _revealPassword = false;
  BluetoothAdapterState _adapter = BluetoothAdapterState.unknown;
  StreamSubscription<BluetoothAdapterState>? _adapterSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _adapterSub = FlutterBluePlus.adapterState.listen((s) {
      if (mounted && s != _adapter) setState(() => _adapter = s);
    }, onError: (_) {});
  }

  @override
  void dispose() {
    _adapterSub?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState lifecycle) {
    if (lifecycle != AppLifecycleState.resumed || !mounted) return;
    final state = AppScope.of(context);
    if (state.ble != null && state.wifiAp != null && !state.wifiConnected && !state.wifiBusy) {
      state.connectWifiSession(silent: true);
    }
  }

  Future<void> _copy(String text, String what) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$what copied.')));
  }

  Future<void> _scan() async {
    setState(() => _scanning = true);
    try {
      await FlutterBluePlus.startScan(
        withMsd: [MsdFilter(fujifilmCompanyId)],
        timeout: const Duration(seconds: 15),
      );
      await FlutterBluePlus.isScanning.where((s) => !s).first;
    } catch (e) {
      if (mounted) showError(context, 'Scan failed: $e');
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  /// A Bluetooth connect; on failure highlights the compact troubleshooting tip below.
  Future<void> _connectBle(Future<void> Function() job) async {
    setState(() => _bleFailed = false);
    try {
      await job();
    } catch (e) {
      if (!mounted) return;
      setState(() => _bleFailed = true);
      showError(context, 'Bluetooth failed: ${formatErrorMessage(e)}');
    }
  }

  Future<void> _run(Future<void> Function() job) async {
    try {
      await job();
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final ble = state.ble;
    return RefreshIndicator.adaptive(
      onRefresh: () async {
        if (ble == null && !_scanning && !state.bleBusy) {
          await _scan();
        }
      },
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 16, 16, tabBarClearance),
        children: [
          SectionCard(
            title: 'Bluetooth',
            badge: 'Experimental',
            children: [
              Row(
                children: [
                  StatusDot(on: ble != null),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      ble != null
                          ? 'Connected to ${ble.name.isEmpty ? 'Camera' : ble.name}'
                          : 'Not connected',
                      style: const TextStyle(fontWeight: FontWeight.w500),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Muted('This phone appears on the camera as ${state.identity}.', size: 13),
              const SizedBox(height: 14),
              if (_adapter != BluetoothAdapterState.on && _adapter != BluetoothAdapterState.unknown)
                _LinkedLine(
                  children: [
                    const TextSpan(text: 'Bluetooth is off or not allowed. Turn it on in '),
                    _settingsLink(context, 'Settings → Bluetooth', 'bluetooth'),
                    const TextSpan(text: '.'),
                  ],
                )
              else if (ble != null)
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton(
                      onPressed: () => _run(state.disconnectBle),
                      child: const Text('Disconnect'),
                    ),
                  ],
                )
              else
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: _scanning || state.bleBusy ? null : _scan,
                      icon: _scanning
                          ? const SizedBox.square(
                              dimension: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.bluetooth_searching, size: 18),
                      label: Text(_scanning ? 'Scanning…' : 'Find camera'),
                    ),
                    if (state.lastCameraId != null)
                      OutlinedButton(
                        onPressed: state.bleBusy ? null : () => _connectBle(state.reconnectBle),
                        child: const Text('Reconnect last camera'),
                      ),
                  ],
                ),
              if (ble == null)
                _ScanResults(
                  busy: state.bleBusy,
                  onPick: (r) => _connectBle(
                    () => state.connectBle(
                      r.device,
                      token: tokenFromManufacturerData(r.advertisementData.manufacturerData),
                    ),
                  ),
                ),
              if (ble == null && !state.bleBusy) ...[
                const SizedBox(height: 12),
                _BleTip(highlight: _bleFailed),
              ],
              if (state.bleBusy) ...[
                const SizedBox(height: 12),
                const LinearProgressIndicator(),
                const SizedBox(height: 6),
                const Muted(
                  'Connecting… Confirm the pairing request on the phone or camera if one appears.',
                  size: 13,
                ),
              ],
            ],
          ),
          const SizedBox(height: 14),
          SectionCard(
            title: 'Camera Wi-Fi',
            badge: 'Experimental',
            children: [
              if (state.wifiConnected) ...[
                Row(
                  children: [
                    const StatusDot(on: true),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Photo session open: ${state.wifi.cameraName}, ${state.wifi.handles.length} photos',
                        style: const TextStyle(fontWeight: FontWeight.w500),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton(onPressed: widget.onOpenPhotos, child: const Text('Open photos')),
                    OutlinedButton(
                      onPressed: () => _run(state.closeWifi),
                      child: const Text('Leave camera Wi-Fi'),
                    ),
                  ],
                ),
              ] else if (state.wifiAp case final ap?) ...[
                _WifiCredentialsBox(
                  ssid: ap.ssid,
                  password: ap.password,
                  reveal: _revealPassword,
                  onToggleReveal: () => setState(() => _revealPassword = !_revealPassword),
                  onCopySsid: () => _copy(ap.ssid, 'Network name'),
                  onCopyPassword: () => _copy(ap.password, 'Password'),
                ),
                const SizedBox(height: 12),
                _LinkedLine(
                  size: 12.5,
                  children: [
                    TextSpan(text: '1. Join ${ap.ssid} in '),
                    _settingsLink(context, 'Settings → Wi-Fi', 'wifi'),
                    const TextSpan(text: ' (copy the password above).\n'),
                    const TextSpan(
                      text:
                          '2. Return here — it connects automatically, or tap “Connect photo session”.\n'
                          '3. If the camera asks, press OK to allow access.',
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: state.wifiBusy ? null : () => _run(state.connectWifiSession),
                      icon: state.wifiBusy
                          ? const SizedBox.square(
                              dimension: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.wifi, size: 18),
                      label: Text(state.wifiBusy ? 'Connecting…' : 'Connect photo session'),
                    ),
                    OutlinedButton(
                      onPressed: ble == null || state.wifiBusy ? null : () => _run(state.startCameraWifi),
                      child: const Text('Ask again'),
                    ),
                  ],
                ),
                if (state.wifiBusy && state.wifiStep.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Muted(state.wifiStep, size: 13),
                ],
              ] else ...[
                const Muted(
                  'Browse and save photos, and shoot with live view, over the camera’s own Wi-Fi. '
                  'Bluetooth turns it on; then join the network shown here.',
                ),
                const SizedBox(height: 14),
                FilledButton.icon(
                  onPressed: ble == null || state.wifiBusy ? null : () => _run(state.startCameraWifi),
                  icon: state.wifiBusy
                      ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.wifi, size: 18),
                  label: Text(state.wifiBusy ? 'Starting camera Wi-Fi…' : 'Turn on camera Wi-Fi'),
                ),
                const SizedBox(height: 8),
                if (state.wifiBusy)
                  Muted(state.wifiStep, size: 13)
                else if (ble == null)
                  const Muted('Connect Bluetooth first.', size: 13),
              ],
            ],
          ),
          const SizedBox(height: 14),
          _Logs(entries: state.logs),
          const SizedBox(height: 20),
          const Muted(notAffiliated, size: 12, align: TextAlign.center),
        ],
      ),
    );
  }
}

class _WifiCredentialsBox extends StatelessWidget {
  const _WifiCredentialsBox({
    required this.ssid,
    required this.password,
    required this.reveal,
    required this.onToggleReveal,
    required this.onCopySsid,
    required this.onCopyPassword,
  });

  final String ssid;
  final String password;
  final bool reveal;
  final VoidCallback onToggleReveal;
  final VoidCallback onCopySsid;
  final VoidCallback onCopyPassword;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
      decoration: BoxDecoration(color: t.muted, borderRadius: BorderRadius.circular(14)),
      child: Column(
        children: [
          Row(
            children: [
              SizedBox(width: 72, child: Muted('Network', size: 13)),
              Expanded(
                child: Text(
                  ssid,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontFamily: 'Geist Mono', fontSize: 13),
                ),
              ),
              IconButton(
                icon: const Icon(Icons.copy_rounded, size: 18),
                tooltip: 'Copy network name',
                onPressed: onCopySsid,
              ),
            ],
          ),
          Row(
            children: [
              SizedBox(width: 72, child: Muted('Password', size: 13)),
              Expanded(
                child: Text(
                  password.isEmpty ? 'none' : (reveal ? password : '••••••••'),
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontFamily: 'Geist Mono', fontSize: 13),
                ),
              ),
              if (password.isNotEmpty) ...[
                IconButton(
                  icon: Icon(reveal ? Icons.visibility_off_outlined : Icons.visibility_outlined, size: 18),
                  tooltip: reveal ? 'Hide password' : 'Show password',
                  onPressed: onToggleReveal,
                ),
                IconButton(
                  icon: const Icon(Icons.copy_rounded, size: 18),
                  tooltip: 'Copy password',
                  onPressed: onCopyPassword,
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

class _ScanResults extends StatelessWidget {
  const _ScanResults({required this.busy, required this.onPick});
  final bool busy;
  final void Function(ScanResult) onPick;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<ScanResult>>(
      stream: FlutterBluePlus.scanResults,
      builder: (context, snap) {
        final results = snap.data ?? const [];
        if (results.isEmpty) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Column(
            children: [
              for (final r in results)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.photo_camera_outlined),
                  title: Text(r.advertisementData.advName.isEmpty ? 'Camera' : r.advertisementData.advName),
                  subtitle: Text(
                    tokenFromManufacturerData(r.advertisementData.manufacturerData) != null
                        ? 'In pairing mode'
                        : 'Signal ${r.rssi} dBm',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  enabled: !busy,
                  onTap: () => onPick(r),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _Logs extends StatelessWidget {
  const _Logs({required this.entries});
  final List<LogEntry> entries;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final visible = entries.where((e) => e.level != 'debug').toList().reversed.take(80).toList();
    return Card(
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        shape: const Border(),
        title: const Text('Logs', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
        subtitle: Muted('${visible.length} recent entries', size: 12),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        children: [
          if (entries.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton.icon(
                    onPressed: () => copyLogsMarkdown(context, entries),
                    icon: const Icon(Icons.copy_rounded, size: 16),
                    label: const Text('Copy .md'),
                  ),
                  const SizedBox(width: 4),
                  TextButton.icon(
                    onPressed: () => shareLogsMarkdown(context, entries),
                    icon: const Icon(Icons.download_rounded, size: 16),
                    label: const Text('Download .md'),
                  ),
                ],
              ),
            ),
          if (visible.isEmpty) const Muted('Nothing yet.', size: 13),
          for (final (i, e) in visible.indexed) ...[
            if (i > 0) Divider(height: 1, color: t.border),
            LogLine(e),
          ],
        ],
      ),
    );
  }
}

/// What to do when Bluetooth won't connect: forget the camera on the iPhone (and the phone on the
/// camera), then pair again. Compact by default; tap to expand steps.
class _BleTip extends StatefulWidget {
  const _BleTip({required this.highlight});
  final bool highlight;

  @override
  State<_BleTip> createState() => _BleTipState();
}

class _BleTipState extends State<_BleTip> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final highlight = widget.highlight;
    final color = highlight ? t.warning : t.mutedForeground;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      decoration: BoxDecoration(
        color: highlight ? t.warning.withValues(alpha: 0.10) : t.muted,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: highlight ? t.warning.withValues(alpha: 0.5) : Colors.transparent),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => setState(() => _expanded = !_expanded),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.lightbulb_outline_rounded, size: 17, color: color),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      highlight ? 'Bluetooth won’t connect? Tap for steps' : 'Bluetooth won’t connect?',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: highlight ? t.warning : t.mutedForeground,
                      ),
                    ),
                  ),
                  Icon(
                    _expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                    size: 18,
                    color: color,
                  ),
                ],
              ),
              if (_expanded) ...[
                const SizedBox(height: 6),
                _LinkedLine(
                  size: 12.5,
                  children: [
                    const TextSpan(text: '1. On the iPhone: '),
                    _settingsLink(context, 'Settings → Bluetooth', 'bluetooth'),
                    const TextSpan(
                      text:
                          ', tap ⓘ next to the camera, then “Forget This Device”.\n'
                          '2. On the camera: delete this phone from its Bluetooth pairing list.\n'
                          '3. Come back here, scan, and pair again.',
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

InlineSpan _settingsLink(BuildContext context, String label, String target) {
  final primary = Theme.of(context).colorScheme.primary;
  return WidgetSpan(
    alignment: PlaceholderAlignment.baseline,
    baseline: TextBaseline.alphabetic,
    child: GestureDetector(
      onTap: () => openSystemSettings(context, target),
      child: Text(
        label,
        style: TextStyle(
          color: primary,
          fontWeight: FontWeight.w600,
          decoration: TextDecoration.underline,
          decorationColor: primary,
        ),
      ),
    ),
  );
}

class _LinkedLine extends StatelessWidget {
  const _LinkedLine({required this.children, this.size = 14});
  final List<InlineSpan> children;
  final double size;

  @override
  Widget build(BuildContext context) {
    return DefaultTextStyle.merge(
      style: TextStyle(fontSize: size, color: context.tokens.mutedForeground, height: 1.4),
      child: Text.rich(TextSpan(children: children)),
    );
  }
}
