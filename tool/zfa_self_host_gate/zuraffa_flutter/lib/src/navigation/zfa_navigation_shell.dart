part of 'zfa_navigation.dart';

/// Keeps one [Navigator] alive per tab, so each tab keeps its own
/// back stack and scroll state across switches.
final class ZfaTabShellNavigator extends StatelessWidget {
  const ZfaTabShellNavigator({
    super.key,
    required this.tabs,
    required this.currentIndex,
    required this.state,
    this.branchStates = const <ZfaRouteState>[],
    required this.navigatorKeys,
    this.onTabSelected,
    this.observers = const <NavigatorObserver>[],
  });

  /// The tab destinations.
  final List<ZfaTabDestination> tabs;

  /// The tab shown now.
  final int currentIndex;

  /// The route state every tab builds from.
  final ZfaRouteState state;

  /// The resolved state of each tab branch, in [tabs] order: a
  /// branch builds from its own match, never from the shell's
  /// current location.
  ///
  /// Defaults to empty: a caller with no resolved branches
  /// builds every tab from [state].
  final List<ZfaRouteState> branchStates;

  /// One stable navigator key per tab name.
  final Map<String, GlobalKey<NavigatorState>> navigatorKeys;

  /// Called when a tab is selected.
  final ValueChanged<int>? onTabSelected;

  /// Observers every tab navigator receives.
  final List<NavigatorObserver> observers;

  /// Selects [index] through the owning delegate.
  void select(int index) {
    onTabSelected?.call(index);
  }

  @override
  Widget build(BuildContext context) {
    final index = tabs.isEmpty ? 0 : currentIndex.clamp(0, tabs.length - 1);
    return IndexedStack(
      index: index,
      children: <Widget>[
        for (var branch = 0; branch < tabs.length; branch++)
          Navigator(
            key: navigatorKeys[tabs[branch].name],
            observers: observers,
            pages: <Page<Object?>>[
              ZfaPage<void>(
                key: ValueKey<String>(tabs[branch].name),
                child: Builder(
                  builder: (context) => tabs[branch].builder(
                    branch < branchStates.length ? branchStates[branch] : state,
                  ),
                ),
              ),
            ],
            onDidRemovePage: (page) {},
          ),
      ],
    );
  }
}

/// A [RouteInformationProvider] over one initial location.
///
/// The engine owns the provider (a `RouterConfig` asserts the
/// provider and the parser are present together), and an OS intent
/// pushes a location in through [setRouteInformation].
///
/// [routerReportsNewRouteInformation] is how the router echoes its own
/// current configuration back. Echoing the same route with no delegate
/// change used to notify on every re-report, which made the router
/// reprocess and re-report forever and never idle the frame queue
/// (issue #1969: `pumpAndSettle` timed out). Sustained repeats of the
/// same route with no intervening delegate notify are applied silently,
/// while the first few bootstrap reports and every report after a
/// delegate change still notify, so real navigation and tab shells are
/// unaffected.
final class ZfaRouteInformationProvider extends RouteInformationProvider {
  /// Creates the provider, booting on [initialLocation].
  ZfaRouteInformationProvider({
    required String initialLocation,
    int Function()? epochSource,
  }) : _current = RouteInformation(uri: Uri.tryParse(initialLocation) ?? Uri()),
       _notifier = ValueNotifier<int>(0) {
    _epochSource = epochSource;
  }

  RouteInformation _current;

  final ValueNotifier<int> _notifier;

  int Function()? _epochSource;

  int? _lastEpoch;

  RouteInformation? _lastReported;

  int _sameRun = 0;

  @override
  RouteInformation get value {
    return _current;
  }

  @override
  void addListener(VoidCallback listener) {
    _notifier.addListener(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    _notifier.removeListener(listener);
  }

  /// Pushes an OS location into the router.
  void setRouteInformation(RouteInformation routeInformation) {
    _current = routeInformation;
    _notifier.value++;
    _lastReported = routeInformation;
    _lastEpoch = _epochSource?.call();
    _sameRun = 0;
  }

  @override
  void routerReportsNewRouteInformation(
    RouteInformation routeInformation, {
    RouteInformationReportingType type = RouteInformationReportingType.navigate,
  }) {
    final last = _lastReported;
    final epochSource = _epochSource;
    final redundant =
        last != null &&
        last.uri == routeInformation.uri &&
        last.uri.query == routeInformation.uri.query &&
        last.state == routeInformation.state &&
        epochSource != null &&
        epochSource() == _lastEpoch;
    if (redundant) {
      _sameRun++;
      if (_sameRun > 3) {
        // Sustained re-report of the same route with no delegate change: the #1969 loop.
        // Apply the value silently (no notify/reprocess) to break the
        // never-idle frame queue; real navigation and tab shells notify
        // on their bootstrap and post-commit reports.
        _current = routeInformation;
        return;
      }
    } else {
      _sameRun = 1;
    }
    _current = routeInformation;
    _notifier.value++;
    _lastReported = routeInformation;
    _lastEpoch = _epochSource?.call();
  }

  /// Releases the wrapped value notifier.
  void dispose() {
    _notifier.dispose();
  }
}

/// The three pieces a [RouterConfig] needs plus the kernel navigation
/// port.
final class ZfaAppRouter {
  /// Creates the router bundle.
  ZfaAppRouter({
    required this.routerDelegate,
    required this.routeInformationParser,
    required this.navigationPort,
  }) : routerConfig = RouterConfig<ZfaRouteState>(
         routeInformationProvider: ZfaRouteInformationProvider(
           initialLocation: routerDelegate.currentState.location,
           epochSource: () => routerDelegate.reportEpoch,
         ),
         routeInformationParser: routeInformationParser,
         routerDelegate: routerDelegate,
       );

  /// The delegate rendering the page stack.
  final ZfaRouterDelegate routerDelegate;

  /// The OS route-information parser.
  final ZfaRouteInformationParser routeInformationParser;

  /// The kernel port over [routerDelegate].
  final ZfaNavigationPort navigationPort;

  /// The bundle in the shape `MaterialApp.router` consumes.
  final RouterConfig<ZfaRouteState> routerConfig;

  /// Releases the route-information provider this bundle owns.
  ///
  /// The delegate is the caller's: it is passed in, so the caller
  /// disposes it.
  void dispose() {
    final provider = routerConfig.routeInformationProvider;
    if (provider is ZfaRouteInformationProvider) {
      provider.dispose();
    }
  }
}
