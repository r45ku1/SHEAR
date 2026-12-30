// The two things the wallet's core takes from flutter/foundation, for a build with no screen.
export 'package:meta/meta.dart' show visibleForTesting;

class ChangeNotifier {
  final List<void Function()> _told = [];
  void addListener(void Function() f) => _told.add(f);
  void removeListener(void Function() f) => _told.remove(f);
  void notifyListeners() {
    for (final f in List.of(_told)) {
      f();
    }
  }

  void dispose() => _told.clear();
}
