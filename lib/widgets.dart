import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import 'app_state.dart';
import 'theme.dart';

/// rounded-2xl card with a subtle border and a title row.
class SectionCard extends StatelessWidget {
  const SectionCard({super.key, required this.title, this.badge, required this.children});

  final String title;
  final String? badge;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                ),
                if (badge != null) Badge(badge!),
              ],
            ),
            const SizedBox(height: 10),
            ...children,
          ],
        ),
      ),
    );
  }
}

/// Feature label, e.g. "Experimental" (AGENTS.md: unverified features are labeled).
class Badge extends StatelessWidget {
  const Badge(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      decoration: BoxDecoration(
        color: t.warning.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        text,
        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: t.warning),
      ),
    );
  }
}

class Muted extends StatelessWidget {
  const Muted(this.text, {super.key, this.size = 14, this.align});
  final String text;
  final double size;
  final TextAlign? align;

  @override
  Widget build(BuildContext context) => Text(
    text,
    textAlign: align,
    style: TextStyle(fontSize: size, color: context.tokens.mutedForeground, height: 1.4),
  );
}

class StatusDot extends StatelessWidget {
  const StatusDot({super.key, required this.on});
  final bool on;

  @override
  Widget build(BuildContext context) => Container(
    width: 8,
    height: 8,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: on ? context.tokens.success : context.tokens.mutedForeground.withValues(alpha: 0.5),
    ),
  );
}

String _hms(DateTime t) => [t.hour, t.minute, t.second].map((v) => v.toString().padLeft(2, '0')).join(':');

/// A log entry as plain text, columns aligned (for Copy).
String logText(LogEntry e) =>
    '${_hms(e.time)}  ${e.level.toUpperCase().padRight(5)}  ${e.scope.padRight(10)}  ${e.message}';

/// Formats [entries] (oldest first) as a Markdown document.
String logsToMarkdown(Iterable<LogEntry> entries) {
  final list = entries.toList();
  final now = DateTime.now().toIso8601String();
  final body = list.map(logText).join('\n');
  return '# FujiConnect Connection Logs\n\n'
      '- **Exported**: `$now`\n'
      '- **Entries**: ${list.length}\n\n'
      '```text\n$body\n```\n';
}

/// Copies [entries] (oldest first) as Markdown to the clipboard.
Future<void> copyLogsMarkdown(BuildContext context, Iterable<LogEntry> entries) async {
  await Clipboard.setData(ClipboardData(text: logsToMarkdown(entries)));
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Logs copied as Markdown.')));
}

/// Exports [entries] (oldest first) as a `.md` file via the system share sheet.
Future<void> shareLogsMarkdown(BuildContext context, Iterable<LogEntry> entries) async {
  final dir = await Directory.systemTemp.createTemp('fujiconnect_logs');
  final now = DateTime.now();
  String pad(int v) => v.toString().padLeft(2, '0');
  final stamp =
      '${now.year}${pad(now.month)}${pad(now.day)}-${pad(now.hour)}${pad(now.minute)}${pad(now.second)}';
  final file = File('${dir.path}/fujiconnect-logs-$stamp.md');
  await file.writeAsString(logsToMarkdown(entries));
  if (!context.mounted) return;
  final size = MediaQuery.sizeOf(context);
  await SharePlus.instance.share(
    ShareParams(
      files: [XFile(file.path, mimeType: 'text/markdown')],
      sharePositionOrigin: Rect.fromCenter(center: size.center(Offset.zero), width: 1, height: 1),
    ),
  );
}

/// One log entry: time in a fixed column, a coloured level badge and the source, the message
/// wrapped below them.
class LogLine extends StatelessWidget {
  const LogLine(this.entry, {super.key});
  final LogEntry entry;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final scheme = Theme.of(context).colorScheme;
    final color = switch (entry.level) {
      'error' => scheme.error,
      'warn' => t.warning,
      'info' => scheme.primary,
      _ => t.mutedForeground,
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 62,
            child: Text(
              _hms(entry.time),
              style: TextStyle(
                fontFamily: 'Geist Mono',
                fontSize: 11.5,
                color: t.mutedForeground,
                height: 1.5,
              ),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                      decoration: BoxDecoration(
                        color: color.withValues(alpha: 0.13),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        entry.level.toUpperCase(),
                        style: TextStyle(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.4,
                          color: color,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      entry.scope,
                      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: t.mutedForeground),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  entry.message,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.35,
                    color: entry.level == 'error' ? scheme.error : scheme.onSurface,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

String formatErrorMessage(Object e) {
  var msg = '$e'.trim();
  if (msg.startsWith('Bad state: ')) msg = msg.substring('Bad state: '.length);
  final fbp = RegExp(r'^FlutterBluePlusException\s*\|\s*[^|]+\|\s*fbp-code:\s*\d+\s*\|\s*');
  msg = msg.replaceFirst(fbp, '');
  return msg;
}

void showError(BuildContext context, Object e) {
  final msg = formatErrorMessage(e);
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 4),
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        content: Text(msg, maxLines: 2, overflow: TextOverflow.ellipsis),
      ),
    );
}

void showInfo(BuildContext context, String text) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 3),
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        content: Text(text, maxLines: 2, overflow: TextOverflow.ellipsis),
      ),
    );
}

const _systemChannel = MethodChannel('dev.fujiconnect/system');

/// Opens iOS Settings directly to `'bluetooth'` or `'wifi'` when permitted by the OS; informs the
/// user politely if iOS blocks direct deep-linking instead of opening the app's own settings page.
Future<void> openSystemSettings(BuildContext context, String target) async {
  var opened = false;
  try {
    opened = (await _systemChannel.invokeMethod<bool>('openSettings', {'target': target})) ?? false;
  } catch (_) {}
  if (!opened && context.mounted) {
    showInfo(
      context,
      target == 'wifi'
          ? 'Open Settings → Wi-Fi (or Control Center) on your iPhone.'
          : 'Open Settings → Bluetooth on your iPhone.',
    );
  }
}

const notAffiliated =
    'FujiConnect is an independent project, not affiliated with, endorsed by or sponsored by FUJIFILM Corporation.';

/// Bottom padding so content clears the floating tab bar.
const tabBarClearance = 96.0;
