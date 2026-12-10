// The in-app log's file (设置 → 日志) kept within bounds, and its entries
// told apart by what they say. Plain Dart, so that it runs without the app.
import 'dart:convert';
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

  // ---------------------------------------------------------------------
  // One thing said many times.

  static final _address = RegExp(r'https?://\S+');
  static final _number = RegExp(r'\d+');

  /// The part of an entry's [text] that says what it is about: its first
  /// line (the second too where the first is only the words in square
  /// brackets, as of mpv 报错), addresses left out.
  static String head(String text) {
    final lines = text.trimLeft().split('\n');
    var head = lines.first.trimRight();
    if (head.endsWith(']') && lines.length > 1) head = '$head ${lines[1]}';
    head = head.replaceAll(_address, 'URL');
    return head.length > 200 ? head.substring(0, 200) : head;
  }

  /// [head] without its numbers: entries the same in this say one thing,
  /// and are one card on the log page and one entry after [tidy].
  static String sameAs(String text) => head(text).replaceAll(_number, 'N');

  /// The file at the first start of another build, with what earlier
  /// builds logged: of each thing said ([sameAs]) the newest entry stays,
  /// with how many there were (`n`) and where they differed (`spread`, see
  /// [LogSpread]), for the log page and the next tidying. A phone's file
  /// held entries by the ten thousand, most of them the same few things;
  /// emptied, what they showed would be gone unread. A line that is not an
  /// entry goes.
  static Future<File> tidy(File file) async {
    try {
      final groups = <String, _Said>{};
      final lines = file
          .openRead()
          .transform(utf8.decoder)
          .transform(const LineSplitter());
      await for (final line in lines) {
        if (line.isEmpty) continue;
        final Map<String, dynamic> json;
        try {
          json = jsonDecode(line) as Map<String, dynamic>;
        } catch (_) {
          continue;
        }
        final text = '${json['error'] ?? ''}';
        final n = json.remove('n');
        final spread = json.remove('spread');
        // The same in every entry, and half of each.
        json.remove('deviceParameters');
        final said = groups.putIfAbsent(sameAs(text), _Said.new)
          ..count += n is int ? n : 1
          ..spread.add(text)
          ..spread.merge(spread);
        final newest = said.newest;
        if (newest == null ||
            '${json['dateTime']}'.compareTo('${newest['dateTime']}') >= 0) {
          said.newest = json;
        }
      }
      if (groups.isEmpty) return file;
      final out = [
        for (final said in groups.values)
          {
            ...said.newest!,
            if (said.count > 1) 'n': said.count,
            if (said.count > 1) 'spread': said.spread.toJson(),
          },
      ]..sort((a, b) => '${a['dateTime']}'.compareTo('${b['dateTime']}'));
      await file.writeAsString(
        out.map((json) => '${jsonEncode(json)}\n').join(),
        flush: true,
      );
    } catch (_) {}
    return file;
  }
}

/// One thing said in the log ([LogFile.sameAs]), while [LogFile.tidy] reads.
class _Said {
  int count = 0;
  final spread = LogSpread();
  Map<String, dynamic>? newest;
}

/// Where the entries that say one thing ([LogFile.sameAs]) differ: the
/// numbers of their heads, place by place, each with the least and the most
/// it was. Addresses are not in a head, and the time of an entry is not
/// looked at: those differ every time and tell nothing.
class LogSpread {
  final _least = <int?>[];
  final _most = <int?>[];

  void _note(int place, int? least, int? most) {
    while (_least.length <= place) {
      _least.add(null);
      _most.add(null);
    }
    if (least == null || most == null) return;
    final low = _least[place];
    final high = _most[place];
    if (low == null || least < low) _least[place] = least;
    if (high == null || most > high) _most[place] = most;
  }

  /// The numbers of [text]'s head.
  void add(String text) {
    var place = 0;
    for (final match in LogFile._number.allMatches(LogFile.head(text))) {
      // One too long to be a measure (an id) is none.
      final value = match.end - match.start > 15
          ? null
          : int.tryParse(match[0]!);
      _note(place++, value, value);
    }
  }

  /// What [toJson] gave, of entries tidied away before.
  void merge(Object? json) {
    if (json is! List) return;
    for (final (place, pair) in json.indexed) {
      if (pair case [final int least, final int most]) {
        _note(place, least, most);
      }
    }
  }

  List<List<int>?> toJson() => [
    for (var place = 0; place < _least.length; place++)
      switch ((_least[place], _most[place])) {
        (final least?, final most?) => [least, most],
        _ => null,
      },
  ];

  static const _stops = '，,。；;：:（）()[]【】「」、';

  /// The places that differed, each as the words around its number in
  /// [text]'s head and the least and the most it was: `共 Nms 2510–9120`.
  /// Empty if none did.
  String describe(String text) {
    final head = LogFile.head(text);
    final parts = <String>[];
    var place = 0;
    for (final match in LogFile._number.allMatches(head)) {
      final at = place++;
      if (at >= _least.length) break;
      final least = _least[at];
      final most = _most[at];
      if (least == null || most == null || least == most) continue;
      // The words before it, back to a stop or another number; the unit
      // after it.
      var from = match.start;
      while (from > 0 && match.start - from < 10) {
        final before = head[from - 1];
        if (_stops.contains(before) || LogFile._number.hasMatch(before)) break;
        from--;
      }
      var to = match.end;
      while (to < head.length &&
          to - match.end < 4 &&
          RegExp(r'[A-Za-z%]').hasMatch(head[to])) {
        to++;
      }
      parts.add(
        '${head.substring(from, match.start).trimLeft()}N'
        '${head.substring(match.end, to)} $least–$most',
      );
      if (parts.length == 6) break;
    }
    return parts.join('，');
  }
}
