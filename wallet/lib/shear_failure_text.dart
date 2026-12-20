import 'dart:io';

/// What a wallet surface (a pane remark, the Spendable line, the local-node
/// status, a snack bar) shows for a caught failure.
///
/// Raw exception text can name where the wallet connects (a node URL, host,
/// IP or port), what it read (a dest in a query), where it lives (a file or
/// program path) or a peer's raw answer. That text is replaced by one of the
/// fixed reasons below. A reason the wallet wrote itself is shown as written.
const kFailNodeSilent = 'the node did not answer';
const kFailAnswerUnread = 'the answer could not be read';
const kFailFileAccess = 'a wallet file could not be read or written';
const kFailProgramStart = 'the program could not be started';
const kFailProverLoad = 'the prover library could not be loaded';
const kFailPrivateDetail = 'the reason named a private detail';

const _transportMarks = [
  '://',
  'SocketException',
  'HttpException',
  'HandshakeException',
  'TlsException',
  'ClientException',
  'OS Error',
  'uri =',
  'address =',
  'port =',
];

const _otherMarks = [
  'FileSystemException',
  'ProcessException',
  'path =',
  'Command:',
  'node_start:',
  'admit_lib_load',
  '(at character',
  '(at line',
];

final _ipv4 = RegExp(r'\b\d{1,3}(?:\.\d{1,3}){3}\b');
// W9: an IPv6 literal (bracketed, compressed with '::', or the full eight
// groups) and a host or name with a port.
final _ipv6 = RegExp(
    r'\[[0-9A-Fa-f:.]*:[0-9A-Fa-f:.]*\]|\b[0-9A-Fa-f]{1,4}::(?:[0-9A-Fa-f]{1,4}\b)?|\b[0-9A-Fa-f]{1,4}(?::[0-9A-Fa-f]{1,4}){7}\b');
final _hostPort = RegExp(r'\b(?:localhost|[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)+):\d{1,5}\b');
// X16 (CA P3-5): a single-label host with a port (mynode:9100).
// V7 (CA r6 P3-2): a label may carry an underscore (shear_node:9100), the
// common container service form; '_' is a word character, so the label class
// must take it or the token passes.
final _labelPort = RegExp(r'\b[A-Za-z][A-Za-z0-9_-]*:\d{2,5}\b');
// Z9 (CA r5 P3-2): any host-like token: two or more dot-separated labels
// whose last label is a name (a letter first, two or more characters), with
// or without a port. There is no suffix list: an unlisted suffix (mynode.de,
// pool.xyz) is a host too. The wallet's own file names (shewall.bin,
// vote-plan.json) are its own text, not a host.
final _hostName = RegExp(
    r'\b[A-Za-z0-9](?:[A-Za-z0-9_-]*[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9_-]*[A-Za-z0-9])?)*\.([A-Za-z][A-Za-z0-9-]*[A-Za-z0-9])\b');
const _ownFileSuffixes = {'bin', 'json', 'jsonl', 'shewall', 'txt', 'log', 'tmp', 'lock', 'dll', 'dylib', 'dart'};
bool _hostLike(String text) =>
    _hostName.allMatches(text).any((m) => !_ownFileSuffixes.contains(m.group(1)!.toLowerCase()));
final _destLike = RegExp(r'\b(?:ssa1|she1|vort1)[0-9a-z]{12,}');
final _pathLike = RegExp(r'''(?:^|[\s'"(=:,])(?:/[\w.@~+-]+){2,}|\b[A-Za-z]:[\\/][\w.@~+-]''');

bool _transportText(String text) =>
    _transportMarks.any(text.contains) ||
    _ipv4.hasMatch(text) ||
    _ipv6.hasMatch(text) ||
    _hostPort.hasMatch(text) ||
    _labelPort.hasMatch(text) ||
    _hostLike(text);

/// True when [text] names a node, host, IP, port, URL, dest, file or program
/// path, or quotes a peer's raw answer.
bool failureTextLeaks(String text) =>
    _transportText(text) ||
    _otherMarks.any(text.contains) ||
    _destLike.hasMatch(text) ||
    _pathLike.hasMatch(text);

/// The text a wallet surface shows for [e] (an exception or its text).
/// A transport failure shows [transport].
String shownFailure(Object e, {String transport = kFailNodeSilent}) {
  final text = e is String ? e : '$e';
  if (!failureTextLeaks(text)) return text;
  if (e is FileSystemException || text.contains('FileSystemException')) {
    return kFailFileAccess;
  }
  if (e is ProcessException ||
      text.contains('ProcessException') ||
      text.contains('node_start:')) {
    return kFailProgramStart;
  }
  if (text.contains('admit_lib_load')) return kFailProverLoad;
  if (e is FormatException ||
      text.contains('(at character') ||
      text.contains('(at line')) {
    return kFailAnswerUnread;
  }
  // V8: a transport failure (an IO error, a URL, a socket text) is the node
  // not answering. A reason that names a path or a dest is a private detail,
  // whatever else it names: a file name inside a path (blocks.db) is not a
  // host. Only then does a host token read as the node not answering.
  if (e is IOException || _transportMarks.any(text.contains)) return transport;
  if (_destLike.hasMatch(text) || _pathLike.hasMatch(text)) {
    return kFailPrivateDetail;
  }
  if (_transportText(text)) return transport;
  return kFailPrivateDetail;
}
