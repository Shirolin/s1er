import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'bounded_inflate_types.dart';

/// Pure-Dart fallback for Web builds where `dart:io` is unavailable.
///
/// Inflates raw DEFLATE [compressed] bytes into a bounded [OutputMemoryStream]
/// that aborts immediately if inflated output exceeds [maxSingleFileBytes] or
/// [remainingTotalBytes].
BoundedInflateResult inflateRawDeflateBounded(
  Uint8List compressed, {
  required int maxSingleFileBytes,
  required int remainingTotalBytes,
  bool retainBytes = true,
}) {
  final output = _BoundedOutputMemoryStream(
    maxSingleFileBytes: maxSingleFileBytes,
    remainingTotalBytes: remainingTotalBytes,
  );
  Inflate(compressed, output: output);
  final inflatedLength = output.length;
  final bytes =
      retainBytes ? Uint8List.fromList(output.getBytes()) : Uint8List(0);
  output.clear();
  return BoundedInflateResult(
    bytes: bytes,
    inflatedLength: inflatedLength,
  );
}

class _BoundedOutputMemoryStream extends OutputMemoryStream {
  _BoundedOutputMemoryStream({
    required this.maxSingleFileBytes,
    required this.remainingTotalBytes,
  });

  final int maxSingleFileBytes;
  final int remainingTotalBytes;

  void _checkAdd(int count) {
    if (count <= 0) return;
    final nextLength = length + count;
    if (nextLength > maxSingleFileBytes) {
      throw const BoundedInflateLimitExceeded(exceededTotal: false);
    }
    if (nextLength > remainingTotalBytes) {
      throw const BoundedInflateLimitExceeded(exceededTotal: true);
    }
  }

  @override
  void writeByte(int value) {
    _checkAdd(1);
    super.writeByte(value);
  }

  @override
  void writeBytes(List<int> bytes, {int? length}) {
    final count = length ?? bytes.length;
    _checkAdd(count);
    super.writeBytes(bytes, length: count);
  }

  @override
  void writeStream(InputStream stream) {
    _checkAdd(stream.length);
    super.writeStream(stream);
  }
}
