import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Shared request-ordering and disposal guard for auto-disposed Riverpod
/// notifiers (`AsyncNotifier` and `Notifier`).
///
/// Tracks a monotonic sequence token so that late or out-of-order async
/// responses — as well as responses arriving after provider disposal — skip
/// state writes and post-await side effects cleanly without throwing
/// `UnmountedRefException`.
mixin AsyncRequestGuard {
  Ref get ref;

  int _requestToken = 0;

  /// The latest sequence token issued for read/refresh operations.
  int get currentRequestToken => _requestToken;

  /// Claims a new monotonic sequence token, invalidating any earlier in-flight
  /// requests.
  int nextRequestToken() => ++_requestToken;

  /// Advances the sequence token to invalidate earlier in-flight requests
  /// during synchronous view resets or cached switches.
  void invalidatePendingRequests() {
    _requestToken++;
  }

  /// Returns `true` only while this notifier is still mounted and [token]
  /// matches the most recently claimed sequence token.
  bool isRequestActive(int token) => ref.mounted && token == _requestToken;
}
