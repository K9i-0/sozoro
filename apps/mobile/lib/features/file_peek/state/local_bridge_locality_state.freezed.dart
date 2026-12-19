// GENERATED CODE - DO NOT MODIFY BY HAND
// coverage:ignore-file
// ignore_for_file: type=lint, type=warning, deprecated_member_use, deprecated_member_use_from_same_package
// ignore_for_file: unused_element, deprecated_member_use, deprecated_member_use_from_same_package, use_function_type_syntax_for_parameters, unnecessary_const, avoid_init_to_null, invalid_override_different_default_values_named, prefer_expression_function_bodies, annotate_overrides, invalid_annotation_target, unnecessary_question_mark

part of 'local_bridge_locality_state.dart';

// **************************************************************************
// FreezedGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// dart format off
T _$identity<T>(T value) => value;
/// @nodoc
mixin _$LocalBridgeLocalityState {

 LocalBridgeLocality get locality; int? get checkedEpoch;
/// Create a copy of LocalBridgeLocalityState
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$LocalBridgeLocalityStateCopyWith<LocalBridgeLocalityState> get copyWith => _$LocalBridgeLocalityStateCopyWithImpl<LocalBridgeLocalityState>(this as LocalBridgeLocalityState, _$identity);



@override
bool operator ==(Object other) {
  final _this = this as LocalBridgeLocalityState;
  return identical(this, other) || (other.runtimeType == runtimeType&&other is LocalBridgeLocalityState&&(identical(other.locality, _this.locality) || other.locality == _this.locality)&&(identical(other.checkedEpoch, _this.checkedEpoch) || other.checkedEpoch == _this.checkedEpoch));
}


@override
int get hashCode {
  final _this = this as LocalBridgeLocalityState;
  return Object.hash(runtimeType,_this.locality,_this.checkedEpoch);
}

@override
String toString() {
  final _this = this as LocalBridgeLocalityState;
  return 'LocalBridgeLocalityState(locality: ${_this.locality}, checkedEpoch: ${_this.checkedEpoch})';
}


}

/// @nodoc
abstract mixin class $LocalBridgeLocalityStateCopyWith<$Res>  {
  factory $LocalBridgeLocalityStateCopyWith(LocalBridgeLocalityState value, $Res Function(LocalBridgeLocalityState) _then) = _$LocalBridgeLocalityStateCopyWithImpl;
@useResult
$Res call({
 LocalBridgeLocality locality, int? checkedEpoch
});




}
/// @nodoc
class _$LocalBridgeLocalityStateCopyWithImpl<$Res>
    implements $LocalBridgeLocalityStateCopyWith<$Res> {
  _$LocalBridgeLocalityStateCopyWithImpl(this._self, this._then);

  final LocalBridgeLocalityState _self;
  final $Res Function(LocalBridgeLocalityState) _then;

/// Create a copy of LocalBridgeLocalityState
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') @override $Res call({Object? locality = null,Object? checkedEpoch = freezed,}) {
  return _then(LocalBridgeLocalityState(
locality: null == locality ? _self.locality : locality // ignore: cast_nullable_to_non_nullable
as LocalBridgeLocality,checkedEpoch: freezed == checkedEpoch ? _self.checkedEpoch : checkedEpoch // ignore: cast_nullable_to_non_nullable
as int?,
  ));
}

}


/// Adds pattern-matching-related methods to [LocalBridgeLocalityState].
extension LocalBridgeLocalityStatePatterns on LocalBridgeLocalityState {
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

@optionalTypeArgs TResult maybeMap<TResult extends Object?>(TResult Function( _LocalBridgeLocalityState value)?  $default,{required TResult orElse(),}){
final _that = this;
switch (_that) {
case _LocalBridgeLocalityState() when $default != null:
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

@optionalTypeArgs TResult map<TResult extends Object?>(TResult Function( _LocalBridgeLocalityState value)  $default,){
final _that = this;
switch (_that) {
case _LocalBridgeLocalityState():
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

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>(TResult? Function( _LocalBridgeLocalityState value)?  $default,){
final _that = this;
switch (_that) {
case _LocalBridgeLocalityState() when $default != null:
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

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>(TResult Function( LocalBridgeLocality locality,  int? checkedEpoch)?  $default,{required TResult orElse(),}) {final _that = this;
switch (_that) {
case _LocalBridgeLocalityState() when $default != null:
return $default(_that.locality,_that.checkedEpoch);case _:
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

@optionalTypeArgs TResult when<TResult extends Object?>(TResult Function( LocalBridgeLocality locality,  int? checkedEpoch)  $default,) {final _that = this;
switch (_that) {
case _LocalBridgeLocalityState():
return $default(_that.locality,_that.checkedEpoch);case _:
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

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>(TResult? Function( LocalBridgeLocality locality,  int? checkedEpoch)?  $default,) {final _that = this;
switch (_that) {
case _LocalBridgeLocalityState() when $default != null:
return $default(_that.locality,_that.checkedEpoch);case _:
  return null;

}
}

}

/// @nodoc


class _LocalBridgeLocalityState implements LocalBridgeLocalityState {
  const _LocalBridgeLocalityState({this.locality = LocalBridgeLocality.unknown, this.checkedEpoch});
  

@override@JsonKey() final  LocalBridgeLocality locality;
@override final  int? checkedEpoch;

/// Create a copy of LocalBridgeLocalityState
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
_$LocalBridgeLocalityStateCopyWith<_LocalBridgeLocalityState> get copyWith => __$LocalBridgeLocalityStateCopyWithImpl<_LocalBridgeLocalityState>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is _LocalBridgeLocalityState&&(identical(other.locality, locality) || other.locality == locality)&&(identical(other.checkedEpoch, checkedEpoch) || other.checkedEpoch == checkedEpoch));
}


@override
int get hashCode {
    return Object.hash(runtimeType,locality,checkedEpoch);
}

@override
String toString() {
    return 'LocalBridgeLocalityState(locality: $locality, checkedEpoch: $checkedEpoch)';
}


}

/// @nodoc
abstract mixin class _$LocalBridgeLocalityStateCopyWith<$Res> implements $LocalBridgeLocalityStateCopyWith<$Res> {
  factory _$LocalBridgeLocalityStateCopyWith(_LocalBridgeLocalityState value, $Res Function(_LocalBridgeLocalityState) _then) = __$LocalBridgeLocalityStateCopyWithImpl;
@override @useResult
$Res call({
 LocalBridgeLocality locality, int? checkedEpoch
});




}
/// @nodoc
class __$LocalBridgeLocalityStateCopyWithImpl<$Res>
    implements _$LocalBridgeLocalityStateCopyWith<$Res> {
  __$LocalBridgeLocalityStateCopyWithImpl(this._self, this._then);

  final _LocalBridgeLocalityState _self;
  final $Res Function(_LocalBridgeLocalityState) _then;

/// Create a copy of LocalBridgeLocalityState
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? locality = null,Object? checkedEpoch = freezed,}) {
  return _then(_LocalBridgeLocalityState(
locality: null == locality ? _self.locality : locality // ignore: cast_nullable_to_non_nullable
as LocalBridgeLocality,checkedEpoch: freezed == checkedEpoch ? _self.checkedEpoch : checkedEpoch // ignore: cast_nullable_to_non_nullable
as int?,
  ));
}


}

// dart format on
