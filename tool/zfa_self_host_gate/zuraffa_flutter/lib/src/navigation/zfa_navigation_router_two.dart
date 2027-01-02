part of 'zfa_navigation.dart';

extension _ZfaRouterDelegateActions on ZfaRouterDelegate {
  Future<Result<void, AppFailure>> _navigate(
    ZfaContext context,
    String name,
    Map<String, String> pathParameters,
    Map<String, String> queryParameters,
    _NavigationMode mode,
  ) async {
    if (_disposed) {
      return _disposedFailure();
    }
    try {
      context.throwIfCancelled();
      final generation = ++_navigationGeneration;
      final match = _lookup(name);
      if (match == null) {
        return Result<void, AppFailure>.err(
          NotFoundFailure(message: 'unknown route name: $name'),
        );
      }
      final location = match.pattern.expand(pathParameters);
      if (location == null) {
        return Result<void, AppFailure>.err(
          NotFoundFailure(message: 'missing path parameter for route: $name'),
        );
      }
      final query = queryParameters.isEmpty
          ? ''
          : '?${Uri(queryParameters: queryParameters).query}';
      final state = _stateFor('$location$query');
      if (state == null) {
        return Result<void, AppFailure>.err(
          AppFailure.unexpected(message: 'malformed route location: $location'),
        );
      }
      final redirected = await _redirect(state, context);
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
      final shell = _shellOf(redirectedState);
      if (shell != null) {
        _currentTab = _tabIndexFor(redirectedState) ?? match.tabIndex ?? 0;
        final existing = _stack.indexWhere(
          (entry) => _shellOf(entry.state) == shell,
        );
        if (existing >= 0) {
          // A tab shell is a singleton: its per-tab navigators and tab
          // index live on the delegate, so a second live shell instance
          // cannot be stacked. Bring the mounted shell to the front,
          // discarding the routes above it: a tab route has no push
          // semantics over a shell, and the shell cannot stay mounted
          // below a route that navigated into one of its tabs.
          _stack.removeRange(existing + 1, _stack.length);
          _stack[existing] = _StackEntry(_stack[existing].id, redirectedState);
          _notify();
          return Result<void, AppFailure>.ok(null);
        }
      }
      switch (mode) {
        case _NavigationMode.go:
          _stack
            ..clear()
            ..add(_StackEntry(_nextStackId++, redirectedState));
        case _NavigationMode.push:
          _stack.add(_StackEntry(_nextStackId++, redirectedState));
        case _NavigationMode.replace:
          _stack[_stack.length - 1] = _StackEntry(
            _stack.last.id,
            redirectedState,
          );
      }
      _notify();
      return Result<void, AppFailure>.ok(null);
    } on ZfaContextAbortedException catch (aborted) {
      return Result<void, AppFailure>.err(aborted.failure);
    } on Object catch (error, stackTrace) {
      return Result<void, AppFailure>.err(AppFailure.from(error, stackTrace));
    }
  }

  /// Follows every redirect hop from [state], checking each
  /// destination's guard and reporting a cycle or the hop ceiling as
  /// a typed failure. [callContext] is the navigation call's own
  /// context, so its deadline and cancellation reach the guards.
  Future<Result<ZfaRouteState, AppFailure>> _redirect(
    ZfaRouteState state,
    ZfaContext callContext,
  ) async {
    var current = state;
    final visited = <String>{state.location};
    var hops = 0;
    while (true) {
      callContext.throwIfCancelled();
      final match = _match(current.location);
      if (match == null) {
        final fallback = notFoundPath;
        if (fallback == null || current.location == fallback) {
          return Result<ZfaRouteState, AppFailure>.ok(current);
        }
        current = _resolve(fallback).state;
        continue;
      }
      final redirect = match.redirect;
      if (redirect == null) {
        return Result<ZfaRouteState, AppFailure>.ok(match.state);
      }
      final next = await redirect(match.state, callContext);
      callContext.throwIfCancelled();
      if (next == null) {
        return Result<ZfaRouteState, AppFailure>.ok(match.state);
      }
      if (hops >= ZfaRouterDelegate._maxRedirectHops) {
        return Result<ZfaRouteState, AppFailure>.err(
          AppFailure.unexpected(
            message:
                'redirect hop limit of ${ZfaRouterDelegate._maxRedirectHops} exceeded'
                ' at ${current.location}',
          ),
        );
      }
      hops++;
      if (!visited.add(next)) {
        return Result<ZfaRouteState, AppFailure>.err(
          AppFailure.unexpected(message: 'redirect cycle detected at $next'),
        );
      }
      current = _resolve(next).state;
    }
  }

  Future<void> _selectTabGuarded(
    ZfaDestination destination,
    int index,
    int serial,
  ) async {
    final generation = ++_navigationGeneration;
    final tab = destination.tabs[index];
    final location = _tabPatterns[tab]!.expand(currentState.pathParameters);
    if (location == null) {
      // A missing path parameter is never a literal `:name` segment in
      // the location: keep the current valid location instead.
      return;
    }
    final rawQuery = Uri.tryParse(currentState.location)?.query ?? '';
    final query = rawQuery.isEmpty ? '' : '?$rawQuery';
    final previous = _stack.last;
    try {
      final redirected = await _redirect(
        _resolve('$location$query').state,
        context.withoutCancellation(),
      );
      if (_disposed ||
          generation != _navigationGeneration ||
          serial != _selectionSerial ||
          !identical(_stack.last, previous)) {
        return;
      }
      final redirectedState = redirected.valueOrNull;
      if (redirectedState == null) {
        final failure = redirected.errorOrNull;
        if (failure != null && !_states.isClosed) {
          _states.addError(failure);
        }
        return;
      }
      _currentTab = _tabIndexFor(redirectedState) ?? _currentTab;
      final shell = _shellOf(redirectedState);
      if (shell != null) {
        final existing = _stack.indexWhere(
          (entry) => _shellOf(entry.state) == shell,
        );
        if (existing >= 0) {
          _stack.removeRange(existing + 1, _stack.length);
          _stack[existing] = _StackEntry(_stack[existing].id, redirectedState);
          _notify();
          return;
        }
      }
      _stack[_stack.length - 1] = _StackEntry(_stack.last.id, redirectedState);
      _notify();
    } on Object catch (error, stackTrace) {
      if (!_states.isClosed) {
        _states.addError(error, stackTrace);
      }
    }
  }

  ZfaRouteState _withMatch(
    String location,
    String path,
    Map<String, String> values, {
    ZfaRouteState? from,
  }) {
    final uri = Uri.tryParse(location) ?? Uri();
    return ZfaRouteState(
      location: location,
      path: path,
      matchedLocation: _uriPath(uri),
      pathParameters: values,
      queryParameters: uri.queryParameters,
      ingress: from?.ingress ?? ZfaRouteIngress.navigation,
      sourceUri: from?.sourceUri,
    );
  }

  ZfaRouteState _branchState(ZfaRouteState owner, ZfaTabDestination tab) {
    final pattern = _tabPatterns[tab]!;
    final values = pattern.match(owner.location);
    if (values != null) {
      return _withMatch(owner.location, tab.path, values, from: owner);
    }
    final own = pattern.select(owner.pathParameters);
    final expanded = pattern.expand(own);
    if (expanded == null) {
      // A missing path parameter is never a literal `:name` segment in
      // the branch location, and a branch never inherits another
      // route's parameters: keep the shell location with the branch's
      // own known values only.
      return _withMatch(owner.location, owner.path, own, from: owner);
    }
    final query = Uri.tryParse(owner.location)?.query ?? '';
    return _withMatch(
      query.isEmpty ? expanded : '$expanded?$query',
      tab.path,
      own,
      from: owner,
    );
  }

  _NamedMatch? _lookup(String name) {
    for (final destination in _destinations) {
      if (destination.name == name) {
        return _NamedMatch(_destinationPatterns[destination]!, null);
      }
      for (var index = 0; index < destination.tabs.length; index++) {
        final tab = destination.tabs[index];
        if (tab.name == name) {
          return _NamedMatch(_tabPatterns[tab]!, index);
        }
      }
    }
    return null;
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

  void _buildLiteralMaps() {
    final literalPaths = <String>{};
    for (final destination in _destinations) {
      if (!destination.path.contains(":")) literalPaths.add(destination.path);
      for (final tab in destination.tabs) {
        if (!tab.path.contains(":")) literalPaths.add(tab.path);
      }
    }
    _literalFirstAny = <String, ZfaDestination>{};
    _literalFirstShell = <String, ZfaDestination>{};
    for (final path in literalPaths) {
      for (final destination in _destinations) {
        final matches =
            _destinationPatterns[destination]!.match(path) != null ||
            destination.tabs.any((t) => _tabPatterns[t]!.match(path) != null);
        if (matches) _literalFirstAny.putIfAbsent(path, () => destination);
        if (destination.isTabShell && matches) {
          _literalFirstShell.putIfAbsent(path, () => destination);
        }
      }
    }
  }

  ZfaDestination? _shellOf(ZfaRouteState state) {
    final fast = _literalFirstShell[state.location];
    if (fast != null) {
      return fast;
    }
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
    final fast = _literalFirstAny[state.location];
    if (fast != null) {
      return fast;
    }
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
}

/// The navigation modes a [ZfaNavigationPort] call maps to.
enum _NavigationMode { go, push, replace }

/// A named destination resolved from a name.
final class _NamedMatch {
  const _NamedMatch(this.pattern, this.tabIndex);

  final ZfaRoutePattern pattern;

  final int? tabIndex;
}

/// A location resolved to its kernel state and guard redirect.
final class _ResolvedMatch {
  const _ResolvedMatch(this.state, this.redirect, this.tabIndex);

  final ZfaRouteState state;

  final Future<String?> Function(ZfaRouteState, ZfaContext)? redirect;

  /// The tab the match resolved to, or `null` for a shell/plain
  /// route.
  final int? tabIndex;
}

/// One page on the stack: a stable identity plus its route state.
///
/// The page key derives from [id], never from the entry's index,
/// so removing a middle route does not renumber the entries above
/// it (a renumbered key disposes and recreates a live route).
final class _StackEntry {
  _StackEntry(this.id, this.state);

  /// The identity this entry keeps for its whole life.
  final int id;

  /// The route state this entry renders.
  final ZfaRouteState state;
}
