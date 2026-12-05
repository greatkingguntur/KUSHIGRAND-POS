import 'package:flutter/foundation.dart';

/// In-process notification that the local Master menu catalogue was reloaded
/// after an edit/import. Billing screens subscribe without being recreated,
/// preserving any unsaved cart while keeping their item list current.
class _MenuCatalogueRefreshNotifier extends ChangeNotifier {
  void notifyChanged() => notifyListeners();
}

class MenuCatalogueRefreshSignal {
  MenuCatalogueRefreshSignal._();

  static final _MenuCatalogueRefreshNotifier instance =
      _MenuCatalogueRefreshNotifier();

  static void notifyChanged() => instance.notifyChanged();
}
