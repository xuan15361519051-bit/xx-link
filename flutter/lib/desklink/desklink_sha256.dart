import 'dart:typed_data';

/// Computes the lowercase hexadecimal SHA-256 digest of [bytes].
String deskLinkSha256Hex(List<int> bytes) {
  final sink = DeskLinkSha256Sink();
  sink.add(bytes);
  sink.close();
  return sink.digestHex();
}

/// Returns true iff [value] is a 64-character hexadecimal SHA-256 digest.
bool deskLinkIsValidSha256Hex(String value) {
  final trimmed = value.trim();
  if (trimmed.length != 64) return false;
  for (var i = 0; i < trimmed.length; i++) {
    final c = trimmed.codeUnitAt(i);
    final isDigit = c >= 0x30 && c <= 0x39;
    final isUpper = c >= 0x41 && c <= 0x46;
    final isLower = c >= 0x61 && c <= 0x66;
    if (!isDigit && !isUpper && !isLower) return false;
  }
  return true;
}

/// Compares two hexadecimal digest strings in constant time (case-insensitive).
bool deskLinkConstantTimeHexEquals(String a, String b) {
  final normA = a.trim().toLowerCase();
  final normB = b.trim().toLowerCase();
  if (normA.isEmpty || normA.length != normB.length) return false;
  var diff = 0;
  for (var i = 0; i < normA.length; i++) {
    diff |= normA.codeUnitAt(i) ^ normB.codeUnitAt(i);
  }
  return diff == 0;
}

/// Streaming pure-Dart RFC 6234 SHA-256 digest sink.
class DeskLinkSha256Sink implements Sink<List<int>> {
  static final Uint32List _initialState = _deriveInitialHashWords();
  static final Uint32List _roundConstants = _deriveRoundConstants();

  static const int _mask32 = 0xFFFFFFFF;
  static const List<int> _primes = <int>[
    2, 3, 5, 7, 11, 13, 17, 19, 23, 29, 31, 37, 41, 43, 47, 53,
    59, 61, 67, 71, 73, 79, 83, 89, 97, 101, 103, 107, 109, 113, 127, 131,
    137, 139, 149, 151, 157, 163, 167, 173, 179, 181, 191, 193, 197, 199, 211, 223,
    227, 229, 233, 239, 241, 251, 257, 263, 269, 271, 277, 281, 283, 293, 307, 311,
  ];

  static Uint32List _deriveInitialHashWords() {
    final words = Uint32List(8);
    for (var i = 0; i < 8; i++) {
      words[i] = _fracQ32Root(_primes[i], degree: 2);
    }
    return words;
  }

  static Uint32List _deriveRoundConstants() {
    final words = Uint32List(_primes.length);
    for (var i = 0; i < _primes.length; i++) {
      words[i] = _fracQ32Root(_primes[i], degree: 3);
    }
    return words;
  }

  static int _fracQ32Root(int prime, {required int degree}) {
    final scaled = BigInt.from(prime) << (32 * degree);
    var x = BigInt.one << 36;
    final degBig = BigInt.from(degree);
    final degMinusOne = degBig - BigInt.one;
    while (true) {
      final denom = x.pow(degree - 1);
      final next = ((x * degMinusOne) + (scaled ~/ denom)) ~/ degBig;
      if (next >= x) {
        while (x.pow(degree) > scaled) {
          x -= BigInt.one;
        }
        return (x & BigInt.from(_mask32)).toInt();
      }
      x = next;
    }
  }

  final Uint32List _state = Uint32List.fromList(_initialState);
  final Uint8List _pending = Uint8List(64);
  final Uint32List _schedule = Uint32List(64);

  int _pendingLength = 0;
  int _totalBytes = 0;
  bool _closed = false;
  Uint8List? _digestBytes;
  String? _digestHex;

  @override
  void add(List<int> data) {
    if (_closed) {
      throw StateError('DeskLinkSha256Sink is already closed.');
    }
    if (data.isEmpty) return;

    var offset = 0;
    final length = data.length;
    _totalBytes += length;

    if (_pendingLength > 0) {
      final needed = 64 - _pendingLength;
      final take = length < needed ? length : needed;
      for (var i = 0; i < take; i++) {
        _pending[_pendingLength + i] = data[i] & 0xFF;
      }
      _pendingLength += take;
      offset += take;
      if (_pendingLength == 64) {
        _compressBlock(_pending, 0);
        _pendingLength = 0;
      }
    }

    while (offset + 64 <= length) {
      _compressBlock(data, offset);
      offset += 64;
    }

    while (offset < length) {
      _pending[_pendingLength++] = data[offset++] & 0xFF;
    }
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;

    final highBits = (_totalBytes >> 29) & _mask32;
    final lowBits = ((_totalBytes & 0x1FFFFFFF) << 3) & _mask32;

    _pending[_pendingLength++] = 0x80;
    if (_pendingLength > 56) {
      while (_pendingLength < 64) {
        _pending[_pendingLength++] = 0;
      }
      _compressBlock(_pending, 0);
      _pendingLength = 0;
    }
    while (_pendingLength < 56) {
      _pending[_pendingLength++] = 0;
    }

    _writeUint32Be(_pending, 56, highBits);
    _writeUint32Be(_pending, 60, lowBits);
    _compressBlock(_pending, 0);

    final out = Uint8List(32);
    for (var i = 0; i < 8; i++) {
      _writeUint32Be(out, i * 4, _state[i]);
    }
    _digestBytes = out;

    final hex = StringBuffer();
    for (final byte in out) {
      hex.write(byte.toRadixString(16).padLeft(2, '0'));
    }
    _digestHex = hex.toString();
  }

  /// Returns the 32-byte SHA-256 digest, closing the sink if still open.
  Uint8List digestBytes() {
    if (!_closed) {
      close();
    }
    return Uint8List.fromList(_digestBytes!);
  }

  /// Returns the 64-char lowercase hexadecimal SHA-256 digest, closing if open.
  String digestHex() {
    if (!_closed) {
      close();
    }
    return _digestHex!;
  }

  static int _rotr(int value, int shift) =>
      ((value & _mask32) >> shift) | ((value << (32 - shift)) & _mask32);

  static void _writeUint32Be(Uint8List target, int offset, int word) {
    target[offset] = (word >> 24) & 0xFF;
    target[offset + 1] = (word >> 16) & 0xFF;
    target[offset + 2] = (word >> 8) & 0xFF;
    target[offset + 3] = word & 0xFF;
  }

  void _compressBlock(List<int> block, int offset) {
    final w = _schedule;
    for (var i = 0; i < 16; i++) {
      final base = offset + (i << 2);
      w[i] = ((block[base] & 0xFF) << 24) |
          ((block[base + 1] & 0xFF) << 16) |
          ((block[base + 2] & 0xFF) << 8) |
          (block[base + 3] & 0xFF);
    }
    for (var i = 16; i < 64; i++) {
      final s0 = _rotr(w[i - 15], 7) ^ _rotr(w[i - 15], 18) ^ (w[i - 15] >> 3);
      final s1 = _rotr(w[i - 2], 17) ^ _rotr(w[i - 2], 19) ^ (w[i - 2] >> 10);
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & _mask32;
    }

    var a = _state[0];
    var b = _state[1];
    var c = _state[2];
    var d = _state[3];
    var e = _state[4];
    var f = _state[5];
    var g = _state[6];
    var h = _state[7];

    for (var i = 0; i < 64; i++) {
      final sum1 = _rotr(e, 6) ^ _rotr(e, 11) ^ _rotr(e, 25);
      final ch = (e & f) ^ ((~e & _mask32) & g);
      final t1 = (h + sum1 + ch + _roundConstants[i] + w[i]) & _mask32;
      final sum0 = _rotr(a, 2) ^ _rotr(a, 13) ^ _rotr(a, 22);
      final maj = (a & b) ^ (a & c) ^ (b & c);
      final t2 = (sum0 + maj) & _mask32;

      h = g;
      g = f;
      f = e;
      e = (d + t1) & _mask32;
      d = c;
      c = b;
      b = a;
      a = (t1 + t2) & _mask32;
    }

    _state[0] = (_state[0] + a) & _mask32;
    _state[1] = (_state[1] + b) & _mask32;
    _state[2] = (_state[2] + c) & _mask32;
    _state[3] = (_state[3] + d) & _mask32;
    _state[4] = (_state[4] + e) & _mask32;
    _state[5] = (_state[5] + f) & _mask32;
    _state[6] = (_state[6] + g) & _mask32;
    _state[7] = (_state[7] + h) & _mask32;
  }
}
