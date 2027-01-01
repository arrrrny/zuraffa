part of 'zfa_navigation.dart';

/// The Navigator 2.0 router delegate: the page stack, the guard
/// redirects and the kernel's [ZfaNavigationPort] over them.
///
/// One [Navigator] renders the stack; every tab shell hosts one
/// nested [Navigator] per tab behind an [IndexedStack], so each tab
/// keeps its own back stack and scroll state.
final class ZfaRouterDelegate extends RouterDelegate<ZfaRouteState>
    with ChangeNotifier, PopNavigatorRouterDelegateMixin<ZfaRouteState>
    implements ZfaNavigationPort {
  /// Creates the delegate.
  ZfaRouterDelegate({
    required this.context,
    required List<ZfaDestination> destinations,
    this.homePath = '/',
    this.initialLocation,
    this.isReady,
    this.refreshListenable,
    this.notFoundPath,
    GlobalKey<NavigatorState>? navigatorKey,
    this.observers = const <NavigatorObserver>[],
  }) : _destinations = List<ZfaDestination>.unmodifiable(destinations),
       _destinationPatterns = <ZfaDestination, ZfaRoutePattern>{
         for (final destination in destinations)
           destination: ZfaRoutePattern(destination.path),
       },
       _tabPatterns = <ZfaTabDestination, ZfaRoutePattern>{
         for (final destination in destinations)
           for (final tab in destination.tabs) tab: ZfaRoutePattern(tab.path),
       },
       _navigatorKey = navigatorKey ?? GlobalKey<NavigatorState>(),
       _deepLinks = ZfaDeepLinkBuffer(homePath: homePath) {
    final initial = _resolve(initialLocation ?? homePath);
    _stack.add(_StackEntry(_nextStackId++, initial.state));
    _currentTab = initial.tabIndex ?? 0;
    refreshListenable?.addListener(_replayDeepLinks);
  }

  /// The caller's context every port call is checked against.
  final ZfaContext context;

  final List<ZfaDestination> _destinations;

  final Map<ZfaDestination, ZfaRoutePattern> _destinationPatterns;

  final Map<ZfaTabDestination, ZfaRoutePattern> _tabPatterns;

  /// The location treated as home (the parked deep links'
  /// placeholder).
  final String homePath;

  /// The location the router boots on, when the app overrides home.
  final String? initialLocation;

  /// Whether the app's composition is mounted; while false, deep
  /// links park.
  final bool Function()? isReady;

  /// Fires when readiness (or any parked-link trigger) flips.
  final Listenable? refreshListenable;

  /// The fallback path for an unmatched location.
  final String? notFoundPath;

  /// Observers every nested navigator receives.
  final List<NavigatorObserver> observers;

  final GlobalKey<NavigatorState> _navigatorKey;

  final ZfaDeepLinkBuffer _deepLinks;

  bool _replaying = false;

  final List<_StackEntry> _stack = <_StackEntry>[];

  int _nextStackId = 0;

  final StreamController<ZfaRouteState> _states =
      StreamController<ZfaRouteState>.broadcast();

  final Map<String, GlobalKey<NavigatorState>> _tabKeys =
      <String, GlobalKey<NavigatorState>>{};

  int _currentTab = 0;

  int _selectionSerial = 0;

  /// The monotonic navigation counter: an async redirect that
  /// finishes after a newer navigation or disposal must not mutate
  /// the stack.
  int _navigationGeneration = 0;

  /// The redirect hop ceiling: a chain longer than this is a
  /// routing configuration error, reported instead of followed
  /// forever.
  static const int _maxRedirectHops = 8;

  bool _disposed = false;

  /// Bumped on every notify, so [ZfaRouteInformationProvider] can
  /// tell a fresh state transition from a redundant re-report of the
  /// same route (issue #1969).
  int _reportEpoch = 0;

  @override
  GlobalKey<NavigatorState>? get navigatorKey {
    return _navigatorKey;
  }

  @override
  ZfaRouteState get currentConfiguration {
    return currentState;
  }

  /// Bumped on every notify so the route-information provider can
  /// tell a transition from a redundant re-report (issue #1969).
  int get reportEpoch {
    return _reportEpoch;
  }

  @override
  ZfaRouteState get currentState {
    return _stack.last.state;
  }

  @override
  Stream<ZfaRouteState> get stateStream {
    return _states.stream;
  }

  /// A single-window host answers the one state it is on.
  @override
  List<ZfaRouteState> get windowStates {
    return List<ZfaRouteState>.unmodifiable(<ZfaRouteState>[currentState]);
  }

  /// The tab index the current shell shows.
  int get currentTab {
    return _currentTab;
  }

  /// The key of [tab]'s nested navigator, stable across shell
  /// rebuilds.
  GlobalKey<NavigatorState> tabNavigatorKey(String tab) {
    return _tabKeys.putIfAbsent(tab, () => GlobalKey<NavigatorState>());
  }

  @override
  Future<void> setNewRoutePath(ZfaRouteState configuration) async {
    if (_disposed) {
      return;
    }
    final generation = ++_navigationGeneration;
    final ready = isReady;
    if (ready != null && !ready()) {
      _commit(_resolve(_deepLinks.park(configuration)).state);
      return;
    }
    try {
      final redirected = await _redirect(configuration, context);
      if (_disposed || generation != _navigationGeneration) {
        return;
      }
      redirected.fold(
        (state) => _commit(
          state.copyWith(
            ingress: configuration.ingress,
            sourceUri: configuration.sourceUri,
          ),
        ),
        (failure) {
          if (!_states.isClosed) {
            _states.addError(failure);
          }
        },
      );
    } on ZfaContextAbortedException catch (aborted) {
      if (!_states.isClosed) {
        _states.addError(aborted.failure);
      }
    }
  }

  Future<void> _replayDeepLinks() async {
    if (_disposed) {
      return;
    }
    if (_replaying) {
      return;
    }
    _replaying = true;
    try {
      while (!_disposed) {
        final ready = isReady;
        if (ready != null && !ready()) {
          return;
        }
        final next = _deepLinks.take();
        if (next == null) {
          return;
        }
        await setNewRoutePath(next);
      }
    } finally {
      _replaying = false;
    }
  }

  @override
  Future<Result<void, AppFailure>> goNamed(
    String name, {
    Map<String, String> pathParameters = const <String, String>{},
    Map<String, String> queryParameters = const <String, String>{},
    required ZfaContext context,
  }) {
    return _navigate(
      context,
      name,
      pathParameters,
      queryParameters,
      _NavigationMode.go,
    );
  }

  @override
  Future<Result<void, AppFailure>> pushNamed(
    String name, {
    Map<String, String> pathParameters = const <String, String>{},
    Map<String, String> queryParameters = const <String, String>{},
    required ZfaContext context,
  }) {
    return _navigate(
      context,
      name,
      pathParameters,
      queryParameters,
      _NavigationMode.push,
    );
  }

  @override
  Future<Result<void, AppFailure>> replaceNamed(
    String name, {
    Map<String, String> pathParameters = const <String, String>{},
    Map<String, String> queryParameters = const <String, String>{},
    required ZfaContext context,
  }) {
    return _navigate(
      context,
      name,
      pathParameters,
      queryParameters,
      _NavigationMode.replace,
    );
  }

  @override
  Future<Result<void, AppFailure>> pop(ZfaContext context) async {
    if (_disposed) {
      return _disposedFailure();
    }
    try {
      context.throwIfCancelled();
      final tab = _activeTabNavigator();
      if (tab != null && tab.canPop()) {
        _navigationGeneration++;
        tab.pop();
        return Result<void, AppFailure>.ok(null);
      }
      if (_stack.length > 1) {
        _navigationGeneration++;
        _stack.removeLast();
        _currentTab = _tabIndexFor(currentState) ?? _currentTab;
        _notify();
        return Result<void, AppFailure>.ok(null);
      }
      return Result<void, AppFailure>.err(
        NotFoundFailure(message: 'the navigation stack is at its root'),
      );
    } on ZfaContextAbortedException catch (aborted) {
      return Result<void, AppFailure>.err(aborted.failure);
    } on Object catch (error, stackTrace) {
      return Result<void, AppFailure>.err(AppFailure.from(error, stackTrace));
    }
  }

  @override
  Future<Result<void, AppFailure>> goNamedScoped(
    String name, {
    String windowId = 'main',
    String? tabId,
    String? profileId,
    Map<String, String> pathParameters = const <String, String>{},
    Map<String, String> queryParameters = const <String, String>{},
    required ZfaContext context,
  }) {
    return goNamed(
      name,
      pathParameters: pathParameters,
      queryParameters: queryParameters,
      context: context,
    );
  }

  @override
  Future<Result<void, AppFailure>> openDeepLink(
    Uri uri, {
    required ZfaContext context,
  }) async {
    if (_disposed) {
      return _disposedFailure();
    }
    try {
      context.throwIfCancelled();
      final generation = ++_navigationGeneration;
      final location = uri.toString();
      if (_match(location) == null && notFoundPath == null) {
        return Result<void, AppFailure>.err(
          NotFoundFailure(
            message: 'no destination matches the deep link: $location',
          ),
        );
      }
      final ready = isReady;
      if (ready != null && !ready()) {
        final parked = _resolve(location).state
            .copyWith(ingress: ZfaRouteIngress.deepLink, sourceUri: location);
        _commit(_resolve(_deepLinks.park(parked)).state);
        return Result<void, AppFailure>.ok(null);
      }
      final redirected = await _redirect(_resolve(location).state, context);
      if (_disposed) {
        return _disposedFailure();
      }
      if (generation != _navigationGeneration) {
        return Result<void, AppFailure>.err(
          AppFailure.cancelled(message: 'navigation was superseded'),
        );
      }
      final redirectedState = redirected.valueOrNull;
      if (redirectedState == null) {
        return Result<void, AppFailure>.err(
          redirected.errorOrNull ??
              AppFailure.unexpected(
                message: 'the redirect produced no route state',
              ),
        );
      }
      _commit(
        redirectedState.copyWith(
          ingress: ZfaRouteIngress.deepLink,
          sourceUri: location,
        ),
      );
      return Result<void, AppFailure>.ok(null);
    } on ZfaContextAbortedException catch (aborted) {
      return Result<void, AppFailure>.err(aborted.failure);
    } on Object catch (error, stackTrace) {
      return Result<void, AppFailure>.err(AppFailure.from(error, stackTrace));
    }
  }

  Result<void, AppFailure> _disposedFailure() {
    return Result<void, AppFailure>.err(
      AppFailure.unexpected(message: 'the navigation port is disposed'),
    );
  }

  ZfaDestination? _shellOf(ZfaRouteState state) {
    for (final destination in _destinations) {
      if (!destination.isTabShell) {
        continue;
      }
      if (_destinationPatterns[destination]!.match(state.location) != null) {
        return destination;
      }
      for (final tab in destination.tabs) {
        if (_tabPatterns[tab]!.match(state.location) != null) {
          return destination;
        }
      }
    }
    return null;
  }

  ZfaDestination? _destinationFor(ZfaRouteState state) {
    for (final destination in _destinations) {
      if (_destinationPatterns[destination]!.match(state.location) != null) {
        return destination;
      }
      for (final tab in destination.tabs) {
        if (_tabPatterns[tab]!.match(state.location) != null) {
          return destination;
        }
      }
    }
    return null;
  }

  NavigatorState? _activeTabNavigator() {
    final destination = _destinationFor(currentState);
    if (destination == null || !destination.isTabShell) {
      return null;
    }
    final index = _currentTab.clamp(0, destination.tabs.length - 1);
    return _tabKeys[destination.tabs[index].name]?.currentState;
  }

  _ResolvedMatch _resolve(String location) {
    final match = _match(location);
    if (match != null) {
      return match;
    }
    final state = _stateFor(location);
    if (state == null) {
      return _ResolvedMatch(
        ZfaRouteState(location: location, path: '', matchedLocation: ''),
        null,
        null,
      );
    }
    return _ResolvedMatch(
      state.copyWith(
        path: _uriPath(Uri.parse(location)),
        matchedLocation: _uriPath(Uri.parse(location)),
      ),
      null,
      null,
    );
  }

  _ResolvedMatch? _match(String location) {
    for (final destination in _destinations) {
      final values = _destinationPatterns[destination]!.match(location);
      if (values != null) {
        return _ResolvedMatch(
          _withMatch(location, destination.path, values),
          destination.redirect,
          null,
        );
      }
      for (var index = 0; index < destination.tabs.length; index++) {
        final tab = destination.tabs[index];
        final tabValues = _tabPatterns[tab]!.match(location);
        if (tabValues != null) {
          return _ResolvedMatch(
            _withMatch(location, tab.path, tabValues),
            tab.redirect ?? destination.redirect,
            index,
          );
        }
      }
    }
    return null;
  }

  void _commit(ZfaRouteState state) {
    // A commit that changes nothing would still replace the entry
    // and notify, invalidating every pending guard await.
    if (state == _stack.last.state) {
      return;
    }
    _currentTab = _tabIndexFor(state) ?? _currentTab;
    _stack[_stack.length - 1] = _StackEntry(_stack.last.id, state);
    _notify();
  }

  void _selectTab(int index) {
    if (_disposed) {
      return;
    }
    // A later tap supersedes an earlier pending guard.
    final serial = ++_selectionSerial;
    final destination = _destinationFor(currentState);
    if (destination == null || !destination.isTabShell) {
      return;
    }
    final clamped = index.clamp(0, destination.tabs.length - 1);
    if (clamped == _currentTab) {
      return;
    }
    unawaited(_selectTabGuarded(destination, clamped, serial));
  }

  void _notify() {
    if (_disposed) {
      return;
    }
    _reportEpoch++;
    notifyListeners();
    if (!_states.isClosed) {
      _states.add(currentState);
    }
  }

  int? _tabIndexFor(ZfaRouteState state) {
    final destination = _destinationFor(state);
    if (destination == null || !destination.isTabShell) {
      return null;
    }
    for (var index = 0; index < destination.tabs.length; index++) {
      if (_tabPatterns[destination.tabs[index]]!.match(state.location) !=
          null) {
        return index;
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    return Navigator(
      key: navigatorKey,
      observers: observers,
      pages: <Page<Object?>>[
        for (var index = 0; index < _stack.length; index++)
          ZfaPage<void>(
            key: ValueKey<String>(_pageKey(_stack[index])),
            child: _buildEntry(_stack[index].state),
          ),
      ],
      onDidRemovePage: (page) {
        if (_stack.length <= 1) {
          return;
        }
        final key = page.key;
        if (key is! ValueKey<String>) {
          return;
        }
        // Remove only the entry the navigator actually removed: a
        // delegate-side pop already shrank the stack, and removing
        // again here would pop a second route.
        for (var index = _stack.length - 1; index >= 0; index--) {
          if (ValueKey<String>(_pageKey(_stack[index])) != key) {
            continue;
          }
          // Supersede an in-flight redirect: the navigator removed this
          // page (system back), so a redirect that resolves later must
          // not commit and undo the removal.
          _navigationGeneration++;
          _stack.removeAt(index);
          _currentTab = _tabIndexFor(currentState) ?? _currentTab;
          _notify();
          return;
        }
      },
    );
  }

  /// A page key unique per stack entry, stable for that
  /// entry's whole life: the entry's id, never its position,
  /// so removing a middle route never renumbers the entries
  /// above it (a renumbered key recreates a live route).
  String _pageKey(_StackEntry entry) {
    return '${entry.id}:${_shellOf(entry.state)?.path ?? entry.state.location}';
  }

  Widget _buildEntry(ZfaRouteState state) {
    final destination = _destinationFor(state);
    if (destination == null) {
      return const SizedBox.shrink();
    }
    if (!destination.isTabShell) {
      return destination.builder?.call(state) ?? const SizedBox.shrink();
    }
    final shell = ZfaTabShellNavigator(
      tabs: destination.tabs,
      currentIndex: _currentTab,
      state: state,
      branchStates: <ZfaRouteState>[
        for (final tab in destination.tabs) _branchState(state, tab),
      ],
      navigatorKeys: <String, GlobalKey<NavigatorState>>{
        for (final tab in destination.tabs) tab.name: tabNavigatorKey(tab.name),
      },
      onTabSelected: _selectTab,
      observers: observers,
    );
    final wrapper = destination.tabShellBuilder;
    return wrapper == null ? shell : wrapper(shell);
  }

  /// Releases the state stream and the refresh listener.
  ///
  /// [ZfaNavigationPort] declares this `Future<void>` (a host awaits
  /// the teardown), which also satisfies the `void`
  /// [ChangeNotifier.dispose] it overrides.
  @override
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    refreshListenable?.removeListener(_replayDeepLinks);
    super.dispose();
    await _states.close();
  }
}
