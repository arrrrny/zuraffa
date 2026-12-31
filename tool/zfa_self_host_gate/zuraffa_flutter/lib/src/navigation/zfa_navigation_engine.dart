part of 'zfa_navigation.dart';

ZfaRouteState? _stateFor(String location) {
  final uri = Uri.tryParse(location);
  if (uri == null) {
    return null;
  }
  return ZfaRouteState(
    location: location,
    path: _uriPath(uri),
    matchedLocation: _uriPath(uri),
    queryParameters: uri.queryParameters,
  );
}

/// The route path of [uri]: its path, with a custom-scheme authority
/// folded in.
///
/// `zikzak://product/123` parses `product` as the host, but a custom
/// scheme names the app, not a server: its route is `/product/123`,
/// the shape `zik_zak_v8`'s route table matches. An `http(s)` host is
/// a real server and stays out of the path.
String _uriPath(Uri uri) {
  final host = uri.host;
  if (host.isEmpty || uri.scheme == 'http' || uri.scheme == 'https') {
    return uri.path;
  }
  return '/$host${uri.path}';
}

/// The path segments of [uri], with a custom-scheme authority folded
/// in: the segment-shape counterpart of [_uriPath].
List<String> _uriSegments(Uri uri) {
  final host = uri.host;
  if (host.isEmpty || uri.scheme == 'http' || uri.scheme == 'https') {
    return uri.pathSegments;
  }
  return <String>[host, ...uri.pathSegments];
}

/// Matches and expands a route path pattern such as `/products/:id`.
final class ZfaRoutePattern {
  ZfaRoutePattern(String path)
    : path = path,
      _segments = path
          .split('/')
          .where((segment) => segment.isNotEmpty)
          .toList(growable: false);

  /// The declared pattern, e.g. `/products/:id`.
  final String path;

  final List<String> _segments;

  /// The parameter values [location] matches, or `null` when it does
  /// not match. Matching is exact on the path segments: a registered
  /// destination is one location, never a prefix of a deeper one.
  ///
  /// A custom-scheme authority is folded into the segments
  /// (`zikzak://product/42` matches `/product/:id`); an `http(s)` host
  /// is a server and is not part of the route.
  Map<String, String>? match(String location) {
    final uri = Uri.tryParse(location);
    if (uri == null) {
      return null;
    }
    final actual = _uriSegments(uri);
    if (actual.length != _segments.length) {
      return null;
    }
    final values = <String, String>{};
    for (var index = 0; index < _segments.length; index++) {
      final expected = _segments[index];
      if (expected.startsWith(':')) {
        values[expected.substring(1)] = actual[index];
      } else if (expected != actual[index]) {
        return null;
      }
    }
    return values;
  }

  /// This pattern with every `:name` segment replaced from
  /// [parameters], or `null` when a parameter is missing.
  ///
  /// A missing parameter is a typed failure, never a literal
  /// `:name` segment the view would then consume as an id.
  String? expand(Map<String, String> parameters) {
    final parts = <String>[];
    for (final segment in _segments) {
      if (!segment.startsWith(':')) {
        parts.add(segment);
        continue;
      }
      final value = parameters[segment.substring(1)];
      if (value == null) {
        return null;
      }
      parts.add(Uri.encodeComponent(value));
    }
    return '/${parts.join('/')}';
  }

  /// The entries of [values] named by this pattern.
  ///
  /// A branch reads only the parameters its own pattern declares:
  /// another route's values never leak into its builder.
  Map<String, String> select(Map<String, String> values) {
    final own = <String, String>{};
    for (final segment in _segments) {
      if (!segment.startsWith(':')) {
        continue;
      }
      final name = segment.substring(1);
      final value = values[name];
      if (value != null) {
        own[name] = value;
      }
    }
    return own;
  }
}

/// One named destination [ZfaRouterDelegate] can build.
///
/// A destination carries either a [builder] (a plain route) or
/// [tabs] (a tab shell). [redirect] is the generated guard/deep-link
/// check: it returns a location to redirect to, or `null` to stay.
final class ZfaDestination {
  const ZfaDestination({
    required this.name,
    required this.path,
    this.builder,
    this.redirect,
    this.tabs = const <ZfaTabDestination>[],
    this.tabShellBuilder,
  }) : assert(
         builder != null || tabs.length > 0,
         'a destination needs a builder or tabs',
       );

  /// The route name, e.g. `productDetailView`.
  final String name;

  /// The path pattern, e.g. `/products/:id`.
  final String path;

  /// Builds the view for a plain route.
  final Widget Function(ZfaRouteState)? builder;

  /// The guard/deep-link redirect for this route family.
  final Future<String?> Function(ZfaRouteState, ZfaContext)? redirect;

  /// The tab routes a shell hosts.
  final List<ZfaTabDestination> tabs;

  /// Wraps the mounted shell (the app's `<View>TabShell` seam).
  final Widget Function(ZfaTabShellNavigator)? tabShellBuilder;

  /// Whether this destination is a tab shell.
  bool get isTabShell {
    return tabs.isNotEmpty;
  }
}

/// One tab of a [ZfaDestination] that hosts a tab shell.
final class ZfaTabDestination {
  const ZfaTabDestination({
    required this.name,
    required this.path,
    required this.builder,
    this.redirect,
  });

  /// The route name, e.g. `profileView`.
  final String name;

  /// The path pattern, e.g. `/settings/profile`.
  final String path;

  /// Builds the tab's view.
  final Widget Function(ZfaRouteState) builder;

  /// The guard/deep-link redirect for this tab.
  final Future<String?> Function(ZfaRouteState, ZfaContext)? redirect;
}

/// FIFO of route states parked before the application is ready.
///
/// The delegate parks every non-home state while `isReady()` is
/// false and drains the whole FIFO on every readiness notification
/// afterwards, so a cold start onto a nested route is not dropped by
/// a router whose composition is not mounted yet.
final class ZfaDeepLinkBuffer {
  /// Creates a buffer that treats [homePath] as the location to
  /// show while links are parked.
  ZfaDeepLinkBuffer({required this.homePath});

  /// The location shown while a link is parked.
  final String homePath;

  final List<ZfaRouteState> _pending = <ZfaRouteState>[];

  /// The parked states, oldest first.
  List<ZfaRouteState> get pending {
    return List<ZfaRouteState>.unmodifiable(_pending);
  }

  /// Whether a link is waiting.
  bool get hasPending {
    return _pending.isNotEmpty;
  }

  /// Parks [state] (unless it is [homePath]) and answers the
  /// location to show instead.
  String park(ZfaRouteState state) {
    if (state.location != homePath) {
      _pending.add(state);
    }
    return homePath;
  }

  /// Removes and returns the oldest parked state, or `null` when
  /// none is waiting.
  ZfaRouteState? take() {
    if (_pending.isEmpty) {
      return null;
    }
    return _pending.removeAt(0);
  }
}

/// Parses OS route information into the kernel's wire-safe
/// [ZfaRouteState].
final class ZfaRouteInformationParser
    extends RouteInformationParser<ZfaRouteState> {
  /// Creates the parser.
  const ZfaRouteInformationParser();

  @override
  Future<ZfaRouteState> parseRouteInformation(
    RouteInformation routeInformation,
  ) async {
    return _stateFor(routeInformation.uri.toString()) ??
        const ZfaRouteState(location: '/', path: '/', matchedLocation: '/');
  }

  @override
  RouteInformation restoreRouteInformation(ZfaRouteState configuration) {
    return RouteInformation(uri: Uri.tryParse(configuration.location) ?? Uri());
  }
}

/// A [Page] over a plain child widget, so the navigator stays on
/// `package:flutter/widgets.dart` (no `material` / `cupertino` page
/// required).
final class ZfaPage<T> extends Page<T> {
  /// Creates a page showing [child].
  const ZfaPage({super.key, required this.child});

  /// The widget shown.
  final Widget child;

  @override
  Route<T> createRoute(BuildContext context) {
    late final PageRouteBuilder<T> route;
    route = PageRouteBuilder<T>(
      settings: this,
      // Read the CURRENT page off the route: the navigator updates a
      // page route's settings in place when the delegate rebuilds, and
      // a closure over the constructor's child would freeze the first
      // build.
      pageBuilder: (context, animation, secondaryAnimation) =>
          (route.settings as ZfaPage<T>).child,
    );
    return route;
  }
}
