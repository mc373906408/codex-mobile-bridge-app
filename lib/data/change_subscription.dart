import 'dart:async';
import 'dart:math';

/// Retries the subscription, never substitutes periodic business reads.
class ChangeSubscription {
  ChangeSubscription(this.open, this.changed, {this.failed}) {
    _connect();
  }
  final Stream<dynamic> Function() open;
  final void Function() changed;
  final void Function(Object)? failed;
  StreamSubscription<dynamic>? _stream;
  Timer? _retry;
  bool _closed = false;
  int _failures = 0;
  final _random = Random();

  void _connect() {
    if (_closed) return;
    try {
      _stream = open().listen(
        (_) {
          _failures = 0;
          if (!_closed) changed();
        },
        onError: (Object error) {
          if (!_closed) failed?.call(error);
          if (error is UnsupportedError) {
            unawaited(cancel());
          }
        },
        onDone: _reconnect,
      );
    } catch (error) {
      failed?.call(error);
      if (error is! UnsupportedError) _reconnect();
    }
  }

  void _reconnect() {
    _stream = null;
    if (_closed) return;
    final seconds = (1 << _failures.clamp(0, 5)).clamp(1, 30);
    _failures++;
    _retry = Timer(
      Duration(milliseconds: seconds * 1000 + _random.nextInt(500)),
      _connect,
    );
  }

  Future<void> cancel() async {
    _closed = true;
    _retry?.cancel();
    await _stream?.cancel();
    _stream = null;
  }
}
