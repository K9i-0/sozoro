// GENERATED CODE - DO NOT MODIFY BY HAND
// coverage:ignore-file
// ignore_for_file: type=lint, type=warning, deprecated_member_use, deprecated_member_use_from_same_package
// ignore_for_file: unused_element, deprecated_member_use, deprecated_member_use_from_same_package, use_function_type_syntax_for_parameters, unnecessary_const, avoid_init_to_null, invalid_override_different_default_values_named, prefer_expression_function_bodies, annotate_overrides, invalid_annotation_target, unnecessary_question_mark

part of 'external_open_state.dart';

// **************************************************************************
// FreezedGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// dart format off
T _$identity<T>(T value) => value;
/// @nodoc
mixin _$ExternalOpenState {

 bool get busy; String? get errorCode;
/// Create a copy of ExternalOpenState
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$ExternalOpenStateCopyWith<ExternalOpenState> get copyWith => _$ExternalOpenStateCopyWithImpl<ExternalOpenState>(this as ExternalOpenState, _$identity);



@override
bool operator ==(Object other) {
  final _this = this as ExternalOpenState;
  return identical(this, other) || (other.runtimeType == runtimeType&&other is ExternalOpenState&&(identical(other.busy, _this.busy) || other.busy == _this.busy)&&(identical(other.errorCode, _this.errorCode) || other.errorCode == _this.errorCode));
}


@override
int get hashCode {
  final _this = this as ExternalOpenState;
  return Object.hash(runtimeType,_this.busy,_this.errorCode);
}

@override
String toString() {
  final _this = this as ExternalOpenState;
  return 'ExternalOpenState(busy: ${_this.busy}, errorCode: ${_this.errorCode})';
}


}

/// @nodoc
abstract mixin class $ExternalOpenStateCopyWith<$Res>  {
  factory $ExternalOpenStateCopyWith(ExternalOpenState value, $Res Function(ExternalOpenState) _then) = _$ExternalOpenStateCopyWithImpl;
@useResult
$Res call({
 bool busy, String? errorCode
});




}
/// @nodoc
class _$ExternalOpenStateCopyWithImpl<$Res>
    implements $ExternalOpenStateCopyWith<$Res> {
  _$ExternalOpenStateCopyWithImpl(this._self, this._then);

  final ExternalOpenState _self;
  final $Res Function(ExternalOpenState) _then;

/// Create a copy of ExternalOpenState
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') @override $Res call({Object? busy = null,Object? errorCode = freezed,}) {
  return _then(ExternalOpenState(
busy: null == busy ? _self.busy : busy // ignore: cast_nullable_to_non_nullable
as bool,errorCode: freezed == errorCode ? _self.errorCode : errorCode // ignore: cast_nullable_to_non_nullable
as String?,
  ));
}

}


/// Adds pattern-matching-related methods to [ExternalOpenState].
extension ExternalOpenStatePatterns on ExternalOpenState {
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

@optionalTypeArgs TResult maybeMap<TResult extends Object?>(TResult Function( _ExternalOpenState value)?  $default,{required TResult orElse(),}){
final _that = this;
switch (_that) {
case _ExternalOpenState() when $default != null:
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

@optionalTypeArgs TResult map<TResult extends Object?>(TResult Function( _ExternalOpenState value)  $default,){
final _that = this;
switch (_that) {
case _ExternalOpenState():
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

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>(TResult? Function( _ExternalOpenState value)?  $default,){
final _that = this;
switch (_that) {
case _ExternalOpenState() when $default != null:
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

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>(TResult Function( bool busy,  String? errorCode)?  $default,{required TResult orElse(),}) {final _that = this;
switch (_that) {
case _ExternalOpenState() when $default != null:
return $default(_that.busy,_that.errorCode);case _:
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

@optionalTypeArgs TResult when<TResult extends Object?>(TResult Function( bool busy,  String? errorCode)  $default,) {final _that = this;
switch (_that) {
case _ExternalOpenState():
return $default(_that.busy,_that.errorCode);case _:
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

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>(TResult? Function( bool busy,  String? errorCode)?  $default,) {final _that = this;
switch (_that) {
case _ExternalOpenState() when $default != null:
return $default(_that.busy,_that.errorCode);case _:
  return null;

}
}

}

/// @nodoc


class _ExternalOpenState implements ExternalOpenState {
  const _ExternalOpenState({this.busy = false, this.errorCode});
  

@override@JsonKey() final  bool busy;
@override final  String? errorCode;

/// Create a copy of ExternalOpenState
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
_$ExternalOpenStateCopyWith<_ExternalOpenState> get copyWith => __$ExternalOpenStateCopyWithImpl<_ExternalOpenState>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is _ExternalOpenState&&(identical(other.busy, busy) || other.busy == busy)&&(identical(other.errorCode, errorCode) || other.errorCode == errorCode));
}


@override
int get hashCode {
    return Object.hash(runtimeType,busy,errorCode);
}

@override
String toString() {
    return 'ExternalOpenState(busy: $busy, errorCode: $errorCode)';
}


}

/// @nodoc
abstract mixin class _$ExternalOpenStateCopyWith<$Res> implements $ExternalOpenStateCopyWith<$Res> {
  factory _$ExternalOpenStateCopyWith(_ExternalOpenState value, $Res Function(_ExternalOpenState) _then) = __$ExternalOpenStateCopyWithImpl;
@override @useResult
$Res call({
 bool busy, String? errorCode
});




}
/// @nodoc
class __$ExternalOpenStateCopyWithImpl<$Res>
    implements _$ExternalOpenStateCopyWith<$Res> {
  __$ExternalOpenStateCopyWithImpl(this._self, this._then);

  final _ExternalOpenState _self;
  final $Res Function(_ExternalOpenState) _then;

/// Create a copy of ExternalOpenState
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? busy = null,Object? errorCode = freezed,}) {
  return _then(_ExternalOpenState(
busy: null == busy ? _self.busy : busy // ignore: cast_nullable_to_non_nullable
as bool,errorCode: freezed == errorCode ? _self.errorCode : errorCode // ignore: cast_nullable_to_non_nullable
as String?,
  ));
}


}

// dart format on
