import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shear_wallet/shear_request_guard.dart';

String? _refuse(Object fee, Object maxLevy, {Object? anchor}) {
  final body = <String, Object?>{
    'kind': 'send',
    'fee': fee,
    'maxLevy': maxLevy,
    if (anchor != null) 'anchor': anchor,
  };
  return requestRefusal(
    method: 'POST',
    uri: Uri.parse('http://127.0.0.1:8088/api/wallet/send'),
    host: HostClass.ownLocal,
    identifiers: const [],
    remoteWarningSeen: true,
    body: jsonEncode(body),
  );
}

void main() {
  test('a digit string fee that matches its ceiling is posted', () {
    expect(_refuse('4', '4'), isNull);
    expect(_refuse(4, 4), isNull);
  });

  test('a string fee that is not all digits is refused', () {
    expect(_refuse('4a', '4a'), 'field');
    expect(_refuse('4.0', '4.0'), 'field');
    expect(_refuse('-4', '-4'), 'field');
    expect(_refuse('', ''), 'field');
  });

  test('a string anchor is refused', () {
    expect(_refuse(4, 4, anchor: '8'), 'field');
    expect(_refuse(4, 4, anchor: 8), isNull);
  });
}
