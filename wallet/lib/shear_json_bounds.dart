import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Network JSON bounds. A body past the cap, or nesting past the cap, is not decoded.
const kJsonMaxDepth = 32;

/// A block's hex view is at most one node IPC frame (crypto/block_budget.js
/// FALLBACK_IPC_FRAME); http_body_cap_test.dart holds this cap at or above it.
const kHttpBodyMax = 16 * 1024 * 1024;

/// Round 46 (PROT P2-1): no body byte for this long ends a read, and the
/// connection with it. A node that stops sending mid-body must not hold the
/// socket and what was read until the app closes.
const kHttpBodyStall = Duration(seconds: 10);

/// A read given no deadline of its own ends after this long, so a node that
/// trickles a byte now and then cannot hold it either.
const kHttpBodyDeadline = Duration(seconds: 120);

/// How long a request waits for its answer to begin (the status line and
/// headers) when the caller gives no shorter wait.
const kHttpAnswerWait = Duration(seconds: 30);

/// Waits for the answer to [req], at most [wait]. Past that the request is
/// aborted (its socket closed) and [TimeoutException] is thrown: a node that
/// takes the request and never answers holds nothing.
Future<HttpClientResponse> closeBounded(HttpClientRequest req, {Duration wait = kHttpAnswerWait}) async {
  try {
    return await req.close().timeout(wait);
  } on TimeoutException {
    req.abort(const SocketException('no answer'));
    rethrow;
  }
}

/// A node body past [HttpBodyTooLarge.max] bytes. The read stopped there.
class HttpBodyTooLarge implements Exception {
  const HttpBodyTooLarge(this.max);
  final int max;
  @override
  String toString() => 'HttpBodyTooLarge: body over $max bytes';
}

/// Ends [res] without reading its body: the subscription is cancelled at once,
/// which closes the connection. Review lane, C-715 (7 Dec 2026): a drain() of
/// an endless error or redirect body never finished and held the call.
Future<void> discardBody(HttpClientResponse res) async {
  try {
    await res.listen(null).cancel();
  } catch (_) {
    // Already read or already closed: nothing is left to discard.
  }
}

/// The body of [res] as UTF-8 text, never more than [max] bytes held.
///
/// Review lane, C-715 (7 Dec 2026): unbounded body read. A node that streams
/// an endless body must not fill a phone's memory, so the cap is applied as
/// the bytes arrive, not after the whole body is in memory. A declared length
/// over [max] is refused before a byte is read; a body that passes [max] is
/// cut there. Both close the connection and throw [HttpBodyTooLarge].
/// Malformed UTF-8 throws [FormatException], as utf8.decodeStream does.
/// [timeout] bounds the whole read, as `.timeout` on utf8.decodeStream did;
/// without one the read ends after [kHttpBodyDeadline]. [stall] ends a read
/// that gets no byte for that long (round 46). Both stop the read and close
/// the connection, then throw [TimeoutException].
Future<String> readBodyCapped(
  HttpClientResponse res, {
  int max = kHttpBodyMax,
  Duration? timeout,
  Duration stall = kHttpBodyStall,
}) async {
  if (res.contentLength > max) {
    await discardBody(res);
    throw HttpBodyTooLarge(max);
  }
  final bytes = BytesBuilder(copy: false);
  final done = Completer<Uint8List>();
  late final StreamSubscription<List<int>> sub;
  Timer? idle;
  void quiet() {
    idle?.cancel();
    idle = Timer(stall, () {
      if (done.isCompleted) return;
      unawaited(sub.cancel());
      bytes.clear();
      done.completeError(TimeoutException('no body byte for $stall', stall));
    });
  }

  sub = res.listen(
    (chunk) {
      if (done.isCompleted) return;
      if (bytes.length + chunk.length > max) {
        unawaited(sub.cancel());
        bytes.clear();
        done.completeError(HttpBodyTooLarge(max));
        return;
      }
      bytes.add(chunk);
      quiet();
    },
    onError: (Object e, StackTrace st) {
      if (!done.isCompleted) done.completeError(e, st);
    },
    onDone: () {
      if (!done.isCompleted) done.complete(bytes.takeBytes());
    },
    cancelOnError: true,
  );
  quiet();
  final Uint8List got;
  try {
    got = await done.future.timeout(timeout ?? kHttpBodyDeadline);
  } on TimeoutException {
    // Stop reading too: a timed-out read must not keep filling memory.
    unawaited(sub.cancel());
    rethrow;
  } finally {
    idle?.cancel();
  }
  return utf8.decode(got);
}

bool jsonNestingOk(String text, {int max = kJsonMaxDepth}) {
  if (text.length > kHttpBodyMax) return false;
  var depth = 0;
  var inStr = false;
  var esc = false;
  for (final c in text.codeUnits) {
    if (inStr) {
      if (esc) {
        esc = false;
        continue;
      }
      if (c == 0x5c) {
        esc = true;
        continue;
      }
      if (c == 0x22) inStr = false;
      continue;
    }
    if (c == 0x22) {
      inStr = true;
      continue;
    }
    if (c == 0x7b || c == 0x5b) {
      depth += 1;
      if (depth > max) return false;
    } else if (c == 0x7d || c == 0x5d) {
      if (depth == 0) return false;
      depth -= 1;
    }
  }
  return true;
}
