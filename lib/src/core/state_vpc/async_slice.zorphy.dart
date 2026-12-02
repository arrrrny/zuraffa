part of 'async_slice.dart';

// ignore_for_file: UNNECESSARY_CAST
// ignore_for_file: type=lint
final class _ZorphyCopyWithSentinel {
  const _ZorphyCopyWithSentinel();
}

const Object _sentinel = _ZorphyCopyWithSentinel();
bool _zorphyCopyWithIdentical(Object? a, Object? b) {
  return identical(a, b);
}

sealed class AsyncSlice<T> implements ZorphyUnionBase {
  const AsyncSlice();

  factory AsyncSlice.idle() => AsyncSliceIdle<T>.fromTrusted();

  factory AsyncSlice.loading() => AsyncSliceLoading<T>.fromTrusted();

  factory AsyncSlice.ready(T data, {bool isRefreshing = false}) =>
      AsyncSliceReady<T>.fromTrusted(data: data, isRefreshing: isRefreshing);

  factory AsyncSlice.failed(AppFailure failure, {T? staleData}) =>
      AsyncSliceFailed<T>.fromTrusted(failure: failure, staleData: staleData);
}

final class AsyncSliceIdle<T> extends AsyncSlice<T> implements ZorphyValueBase {
  const AsyncSliceIdle.fromTrusted();

  const AsyncSliceIdle();

  AsyncSliceIdleCopyWith<T> get copyWith => _AsyncSliceIdleCopyWith<T>(this);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AsyncSliceIdle;
  }

  @override
  int get hashCode => 'AsyncSliceIdle'.hashCode;

  @override
  String toString() => 'AsyncSliceIdle';
}

abstract interface class AsyncSliceIdleCopyWith<T> {
  AsyncSliceIdle<T> call();
}

final class _AsyncSliceIdleCopyWith<T> implements AsyncSliceIdleCopyWith<T> {
  const _AsyncSliceIdleCopyWith(this._value);

  final AsyncSliceIdle<T> _value;

  @override
  AsyncSliceIdle<T> call() {
    _value;
    return AsyncSliceIdle<T>.fromTrusted();
  }
}

final class AsyncSliceLoading<T> extends AsyncSlice<T>
    implements ZorphyValueBase {
  const AsyncSliceLoading.fromTrusted();

  const AsyncSliceLoading();

  AsyncSliceLoadingCopyWith<T> get copyWith =>
      _AsyncSliceLoadingCopyWith<T>(this);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AsyncSliceLoading;
  }

  @override
  int get hashCode => 'AsyncSliceLoading'.hashCode;

  @override
  String toString() => 'AsyncSliceLoading';
}

abstract interface class AsyncSliceLoadingCopyWith<T> {
  AsyncSliceLoading<T> call();
}

final class _AsyncSliceLoadingCopyWith<T>
    implements AsyncSliceLoadingCopyWith<T> {
  const _AsyncSliceLoadingCopyWith(this._value);

  final AsyncSliceLoading<T> _value;

  @override
  AsyncSliceLoading<T> call() {
    _value;
    return AsyncSliceLoading<T>.fromTrusted();
  }
}

final class AsyncSliceReady<T> extends AsyncSlice<T>
    implements ZorphyValueBase {
  const AsyncSliceReady.fromTrusted({
    required this.data,
    required this.isRefreshing,
  });

  final T data;

  final bool isRefreshing;

  AsyncSliceReadyCopyWith<T> get copyWith => _AsyncSliceReadyCopyWith<T>(this);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AsyncSliceReady &&
        ZorphyCollections.equals(this.data, other.data) &&
        this.isRefreshing == other.isRefreshing;
  }

  @override
  int get hashCode =>
      Object.hashAll([ZorphyCollections.hash(data), isRefreshing]);

  @override
  String toString() =>
      'AsyncSliceReady(data: ${data}, isRefreshing: ${isRefreshing})';
}

abstract interface class AsyncSliceReadyCopyWith<T> {
  AsyncSliceReady<T> call({T? data, bool? isRefreshing});
}

final class _AsyncSliceReadyCopyWith<T> implements AsyncSliceReadyCopyWith<T> {
  const _AsyncSliceReadyCopyWith(this._value);

  final AsyncSliceReady<T> _value;

  @override
  AsyncSliceReady<T> call({Object? data, Object? isRefreshing}) {
    _value;
    return AsyncSliceReady<T>.fromTrusted(
      data: data == null ? _value.data : data as T,
      isRefreshing: isRefreshing == null
          ? _value.isRefreshing
          : isRefreshing as bool,
    );
  }
}

final class AsyncSliceFailed<T> extends AsyncSlice<T>
    implements ZorphyValueBase {
  const AsyncSliceFailed.fromTrusted({required this.failure, this.staleData});

  final AppFailure failure;

  final T? staleData;

  AsyncSliceFailedCopyWith<T> get copyWith =>
      _AsyncSliceFailedCopyWith<T>(this);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AsyncSliceFailed &&
        this.failure == other.failure &&
        ZorphyCollections.equals(this.staleData, other.staleData);
  }

  @override
  int get hashCode =>
      Object.hashAll([failure, ZorphyCollections.hash(staleData)]);

  @override
  String toString() =>
      'AsyncSliceFailed(failure: ${failure}, staleData: ${staleData})';
}

abstract interface class AsyncSliceFailedCopyWith<T> {
  AsyncSliceFailed<T> call({AppFailure? failure, T? staleData});
}

final class _AsyncSliceFailedCopyWith<T>
    implements AsyncSliceFailedCopyWith<T> {
  const _AsyncSliceFailedCopyWith(this._value);

  final AsyncSliceFailed<T> _value;

  @override
  AsyncSliceFailed<T> call({Object? failure, Object? staleData = _sentinel}) {
    _value;
    return AsyncSliceFailed<T>.fromTrusted(
      failure: failure == null ? _value.failure : failure as AppFailure,
      staleData: _zorphyCopyWithIdentical(staleData, _sentinel)
          ? _value.staleData
          : staleData as T?,
    );
  }
}

extension AsyncSliceWhenE<T> on AsyncSlice<T> {
  TResult when<TResult>({
    required TResult Function(AsyncSliceIdle<T>) asyncSliceIdle,
    required TResult Function(AsyncSliceLoading<T>) asyncSliceLoading,
    required TResult Function(AsyncSliceReady<T>) asyncSliceReady,
    required TResult Function(AsyncSliceFailed<T>) asyncSliceFailed,
  }) {
    return switch (this) {
      AsyncSliceIdle<T> value => asyncSliceIdle(value),
      AsyncSliceLoading<T> value => asyncSliceLoading(value),
      AsyncSliceReady<T> value => asyncSliceReady(value),
      AsyncSliceFailed<T> value => asyncSliceFailed(value),
    };
  }

  TResult maybeWhen<TResult>({
    TResult Function(AsyncSliceIdle<T>)? asyncSliceIdle,
    TResult Function(AsyncSliceLoading<T>)? asyncSliceLoading,
    TResult Function(AsyncSliceReady<T>)? asyncSliceReady,
    TResult Function(AsyncSliceFailed<T>)? asyncSliceFailed,
    required TResult Function() orElse,
  }) {
    final self = this;
    if (self is AsyncSliceIdle<T>) {
      final callback = asyncSliceIdle;
      return callback == null ? orElse() : callback(self);
    }
    if (self is AsyncSliceLoading<T>) {
      final callback = asyncSliceLoading;
      return callback == null ? orElse() : callback(self);
    }
    if (self is AsyncSliceReady<T>) {
      final callback = asyncSliceReady;
      return callback == null ? orElse() : callback(self);
    }
    if (self is AsyncSliceFailed<T>) {
      final callback = asyncSliceFailed;
      return callback == null ? orElse() : callback(self);
    }
    return orElse();
  }
}

extension AsyncSliceIdleMorphing<T> on AsyncSliceIdle<T> {
  AsyncSliceLoading<T> changeToAsyncSliceLoading() {
    return AsyncSliceLoading<T>.fromTrusted();
  }

  AsyncSliceReady<T> changeToAsyncSliceReady({
    required T data,
    required bool isRefreshing,
  }) {
    return AsyncSliceReady<T>.fromTrusted(
      data: data,
      isRefreshing: isRefreshing,
    );
  }

  AsyncSliceFailed<T> changeToAsyncSliceFailed({
    required AppFailure failure,
    T? staleData,
  }) {
    return AsyncSliceFailed<T>.fromTrusted(
      failure: failure,
      staleData: staleData,
    );
  }
}

extension AsyncSliceLoadingMorphing<T> on AsyncSliceLoading<T> {
  AsyncSliceIdle<T> changeToAsyncSliceIdle() {
    return AsyncSliceIdle<T>.fromTrusted();
  }

  AsyncSliceReady<T> changeToAsyncSliceReady({
    required T data,
    required bool isRefreshing,
  }) {
    return AsyncSliceReady<T>.fromTrusted(
      data: data,
      isRefreshing: isRefreshing,
    );
  }

  AsyncSliceFailed<T> changeToAsyncSliceFailed({
    required AppFailure failure,
    T? staleData,
  }) {
    return AsyncSliceFailed<T>.fromTrusted(
      failure: failure,
      staleData: staleData,
    );
  }
}

extension AsyncSliceReadyMorphing<T> on AsyncSliceReady<T> {
  AsyncSliceIdle<T> changeToAsyncSliceIdle() {
    return AsyncSliceIdle<T>.fromTrusted();
  }

  AsyncSliceLoading<T> changeToAsyncSliceLoading() {
    return AsyncSliceLoading<T>.fromTrusted();
  }

  AsyncSliceFailed<T> changeToAsyncSliceFailed({
    required AppFailure failure,
    T? staleData,
  }) {
    return AsyncSliceFailed<T>.fromTrusted(
      failure: failure,
      staleData: staleData,
    );
  }
}

extension AsyncSliceFailedMorphing<T> on AsyncSliceFailed<T> {
  AsyncSliceIdle<T> changeToAsyncSliceIdle() {
    return AsyncSliceIdle<T>.fromTrusted();
  }

  AsyncSliceLoading<T> changeToAsyncSliceLoading() {
    return AsyncSliceLoading<T>.fromTrusted();
  }

  AsyncSliceReady<T> changeToAsyncSliceReady({
    required T data,
    required bool isRefreshing,
  }) {
    return AsyncSliceReady<T>.fromTrusted(
      data: data,
      isRefreshing: isRefreshing,
    );
  }
}
