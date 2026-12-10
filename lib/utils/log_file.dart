// The in-app log's file (设置 → 日志) kept within bounds. Plain Dart, so that
// it runs without the app.
import 'dart:io';
import 'dart:typed_data';

abstract final class LogFile {
  // The file only ever grew: a phone's held entries by the ten thousand,
  // and the log page reads all of it. Past [_mostBytes] at a start of the
  // app, its last [_keptBytes] are kept, from the first whole entry in them.
  static const _mostBytes = 2 * 1024 * 1024;
  static const _keptBytes = 1024 * 1024;

  static Future<File> trim(File file) async {
    try {
      final length = await file.length();
      if (length <= _mostBytes) return file;
      final raf = await file.open();
      final Uint8List tail;
      try {
        await raf.setPosition(length - _keptBytes);
        tail = await raf.read(_keptBytes);
      } finally {
        await raf.close();
      }
      // An entry is a line. Without a line's end in them nothing is whole.
      final from = tail.indexOf(0x0A) + 1;
      await file.writeAsBytes(
        from == 0 ? const [] : Uint8List.sublistView(tail, from),
        flush: true,
      );
    } catch (_) {}
    return file;
  }

  // The same thing said over and over (a picture that does not load, at
  // every look at it) is written once in [_sameWithin]; the next one after
  // that says how many were left out.
  static const _sameWithin = Duration(minutes: 10);
  static final _seen = <String, ({DateTime at, int skipped})>{};

  /// How many entries of this [text] and [stack] were left out since one
  /// was last written, or null if this one is to be left out too.
  static int? repeats(String text, String? stack, [DateTime? at]) {
    final key =
        '${text.length > 300 ? text.substring(0, 300) : text}'
        '|${(stack ?? '').split('\n').first}';
    final now = at ?? DateTime.now();
    final seen = _seen[key];
    if (seen != null && now.difference(seen.at) < _sameWithin) {
      _seen[key] = (at: seen.at, skipped: seen.skipped + 1);
      return null;
    }
    if (_seen.length >= 128) {
      _seen.removeWhere((_, value) => now.difference(value.at) >= _sameWithin);
      if (_seen.length >= 128) _seen.clear();
    }
    _seen[key] = (at: now, skipped: 0);
    return seen?.skipped ?? 0;
  }
}
