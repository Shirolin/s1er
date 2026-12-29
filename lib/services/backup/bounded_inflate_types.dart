import 'dart:typed_data';

/// Result of a bounded raw-DEFLATE decompression.
class BoundedInflateResult {
  const BoundedInflateResult({
    required this.bytes,
    required this.inflatedLength,
  });

  /// Inflated bytes when `retainBytes` is true; empty when `retainBytes` is
  /// false.
  final Uint8List bytes;

  /// Actual number of inflated bytes produced.
  final int inflatedLength;
}

/// Thrown when streaming decompression exceeds single-file or cumulative caps.
class BoundedInflateLimitExceeded implements Exception {
  const BoundedInflateLimitExceeded({required this.exceededTotal});

  /// True if the cumulative archive limit was exceeded; false if the single
  /// file limit was exceeded.
  final bool exceededTotal;
}
