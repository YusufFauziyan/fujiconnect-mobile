import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../protocol/gdrive.dart';
import '../theme.dart';

const _lastLinkKey = 'drive.lastLink';

/// The Google Drive source of the Photos tab: the pasted public link, the folders opened from it
/// (breadcrumb) and their contents. The Photos tab draws the photos with its own grid (sort, day
/// groups, select, batch save); this holds the Drive side.
class DriveBrowser extends ChangeNotifier {
  DriveClient? client;
  bool noKey = false;
  bool loading = false;
  String? error;
  String link = '';

  /// Folders opened from the link down to the one shown, each with its contents.
  final path = <({String id, DriveFolder folder})>[];
  DriveFolder? get current => path.isEmpty ? null : path.last.folder;

  bool _started = false;

  /// Loads the API key and reopens the last link (once).
  Future<void> start() async {
    if (_started) return;
    _started = true;
    final key = await DriveClient.bundledKey();
    final prefs = await SharedPreferences.getInstance();
    client = key == null ? null : DriveClient(key);
    noKey = key == null;
    link = prefs.getString(_lastLinkKey) ?? '';
    notifyListeners();
    if (client != null && link.isNotEmpty) await openLink(link);
  }

  Future<void> openLink(String text) async {
    final id = parseDriveId(text);
    if (id == null) {
      error = 'That doesn’t look like a Google Drive link.';
      notifyListeners();
      return;
    }
    final folder = await _load(id);
    if (folder == null) return;
    link = text.trim();
    (await SharedPreferences.getInstance()).setString(_lastLinkKey, link);
    path
      ..clear()
      ..add((id: id, folder: folder));
    notifyListeners();
  }

  Future<void> openFolder(String id) async {
    final folder = await _load(id);
    if (folder == null) return;
    path.add((id: id, folder: folder));
    notifyListeners();
  }

  /// Back to the breadcrumb entry at [index].
  void upTo(int index) {
    if (index < 0 || index >= path.length - 1) return;
    path.removeRange(index + 1, path.length);
    notifyListeners();
  }

  Future<void> refresh() async {
    if (path.isEmpty) return;
    final id = path.last.id;
    final folder = await _load(id);
    if (folder == null) return;
    path[path.length - 1] = (id: id, folder: folder);
    notifyListeners();
  }

  Future<DriveFolder?> _load(String id) async {
    final c = client;
    if (c == null || loading) return null;
    loading = true;
    error = null;
    notifyListeners();
    try {
      return await c.list(id);
    } catch (e) {
      error = e is DriveException ? e.message : 'Couldn’t reach Google Drive. Check your internet.';
      return null;
    } finally {
      loading = false;
      notifyListeners();
    }
  }
}

/// A browser-style address bar: link icon, the field, then Paste (empty) or a round go button.
class DriveLinkBar extends StatefulWidget {
  const DriveLinkBar({super.key, required this.browser});
  final DriveBrowser browser;

  @override
  State<DriveLinkBar> createState() => _DriveLinkBarState();
}

class _DriveLinkBarState extends State<DriveLinkBar> {
  late final _text = TextEditingController(text: widget.browser.link);
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _text.addListener(() => setState(() {}));
    _focus.addListener(() => setState(() {}));
    widget.browser.addListener(_sync);
  }

  /// Shows the remembered link once it loads, unless the user is typing.
  void _sync() {
    if (!_focus.hasFocus && _text.text.isEmpty && widget.browser.link.isNotEmpty) {
      _text.text = widget.browser.link;
    }
  }

  @override
  void dispose() {
    widget.browser.removeListener(_sync);
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _go() {
    _focus.unfocus();
    widget.browser.openLink(_text.text);
  }

  Future<void> _paste() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim();
    if (text == null || text.isEmpty) return;
    _text.text = text;
    _go();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final b = widget.browser;
    final primary = Theme.of(context).colorScheme.primary;
    final hasText = _text.text.isNotEmpty;
    return Container(
      height: 44,
      padding: const EdgeInsets.only(left: 14, right: 4),
      decoration: BoxDecoration(
        color: t.muted,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: _focus.hasFocus ? primary.withValues(alpha: 0.6) : t.border),
      ),
      child: Row(
        children: [
          Icon(Icons.link_rounded, size: 18, color: t.mutedForeground),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: _text,
              focusNode: _focus,
              enabled: !b.noKey,
              keyboardType: TextInputType.url,
              autocorrect: false,
              enableSuggestions: false,
              textInputAction: TextInputAction.go,
              onSubmitted: (_) => _go(),
              onTapOutside: (_) => _focus.unfocus(),
              style: const TextStyle(fontSize: 14),
              cursorColor: primary,
              decoration: InputDecoration(
                hintText: 'Paste a Google Drive link',
                hintStyle: TextStyle(color: t.mutedForeground, fontSize: 14),
                border: InputBorder.none,
                isDense: true,
                contentPadding: EdgeInsets.zero,
              ),
            ),
          ),
          if (hasText && !b.loading)
            GestureDetector(
              onTap: () {
                _text.clear();
                _focus.requestFocus();
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Icon(Icons.cancel_rounded, size: 17, color: t.mutedForeground),
              ),
            ),
          const SizedBox(width: 2),
          if (!hasText)
            TextButton(
              onPressed: b.noKey ? null : _paste,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                shape: const StadiumBorder(),
                textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
              child: const Text('Paste'),
            )
          else
            SizedBox.square(
              dimension: 36,
              child: IconButton.filled(
                padding: EdgeInsets.zero,
                onPressed: b.loading || b.noKey ? null : _go,
                icon: b.loading
                    ? const SizedBox.square(
                        dimension: 14,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                      )
                    : const Icon(Icons.arrow_forward_rounded, size: 18),
              ),
            ),
        ],
      ),
    );
  }
}

/// Breadcrumb of the opened folders, then the current folder's subfolders as chips.
class DriveFolderStrip extends StatelessWidget {
  const DriveFolderStrip({super.key, required this.browser});
  final DriveBrowser browser;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final primary = Theme.of(context).colorScheme.primary;
    final path = browser.path;
    final folders = browser.current?.folders ?? const [];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (path.length > 1)
          SizedBox(
            height: 30,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: path.length,
              separatorBuilder: (_, _) =>
                  Icon(Icons.chevron_right_rounded, size: 16, color: t.mutedForeground),
              itemBuilder: (_, i) {
                final last = i == path.length - 1;
                return GestureDetector(
                  onTap: last ? null : () => browser.upTo(i),
                  child: Center(
                    child: Text(
                      path[i].folder.name,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: last ? FontWeight.w600 : FontWeight.w400,
                        color: last ? null : t.mutedForeground,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        if (folders.isNotEmpty)
          SizedBox(
            height: 44,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              itemCount: folders.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (_, i) => Material(
                color: t.muted,
                shape: StadiumBorder(side: BorderSide(color: t.border)),
                child: InkWell(
                  customBorder: const StadiumBorder(),
                  onTap: browser.loading ? null : () => browser.openFolder(folders[i].id),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.folder_rounded, size: 16, color: primary),
                        const SizedBox(width: 6),
                        Text(
                          folders[i].name,
                          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
