import 'dart:io' as io;
import 'dart:typed_data';

import 'bounded_inflate_types.dart';

/// Chunk size fed into `dart:io`'s streaming `ZLibDecoder`.
const int _inflateInputChunkBytes = 16 * 1024;

/// Inflates raw DEFLATE [compressed] bytes via `dart:io`'s chunked decoder,
/// aborting immediately if inflated output exceeds [maxSingleFileBytes] or
/// [remainingTotalBytes].
BoundedInflateResult inflateRawDeflateBounded(
  Uint8List compressed, {
  required int maxSingleFileBytes,
  required int remainingTotalBytes,
  bool retainBytes = true,
}) {
  final outputSink = _BoundedBytesSink(
    maxSingleFileBytes: maxSingleFileBytes,
    remainingTotalBytes: remainingTotalBytes,
    retainBytes: retainBytes,
  );
  final decoder = io.ZLibDecoder(raw: true);
  final inputSink = decoder.startChunkedConversion(outputSink);

  for (var offset = 0;
      offset < compressed.length;
      offset += _inflateInputChunkBytes) {
    final end = offset + _inflateInputChunkBytes < compressed.length
        ? offset + _inflateInputChunkBytes
        : compressed.length;
    inputSink.add(Uint8List.sublistView(compressed, offset, end));
  }
  inputSink.close();

  return BoundedInflateResult(
    bytes: outputSink.takeBytes(),
    inflatedLength: outputSink.inflatedLength,
  );
}

class _BoundedBytesSink implements Sink<List<int>> {
  _BoundedBytesSink({
    required this.maxSingleFileBytes,
    required this.remainingTotalBytes,
    required this.retainBytes,
  }) : _builder = retainBytes ? BytesBuilder(copy: false) : null;

  final int maxSingleFileBytes;
  final int remainingTotalBytes;
  final bool retainBytes;
  final BytesBuilder? _builder;

  int inflatedLength = 0;

  @override
  void add(List<int> chunk) {
    if (chunk.isEmpty) return;
    final nextLength = inflatedLength + chunk.length;
    if (nextLength > maxSingleFileBytes) {
      throw const BoundedInflateLimitExceeded(exceededTotal: false);
    }
    if (nextLength > remainingTotalBytes) {
      throw const BoundedInflateLimitExceeded(exceededTotal: true);
    }
    inflatedLength = nextLength;
    _builder?.add(chunk);
  }

  @override
  void close() {}

  Uint8List takeBytes() => _builder?.takeBytes() ?? Uint8List(0);
}
