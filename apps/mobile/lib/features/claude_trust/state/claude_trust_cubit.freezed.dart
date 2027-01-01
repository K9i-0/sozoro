// GENERATED CODE - DO NOT MODIFY BY HAND
// coverage:ignore-file
// ignore_for_file: type=lint, type=warning, deprecated_member_use, deprecated_member_use_from_same_package
// ignore_for_file: unused_element, deprecated_member_use, deprecated_member_use_from_same_package, use_function_type_syntax_for_parameters, unnecessary_const, avoid_init_to_null, invalid_override_different_default_values_named, prefer_expression_function_bodies, annotate_overrides, invalid_annotation_target, unnecessary_question_mark

part of 'claude_trust_cubit.dart';

// **************************************************************************
// FreezedGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// dart format off
T _$identity<T>(T value) => value;
/// @nodoc
mixin _$ClaudeTrustViewState {

 ClaudeProjectReview get review; bool get busy; ClaudeTrustFailure? get failure; String? get errorDetail;/// The project is trusted now.
 bool get trusted;/// The running session already uses the project settings.
 bool get reloaded;
/// Create a copy of ClaudeTrustViewState
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ClaudeTrustViewStateCopyWith<ClaudeTrustViewState> get copyWith => _$ClaudeTrustViewStateCopyWithImpl<ClaudeTrustViewState>(this as ClaudeTrustViewState, _$identity);



@override
bool operator ==(Object other) {
  final _this = this as ClaudeTrustViewState;
  return identical(this, other) || (other.runtimeType == runtimeType&&other is ClaudeTrustViewState&&(identical(other.review, _this.review) || other.review == _this.review)&&(identical(other.busy, _this.busy) || other.busy == _this.busy)&&(identical(other.failure, _this.failure) || other.failure == _this.failure)&&(identical(other.errorDetail, _this.errorDetail) || other.errorDetail == _this.errorDetail)&&(identical(other.trusted, _this.trusted) || other.trusted == _this.trusted)&&(identical(other.reloaded, _this.reloaded) || other.reloaded == _this.reloaded));
}


@override
int get hashCode {
  final _this = this as ClaudeTrustViewState;
  return Object.hash(runtimeType,_this.review,_this.busy,_this.failure,_this.errorDetail,_this.trusted,_this.reloaded);
}

@override
String toString() {
  final _this = this as ClaudeTrustViewState;
  return 'ClaudeTrustViewState(review: ${_this.review}, busy: ${_this.busy}, failure: ${_this.failure}, errorDetail: ${_this.errorDetail}, trusted: ${_this.trusted}, reloaded: ${_this.reloaded})';
}


}

/// @nodoc
abstract mixin class $ClaudeTrustViewStateCopyWith<$Res>  {
  factory $ClaudeTrustViewStateCopyWith(ClaudeTrustViewState value, $Res Function(ClaudeTrustViewState) _then) = _$ClaudeTrustViewStateCopyWithImpl;
@useResult
$Res call({
 ClaudeProjectReview review, bool busy, ClaudeTrustFailure? failure, String? errorDetail, bool trusted, bool reloaded
});




}
/// @nodoc
class _$ClaudeTrustViewStateCopyWithImpl<$Res>
    implements $ClaudeTrustViewStateCopyWith<$Res> {
  _$ClaudeTrustViewStateCopyWithImpl(this._self, this._then);

  final ClaudeTrustViewState _self;
  final $Res Function(ClaudeTrustViewState) _then;

/// Create a copy of ClaudeTrustViewState
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') @override $Res call({Object? review = null,Object? busy = null,Object? failure = freezed,Object? errorDetail = freezed,Object? trusted = null,Object? reloaded = null,}) {
  return _then(ClaudeTrustViewState(
review: null == review ? _self.review : review // ignore: cast_nullable_to_non_nullable
as ClaudeProjectReview,busy: null == busy ? _self.busy : busy // ignore: cast_nullable_to_non_nullable
as bool,failure: freezed == failure ? _self.failure : failure // ignore: cast_nullable_to_non_nullable
as ClaudeTrustFailure?,errorDetail: freezed == errorDetail ? _self.errorDetail : errorDetail // ignore: cast_nullable_to_non_nullable
as String?,trusted: null == trusted ? _self.trusted : trusted // ignore: cast_nullable_to_non_nullable
as bool,reloaded: null == reloaded ? _self.reloaded : reloaded // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}

}


/// Adds pattern-matching-related methods to [ClaudeTrustViewState].
extension ClaudeTrustViewStatePatterns on ClaudeTrustViewState {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>(TResult Function( _ClaudeTrustViewState value)?  $default,{required TResult orElse(),}){
final _that = this;
switch (_that) {
case _ClaudeTrustViewState() when $default != null:
return $default(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>(TResult Function( _ClaudeTrustViewState value)  $default,){
final _that = this;
switch (_that) {
case _ClaudeTrustViewState():
return $default(_that);case _:
  throw StateError('Unexpected subclass');

}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>(TResult? Function( _ClaudeTrustViewState value)?  $default,){
final _that = this;
switch (_that) {
case _ClaudeTrustViewState() when $default != null:
return $default(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>(TResult Function( ClaudeProjectReview review,  bool busy,  ClaudeTrustFailure? failure,  String? errorDetail,  bool trusted,  bool reloaded)?  $default,{required TResult orElse(),}) {final _that = this;
switch (_that) {
case _ClaudeTrustViewState() when $default != null:
return $default(_that.review,_that.busy,_that.failure,_that.errorDetail,_that.trusted,_that.reloaded);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>(TResult Function( ClaudeProjectReview review,  bool busy,  ClaudeTrustFailure? failure,  String? errorDetail,  bool trusted,  bool reloaded)  $default,) {final _that = this;
switch (_that) {
case _ClaudeTrustViewState():
return $default(_that.review,_that.busy,_that.failure,_that.errorDetail,_that.trusted,_that.reloaded);case _:
  throw StateError('Unexpected subclass');

}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>(TResult? Function( ClaudeProjectReview review,  bool busy,  ClaudeTrustFailure? failure,  String? errorDetail,  bool trusted,  bool reloaded)?  $default,) {final _that = this;
switch (_that) {
case _ClaudeTrustViewState() when $default != null:
return $default(_that.review,_that.busy,_that.failure,_that.errorDetail,_that.trusted,_that.reloaded);case _:
  return null;

}
}

}

/// @nodoc


class _ClaudeTrustViewState implements ClaudeTrustViewState {
  const _ClaudeTrustViewState({required this.review, this.busy = false, this.failure, this.errorDetail, this.trusted = false, this.reloaded = false});
  

@override final  ClaudeProjectReview review;
@override@JsonKey() final  bool busy;
@override final  ClaudeTrustFailure? failure;
@override final  String? errorDetail;
/// The project is trusted now.
@override@JsonKey() final  bool trusted;
/// The running session already uses the project settings.
@override@JsonKey() final  bool reloaded;

/// Create a copy of ClaudeTrustViewState
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
_$ClaudeTrustViewStateCopyWith<_ClaudeTrustViewState> get copyWith => __$ClaudeTrustViewStateCopyWithImpl<_ClaudeTrustViewState>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is _ClaudeTrustViewState&&(identical(other.review, review) || other.review == review)&&(identical(other.busy, busy) || other.busy == busy)&&(identical(other.failure, failure) || other.failure == failure)&&(identical(other.errorDetail, errorDetail) || other.errorDetail == errorDetail)&&(identical(other.trusted, trusted) || other.trusted == trusted)&&(identical(other.reloaded, reloaded) || other.reloaded == reloaded));
}


@override
int get hashCode {
    return Object.hash(runtimeType,review,busy,failure,errorDetail,trusted,reloaded);
}

@override
String toString() {
    return 'ClaudeTrustViewState(review: $review, busy: $busy, failure: $failure, errorDetail: $errorDetail, trusted: $trusted, reloaded: $reloaded)';
}


}

/// @nodoc
abstract mixin class _$ClaudeTrustViewStateCopyWith<$Res> implements $ClaudeTrustViewStateCopyWith<$Res> {
  factory _$ClaudeTrustViewStateCopyWith(_ClaudeTrustViewState value, $Res Function(_ClaudeTrustViewState) _then) = __$ClaudeTrustViewStateCopyWithImpl;
@override @useResult
$Res call({
 ClaudeProjectReview review, bool busy, ClaudeTrustFailure? failure, String? errorDetail, bool trusted, bool reloaded
});




}
/// @nodoc
class __$ClaudeTrustViewStateCopyWithImpl<$Res>
    implements _$ClaudeTrustViewStateCopyWith<$Res> {
  __$ClaudeTrustViewStateCopyWithImpl(this._self, this._then);

  final _ClaudeTrustViewState _self;
  final $Res Function(_ClaudeTrustViewState) _then;

/// Create a copy of ClaudeTrustViewState
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? review = null,Object? busy = null,Object? failure = freezed,Object? errorDetail = freezed,Object? trusted = null,Object? reloaded = null,}) {
  return _then(_ClaudeTrustViewState(
review: null == review ? _self.review : review // ignore: cast_nullable_to_non_nullable
as ClaudeProjectReview,busy: null == busy ? _self.busy : busy // ignore: cast_nullable_to_non_nullable
as bool,failure: freezed == failure ? _self.failure : failure // ignore: cast_nullable_to_non_nullable
as ClaudeTrustFailure?,errorDetail: freezed == errorDetail ? _self.errorDetail : errorDetail // ignore: cast_nullable_to_non_nullable
as String?,trusted: null == trusted ? _self.trusted : trusted // ignore: cast_nullable_to_non_nullable
as bool,reloaded: null == reloaded ? _self.reloaded : reloaded // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

// dart format on
