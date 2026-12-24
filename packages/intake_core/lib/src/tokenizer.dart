/// BERT 分词：汉字逐字、标点单独成词、其余按空白切词后做 WordPiece。位置按码点（rune）算。
library;

const maxLen = 128;
const _clsId = 101, _sepId = 102, _unkId = 100;

final _space = RegExp(r'\s');
final _control = RegExp(r'\p{C}', unicode: true);
final _asciiPunct = RegExp(r'[!-/:-@\[-`{-~]');
final _punct = RegExp(r'\p{P}', unicode: true);

bool _isCjk(int p) =>
    (p >= 0x4e00 && p <= 0x9fff) ||
    (p >= 0x3400 && p <= 0x4dbf) ||
    (p >= 0x20000 && p <= 0x2a6df) ||
    (p >= 0x2a700 && p <= 0x2b73f) ||
    (p >= 0x2b740 && p <= 0x2b81f) ||
    (p >= 0x2b820 && p <= 0x2ceaf) ||
    (p >= 0xf900 && p <= 0xfaff) ||
    (p >= 0x2f800 && p <= 0x2fa1f);

class Encoded {
  Encoded(this.ids, this.offsets, this.chars);

  /// 含 [CLS] 和 [SEP] 的词编号。
  final List<int> ids;

  /// 每个词对应原文的 [起, 止)；特殊词为 (0, 0)。
  final List<(int, int)> offsets;

  /// 原文按码点拆开。
  final List<String> chars;
}

Encoded tokenize(String text, Map<String, int> vocab) {
  final chars = [for (final r in text.runes) String.fromCharCode(r)];
  final words = <(int, int)>[];
  var start = -1;
  void flush(int i) {
    if (start >= 0) {
      words.add((start, i));
      start = -1;
    }
  }

  for (var i = 0; i < chars.length; i++) {
    final c = chars[i];
    final isBreak = c == '\u0000' ||
        c == '\ufffd' ||
        _space.hasMatch(c) ||
        (c != '\t' && c != '\n' && c != '\r' && _control.hasMatch(c));
    if (isBreak) {
      flush(i);
    } else if (_isCjk(c.runes.first) || _asciiPunct.hasMatch(c) || _punct.hasMatch(c)) {
      flush(i);
      words.add((i, i + 1));
    } else if (start < 0) {
      start = i;
    }
  }
  flush(chars.length);

  final ids = <int>[_clsId];
  final offsets = <(int, int)>[(0, 0)];
  for (final (a, b) in words) {
    final pieces = <(int, int, int)>[];
    var i = a;
    var bad = b - a > 100;
    while (i < b && !bad) {
      var j = b;
      int? id;
      for (; j > i; j--) {
        id = vocab[(i > a ? '##' : '') + chars.sublist(i, j).join()];
        if (id != null) break;
      }
      if (id == null) {
        bad = true;
      } else {
        pieces.add((id, i, j));
        i = j;
      }
    }
    if (bad) {
      ids.add(_unkId);
      offsets.add((a, b));
    } else {
      for (final (id, x, y) in pieces) {
        ids.add(id);
        offsets.add((x, y));
      }
    }
  }
  if (ids.length > maxLen - 1) {
    ids.length = maxLen - 1;
    offsets.length = maxLen - 1;
  }
  ids.add(_sepId);
  offsets.add((0, 0));
  return Encoded(ids, offsets, chars);
}
