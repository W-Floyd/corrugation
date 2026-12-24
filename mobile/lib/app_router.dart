import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'place.dart';

/// Tracks which [Query] is showing. In a browser its URL and history follow along; elsewhere the
/// history is kept here.
class AppRouter extends RouterDelegate<Query> with ChangeNotifier {
  AppRouter({required this.pageBuilder});

  final Page<void> Function() pageBuilder;
  final navigatorKey = GlobalKey<NavigatorState>();
  final _history = <Query>[const {}];

  Query get query => _history.last;

  bool get canGoBack => _history.length > 1;

  void open(Query query) {
    if (mapEquals(query, this.query)) return;
    _history.add(query);
    notifyListeners();
  }

  /// Changes what is showing without a step for Back to return to.
  void replace(Query query) {
    if (mapEquals(query, this.query)) return;
    _history.last = query;
    final context = navigatorKey.currentContext;
    context == null
        ? notifyListeners()
        : Router.neglect(context, notifyListeners);
  }

  void back() {
    if (!canGoBack) return;
    _history.removeLast();
    notifyListeners();
  }

  void reset() {
    _history
      ..clear()
      ..add(const {});
    notifyListeners();
  }

  /// Rebuilds the page.
  void refresh() => notifyListeners();

  @override
  Query get currentConfiguration => query;

  @override
  Future<void> setNewRoutePath(Query configuration) {
    final navigator = navigatorKey.currentState;
    if (navigator != null && navigator.canPop()) {
      // The browser's Back closes what is on top, such as a form, and the URL returns to what is
      // under it.
      navigator.maybePop();
      notifyListeners();
      return SynchronousFuture(null);
    }
    // The browser moved, and has its own history.
    _history
      ..clear()
      ..add(configuration);
    notifyListeners();
    return SynchronousFuture(null);
  }

  @override
  Future<bool> popRoute() =>
      navigatorKey.currentState?.maybePop() ?? SynchronousFuture(false);

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {const SingleActivator(LogicalKeyboardKey.escape): _close},
    child: Navigator(
      key: navigatorKey,
      pages: [pageBuilder()],
      onDidRemovePage: (_) {},
    ),
  );

  /// Closes what is on top of the page, if anything.
  void _close() {
    final navigator = navigatorKey.currentState;
    if (navigator != null && navigator.canPop()) navigator.maybePop();
  }
}

class QueryParser extends RouteInformationParser<Query> {
  const QueryParser();

  @override
  Future<Query> parseRouteInformation(RouteInformation routeInformation) {
    try {
      return SynchronousFuture({...routeInformation.uri.queryParameters});
    } catch (_) {
      // Malformed percent-encoding throws more than one type.
      return SynchronousFuture(const {});
    }
  }

  @override
  RouteInformation restoreRouteInformation(Query configuration) =>
      RouteInformation(
        uri: Uri(
          path: '/',
          queryParameters: configuration.isEmpty ? null : configuration,
        ),
      );
}
