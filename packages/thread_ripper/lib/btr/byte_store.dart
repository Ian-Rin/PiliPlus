// What the proxy has downloaded, kept past the request and the proxy that
// downloaded it (the app's 弱网模式).
//
// mpv drops everything it had ahead at a change of quality, and a file
// opened again (a stream that broke, a socket iOS took away) starts with
// nothing: the same bytes were downloaded a second time, the sound's at
// every change of the picture's quality though the sound never changed.
// Here they are kept by file, and a request that asks for bytes that are
// here gets them at once.
//
// - A file is the last segment of its addresses' path (the video's part,
//   its quality and codec are in it; every CDN node serves it under that
//   name), with its length: another length is another file.
// - What is behind the playhead is let go as the app says where that is
//   ([played]), so that what is kept is what a request would ask for.
// - Over [maxBytes], the file least lately used gives up its furthest
//   bytes first; when only the file being written is left, it is the
//   furthest of its own, so what is kept stays next to the playhead.
import 'dart:collection';
import 'dart:typed_data';

class RipperByteStore {
  RipperByteStore({this.maxBytes = 64 * 1024 * 1024});

  final int maxBytes;

  // In order of use, the least lately used first.
  final _files = <String, _Kept>{};
  int _bytes = 0;

  /// All that is kept, heads too.
  int get bytes => _bytes;

  _Kept? _of(String file, int total, {bool make = false}) {
    if (file.isEmpty) return null;
    var kept = _files.remove(file);
    if (kept != null && kept.total != total) {
      _bytes -= kept.bytes;
      kept = null;
    }
    if (kept == null && make) kept = _Kept(total);
    if (kept != null) _files[file] = kept;
    return kept;
  }

  /// The first bytes of [file] (its init segment and index), if kept.
  ({Uint8List bytes, int total})? head(String file) {
    final kept = _files[file];
    final head = kept?.head;
    return head == null ? null : (bytes: head, total: kept!.total);
  }

  void putHead(String file, int total, Uint8List bytes) {
    final kept = _of(file, total, make: true);
    if (kept == null || kept.head != null || bytes.isEmpty) return;
    kept
      ..head = bytes
      ..bytes += bytes.length;
    _bytes += bytes.length;
    _fit(kept);
  }

  /// [bytes] of [file] from [start]. What is here already stays as it is.
  void put(String file, int total, int start, Uint8List bytes) {
    final kept = _of(file, total, make: true);
    if (kept == null) return;
    final chunks = kept.chunks;
    var at = start;
    var data = bytes;
    while (data.isNotEmpty) {
      final before = chunks.lastKeyBefore(at + 1);
      if (before != null) {
        final covered = before + chunks[before]!.length - at;
        if (covered >= data.length) break;
        if (covered > 0) {
          data = Uint8List.sublistView(data, covered);
          at += covered;
          continue;
        }
      }
      final after = chunks.firstKeyAfter(at);
      final room = after == null || after - at > data.length
          ? data.length
          : after - at;
      chunks[at] = room == data.length
          ? data
          : Uint8List.sublistView(data, 0, room);
      kept.bytes += room;
      _bytes += room;
      at += room;
      data = Uint8List.sublistView(data, room);
    }
    _fit(kept);
  }

  /// Whether the byte at [at] of [file] is here.
  bool has(String file, int at) {
    final chunks = _files[file]?.chunks;
    final key = chunks?.lastKeyBefore(at + 1);
    return key != null && key + chunks![key]!.length > at;
  }

  /// Where the first bytes kept after [from] begin, if any are.
  int? nextAt(String file, int from) =>
      _files[file]?.chunks.firstKeyAfter(from);

  /// The bytes of [file] from [start] that are here without a gap, up to
  /// [end] and [most] of them; null if the one at [start] is not.
  List<Uint8List>? take(
    String file,
    int total,
    int start,
    int end, {
    required int most,
  }) {
    if (_files[file]?.total != total || !has(file, start)) return null;
    final chunks = _of(file, total)!.chunks;
    var key = chunks.lastKeyBefore(start + 1)!;
    var left = end - start + 1 < most ? end - start + 1 : most;
    var at = start;
    final out = <Uint8List>[];
    while (left > 0) {
      final chunk = chunks[key];
      if (chunk == null) break;
      final from = at - key;
      final length = chunk.length - from < left ? chunk.length - from : left;
      out.add(Uint8List.sublistView(chunk, from, from + length));
      at += length;
      left -= length;
      key = at;
    }
    return out;
  }

  /// Playback of [file] is past the byte [below]: what ends before it goes.
  void played(String file, int below) {
    final kept = _files[file];
    if (kept == null) return;
    final chunks = kept.chunks;
    while (chunks.isNotEmpty) {
      final first = chunks.firstKey()!;
      final length = chunks[first]!.length;
      if (first + length > below) break;
      chunks.remove(first);
      kept.bytes -= length;
      _bytes -= length;
    }
  }

  /// [file] is not what was kept under its name (its length changed).
  void drop(String file) {
    final kept = _files.remove(file);
    if (kept != null) _bytes -= kept.bytes;
  }

  void clear() {
    _files.clear();
    _bytes = 0;
  }

  void _fit(_Kept writing) {
    while (_bytes > maxBytes) {
      String? name;
      for (final entry in _files.entries) {
        if (!identical(entry.value, writing)) {
          name = entry.key;
          break;
        }
      }
      final kept = name == null ? writing : _files[name]!;
      final chunks = kept.chunks;
      if (chunks.isEmpty) {
        // Another file's head alone: all of it goes. The one being
        // written keeps its head whatever the size.
        if (name == null) return;
        _files.remove(name);
        _bytes -= kept.bytes;
        continue;
      }
      final last = chunks.lastKey()!;
      final length = chunks.remove(last)!.length;
      kept.bytes -= length;
      _bytes -= length;
    }
  }
}

class _Kept {
  _Kept(this.total);

  final int total;
  Uint8List? head;
  final chunks = SplayTreeMap<int, Uint8List>();
  int bytes = 0;
}
