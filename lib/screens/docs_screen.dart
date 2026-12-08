import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme.dart';

class _DocMeta {
  const _DocMeta(this.file, this.slug, this.title, this.category);
  final String file;
  final String slug;
  final String title;
  final String category;
}

const _docs = [
  _DocMeta('01-introduction.md', 'introduction', 'Introduction', 'Start'),
  _DocMeta('02-getting-started.md', 'getting-started', 'Getting Started', 'Start'),
  _DocMeta('03-supported-devices.md', 'supported-devices', 'Supported Devices', 'Start'),
  _DocMeta('04-camera-setup.md', 'camera-setup', 'Camera Setup', 'Camera'),
  _DocMeta('05-camera-pairing.md', 'camera-pairing', 'Camera Pairing', 'Camera'),
  _DocMeta('06-wifi-connection.md', 'wifi-connection', 'Wi-Fi Connection', 'Camera'),
  _DocMeta('07-photo-transfer.md', 'photo-transfer', 'Photo Transfer', 'Features'),
  _DocMeta('08-remote-camera.md', 'remote-camera', 'Remote Camera', 'Features'),
  _DocMeta('09-iphone-safari-compatibility.md', 'iphone-safari-compatibility', 'iPhone & Safari', 'Platform'),
  _DocMeta('10-troubleshooting.md', 'troubleshooting', 'Troubleshooting', 'Help'),
  _DocMeta('11-faq.md', 'faq', 'FAQ', 'Help'),
  _DocMeta('12-technical-architecture.md', 'technical-architecture', 'Architecture', 'Reference'),
  _DocMeta('13-api-reference.md', 'api-reference', 'API Reference', 'Reference'),
  _DocMeta('14-privacy-and-security.md', 'privacy-and-security', 'Privacy & Security', 'Reference'),
];

class DocsScreen extends StatefulWidget {
  const DocsScreen({super.key});

  @override
  State<DocsScreen> createState() => _DocsScreenState();
}

class _DocsScreenState extends State<DocsScreen> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final scheme = Theme.of(context).colorScheme;
    final q = _query.trim().toLowerCase();
    final filtered = q.isEmpty
        ? _docs
        : _docs
              .where((d) => d.title.toLowerCase().contains(q) || d.category.toLowerCase().contains(q))
              .toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Documentation'),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Divider(height: 1, color: t.border),
        ),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 576),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
            children: [
              TextField(
                onChanged: (v) => setState(() => _query = v),
                decoration: InputDecoration(
                  hintText: 'Search documentation…',
                  prefixIcon: const Icon(Icons.search_rounded, size: 20),
                  filled: true,
                  fillColor: scheme.surface,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide(color: t.border),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide(color: t.border),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              if (filtered.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 32),
                  child: Center(
                    child: Text('No articles match "$_query".', style: TextStyle(color: t.mutedForeground)),
                  ),
                )
              else
                Card(
                  child: Column(
                    children: [
                      for (var i = 0; i < filtered.length; i++) ...[
                        if (i > 0) Divider(height: 1, color: t.border),
                        ListTile(
                          title: Text(
                            filtered[i].title,
                            style: const TextStyle(fontWeight: FontWeight.w500, fontSize: 15),
                          ),
                          subtitle: Text(
                            filtered[i].category,
                            style: TextStyle(fontSize: 12, color: t.mutedForeground),
                          ),
                          trailing: Icon(Icons.chevron_right_rounded, color: t.mutedForeground),
                          onTap: () => Navigator.of(
                            context,
                          ).push(MaterialPageRoute<void>(builder: (_) => _DocReaderScreen(doc: filtered[i]))),
                        ),
                      ],
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DocReaderScreen extends StatelessWidget {
  const _DocReaderScreen({required this.doc});
  final _DocMeta doc;

  void _openLink(BuildContext context, String url) {
    if (url.startsWith('/docs/')) {
      final slug = url.substring('/docs/'.length).split('#').first;
      for (final d in _docs) {
        if (d.slug == slug) {
          Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => _DocReaderScreen(doc: d)));
          return;
        }
      }
    }
    Clipboard.setData(ClipboardData(text: url));
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Copied link: $url')));
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return Scaffold(
      appBar: AppBar(
        title: Text(doc.title),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Divider(height: 1, color: t.border),
        ),
      ),
      body: FutureBuilder<String>(
        future: rootBundle.loadString('assets/docs/${doc.file}'),
        builder: (context, snap) {
          if (!snap.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final blocks = _parseMarkdown(snap.data!);
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 576),
              child: ListView.separated(
                padding: const EdgeInsets.fromLTRB(16, 20, 16, 40),
                itemCount: blocks.length,
                separatorBuilder: (_, _) => const SizedBox(height: 12),
                itemBuilder: (context, i) => _buildBlock(context, blocks[i]),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildBlock(BuildContext context, _MdBlock b) {
    final t = context.tokens;
    final scheme = Theme.of(context).colorScheme;
    final bodyStyle = Theme.of(context).textTheme.bodyMedium!;

    switch (b.kind) {
      case _MdKind.h1:
        return Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Text(b.text, style: Theme.of(context).textTheme.headlineMedium),
        );
      case _MdKind.h2:
        return Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Text(b.text, style: Theme.of(context).textTheme.titleMedium),
        );
      case _MdKind.h3:
        return Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(b.text, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
        );
      case _MdKind.hr:
        return Divider(height: 16, color: t.border);
      case _MdKind.code:
        return Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: t.muted,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: t.border),
          ),
          child: SelectableText(
            b.text,
            style: TextStyle(fontFamily: 'Geist Mono', fontSize: 12.5, color: scheme.onSurface),
          ),
        );
      case _MdKind.quote:
        final isWarn = b.callout == 'WARNING' || b.callout == 'CAUTION';
        final accent = isWarn ? t.warning : scheme.primary;
        return Container(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(12),
            border: Border(left: BorderSide(color: accent, width: 3.5)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (b.callout != null) ...[
                Text(
                  b.callout!,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.5,
                    color: accent,
                  ),
                ),
                const SizedBox(height: 4),
              ],
              _richText(context, b.text, bodyStyle),
            ],
          ),
        );
      case _MdKind.table:
        final rows = b.rows ?? const [];
        if (rows.isEmpty) return const SizedBox.shrink();
        final colCount = rows.first.length;
        return ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Container(
            decoration: BoxDecoration(
              border: Border.all(color: t.border),
              borderRadius: BorderRadius.circular(12),
            ),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 340),
                child: Table(
                  defaultColumnWidth: const IntrinsicColumnWidth(),
                  border: TableBorder.symmetric(inside: BorderSide(color: t.border)),
                  children: [
                    for (var r = 0; r < rows.length; r++)
                      TableRow(
                        decoration: r == 0 ? BoxDecoration(color: t.muted) : null,
                        children: [
                          for (var c = 0; c < colCount; c++)
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                              child: _richText(
                                context,
                                c < rows[r].length ? rows[r][c] : '',
                                bodyStyle.copyWith(
                                  fontSize: 13,
                                  fontWeight: r == 0 ? FontWeight.w600 : FontWeight.w400,
                                ),
                              ),
                            ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      case _MdKind.bullet:
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              b.prefix ?? '•  ',
              style: TextStyle(color: scheme.primary, fontWeight: FontWeight.w600),
            ),
            Expanded(child: _richText(context, b.text, bodyStyle)),
          ],
        );
      case _MdKind.paragraph:
        return _richText(context, b.text, bodyStyle);
    }
  }

  Widget _richText(BuildContext context, String text, TextStyle base) {
    final scheme = Theme.of(context).colorScheme;
    final t = context.tokens;
    final spans = <InlineSpan>[];
    final pattern = RegExp(r'\*\*([^*]+)\*\*|`([^`]+)`|\[([^\]]+)\]\(([^)]+)\)');
    var last = 0;
    for (final m in pattern.allMatches(text)) {
      if (m.start > last) {
        spans.add(TextSpan(text: text.substring(last, m.start)));
      }
      if (m.group(1) != null) {
        spans.add(
          TextSpan(
            text: m.group(1),
            style: base.copyWith(fontWeight: FontWeight.w600),
          ),
        );
      } else if (m.group(2) != null) {
        spans.add(
          TextSpan(
            text: m.group(2),
            style: base.copyWith(
              fontFamily: 'Geist Mono',
              fontSize: (base.fontSize ?? 14) - 1,
              backgroundColor: t.muted,
            ),
          ),
        );
      } else if (m.group(3) != null && m.group(4) != null) {
        final label = m.group(3)!;
        final url = m.group(4)!;
        spans.add(
          TextSpan(
            text: label,
            style: base.copyWith(
              color: scheme.primary,
              decoration: TextDecoration.underline,
              decorationColor: scheme.primary,
            ),
            recognizer: TapGestureRecognizer()..onTap = () => _openLink(context, url),
          ),
        );
      }
      last = m.end;
    }
    if (last < text.length) {
      spans.add(TextSpan(text: text.substring(last)));
    }
    return Text.rich(TextSpan(style: base, children: spans));
  }
}

enum _MdKind { h1, h2, h3, hr, code, quote, table, bullet, paragraph }

class _MdBlock {
  const _MdBlock(this.kind, this.text, {this.rows, this.callout, this.prefix});
  final _MdKind kind;
  final String text;
  final List<List<String>>? rows;
  final String? callout;
  final String? prefix;
}

List<_MdBlock> _parseMarkdown(String raw) {
  final lines = raw.split('\n');
  final blocks = <_MdBlock>[];
  var i = 0;

  if (lines.isNotEmpty && lines.first.trim() == '---') {
    i = 1;
    while (i < lines.length && lines[i].trim() != '---') {
      i++;
    }
    i++;
  }

  final para = <String>[];
  void flushPara() {
    if (para.isEmpty) return;
    blocks.add(_MdBlock(_MdKind.paragraph, para.join(' ')));
    para.clear();
  }

  while (i < lines.length) {
    final line = lines[i];
    final trimmed = line.trim();

    if (trimmed.startsWith('```')) {
      flushPara();
      i++;
      final code = <String>[];
      while (i < lines.length && !lines[i].trim().startsWith('```')) {
        code.add(lines[i]);
        i++;
      }
      blocks.add(_MdBlock(_MdKind.code, code.join('\n')));
      i++;
      continue;
    }

    if (trimmed.startsWith('|') && trimmed.endsWith('|')) {
      flushPara();
      final tableRows = <List<String>>[];
      while (i < lines.length) {
        final tLine = lines[i].trim();
        if (!(tLine.startsWith('|') && tLine.endsWith('|'))) break;
        final cells = tLine.substring(1, tLine.length - 1).split('|').map((c) => c.trim()).toList();
        final isSeparator = cells.every((c) => RegExp(r'^:?-{2,}:?$').hasMatch(c));
        if (!isSeparator) tableRows.add(cells);
        i++;
      }
      if (tableRows.isNotEmpty) {
        blocks.add(_MdBlock(_MdKind.table, '', rows: tableRows));
      }
      continue;
    }

    if (trimmed.startsWith('>')) {
      flushPara();
      final quoteLines = <String>[];
      String? callout;
      while (i < lines.length && lines[i].trim().startsWith('>')) {
        var q = lines[i].trim().substring(1).trim();
        final calloutMatch = RegExp(r'^\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\]\s*$').firstMatch(q);
        if (calloutMatch != null && quoteLines.isEmpty && callout == null) {
          callout = calloutMatch.group(1);
        } else if (q.isNotEmpty) {
          quoteLines.add(q);
        }
        i++;
      }
      blocks.add(_MdBlock(_MdKind.quote, quoteLines.join(' '), callout: callout));
      continue;
    }

    if (trimmed.isEmpty) {
      flushPara();
    } else if (trimmed == '---' || trimmed == '***') {
      flushPara();
      blocks.add(const _MdBlock(_MdKind.hr, ''));
    } else if (trimmed.startsWith('# ')) {
      flushPara();
      blocks.add(_MdBlock(_MdKind.h1, trimmed.substring(2)));
    } else if (trimmed.startsWith('## ')) {
      flushPara();
      blocks.add(_MdBlock(_MdKind.h2, trimmed.substring(3)));
    } else if (trimmed.startsWith('### ')) {
      flushPara();
      blocks.add(_MdBlock(_MdKind.h3, trimmed.substring(4)));
    } else if (trimmed.startsWith('- ') || trimmed.startsWith('* ')) {
      flushPara();
      blocks.add(_MdBlock(_MdKind.bullet, trimmed.substring(2)));
    } else {
      final numMatch = RegExp(r'^(\d+\.)\s+(.*)$').firstMatch(trimmed);
      if (numMatch != null) {
        flushPara();
        blocks.add(_MdBlock(_MdKind.bullet, numMatch.group(2)!, prefix: '${numMatch.group(1)}  '));
      } else {
        para.add(trimmed);
      }
    }
    i++;
  }
  flushPara();
  return blocks;
}
