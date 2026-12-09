// GENERATED CODE - DO NOT MODIFY BY HAND
// coverage:ignore-file
// ignore_for_file: type=lint, type=warning, deprecated_member_use, deprecated_member_use_from_same_package
// ignore_for_file: unused_element, deprecated_member_use, deprecated_member_use_from_same_package, use_function_type_syntax_for_parameters, unnecessary_const, avoid_init_to_null, invalid_override_different_default_values_named, prefer_expression_function_bodies, annotate_overrides, invalid_annotation_target, unnecessary_question_mark

part of 'antigravity_permissions_state.dart';

// **************************************************************************
// FreezedGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// dart format off
T _$identity<T>(T value) => value;
/// @nodoc
mixin _$AntigravityPermissionsState {

 bool get loading; bool get mutating; String? get configPath; AntigravityPermissionLists get permissions; List<AntigravityApprovalHistoryItem> get history; AntigravityPermissionsFailure? get failure; String get failureMessage; String? get actionError; String? get lastMutationSummary;
/// Create a copy of AntigravityPermissionsState
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$AntigravityPermissionsStateCopyWith<AntigravityPermissionsState> get copyWith => _$AntigravityPermissionsStateCopyWithImpl<AntigravityPermissionsState>(this as AntigravityPermissionsState, _$identity);



@override
bool operator ==(Object other) {
  final _this = this as AntigravityPermissionsState;
  return identical(this, other) || (other.runtimeType == runtimeType&&other is AntigravityPermissionsState&&(identical(other.loading, _this.loading) || other.loading == _this.loading)&&(identical(other.mutating, _this.mutating) || other.mutating == _this.mutating)&&(identical(other.configPath, _this.configPath) || other.configPath == _this.configPath)&&(identical(other.permissions, _this.permissions) || other.permissions == _this.permissions)&&const DeepCollectionEquality().equals(other.history, _this.history)&&(identical(other.failure, _this.failure) || other.failure == _this.failure)&&(identical(other.failureMessage, _this.failureMessage) || other.failureMessage == _this.failureMessage)&&(identical(other.actionError, _this.actionError) || other.actionError == _this.actionError)&&(identical(other.lastMutationSummary, _this.lastMutationSummary) || other.lastMutationSummary == _this.lastMutationSummary));
}


@override
int get hashCode {
  final _this = this as AntigravityPermissionsState;
  return Object.hash(runtimeType,_this.loading,_this.mutating,_this.configPath,_this.permissions,const DeepCollectionEquality().hash(_this.history),_this.failure,_this.failureMessage,_this.actionError,_this.lastMutationSummary);
}

@override
String toString() {
  final _this = this as AntigravityPermissionsState;
  return 'AntigravityPermissionsState(loading: ${_this.loading}, mutating: ${_this.mutating}, configPath: ${_this.configPath}, permissions: ${_this.permissions}, history: ${_this.history}, failure: ${_this.failure}, failureMessage: ${_this.failureMessage}, actionError: ${_this.actionError}, lastMutationSummary: ${_this.lastMutationSummary})';
}


}

/// @nodoc
abstract mixin class $AntigravityPermissionsStateCopyWith<$Res>  {
  factory $AntigravityPermissionsStateCopyWith(AntigravityPermissionsState value, $Res Function(AntigravityPermissionsState) _then) = _$AntigravityPermissionsStateCopyWithImpl;
@useResult
$Res call({
 bool loading, bool mutating, String? configPath, AntigravityPermissionLists permissions, List<AntigravityApprovalHistoryItem> history, AntigravityPermissionsFailure? failure, String failureMessage, String? actionError, String? lastMutationSummary
});




}
/// @nodoc
class _$AntigravityPermissionsStateCopyWithImpl<$Res>
    implements $AntigravityPermissionsStateCopyWith<$Res> {
  _$AntigravityPermissionsStateCopyWithImpl(this._self, this._then);

  final AntigravityPermissionsState _self;
  final $Res Function(AntigravityPermissionsState) _then;

/// Create a copy of AntigravityPermissionsState
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') @override $Res call({Object? loading = null,Object? mutating = null,Object? configPath = freezed,Object? permissions = null,Object? history = null,Object? failure = freezed,Object? failureMessage = null,Object? actionError = freezed,Object? lastMutationSummary = freezed,}) {
  return _then(AntigravityPermissionsState(
loading: null == loading ? _self.loading : loading // ignore: cast_nullable_to_non_nullable
as bool,mutating: null == mutating ? _self.mutating : mutating // ignore: cast_nullable_to_non_nullable
as bool,configPath: freezed == configPath ? _self.configPath : configPath // ignore: cast_nullable_to_non_nullable
as String?,permissions: null == permissions ? _self.permissions : permissions // ignore: cast_nullable_to_non_nullable
as AntigravityPermissionLists,history: null == history ? _self.history : history // ignore: cast_nullable_to_non_nullable
as List<AntigravityApprovalHistoryItem>,failure: freezed == failure ? _self.failure : failure // ignore: cast_nullable_to_non_nullable
as AntigravityPermissionsFailure?,failureMessage: null == failureMessage ? _self.failureMessage : failureMessage // ignore: cast_nullable_to_non_nullable
as String,actionError: freezed == actionError ? _self.actionError : actionError // ignore: cast_nullable_to_non_nullable
as String?,lastMutationSummary: freezed == lastMutationSummary ? _self.lastMutationSummary : lastMutationSummary // ignore: cast_nullable_to_non_nullable
as String?,
  ));
}

}


/// Adds pattern-matching-related methods to [AntigravityPermissionsState].
extension AntigravityPermissionsStatePatterns on AntigravityPermissionsState {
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

@optionalTypeArgs TResult maybeMap<TResult extends Object?>(TResult Function( _AntigravityPermissionsState value)?  $default,{required TResult orElse(),}){
final _that = this;
switch (_that) {
case _AntigravityPermissionsState() when $default != null:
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

@optionalTypeArgs TResult map<TResult extends Object?>(TResult Function( _AntigravityPermissionsState value)  $default,){
final _that = this;
switch (_that) {
case _AntigravityPermissionsState():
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

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>(TResult? Function( _AntigravityPermissionsState value)?  $default,){
final _that = this;
switch (_that) {
case _AntigravityPermissionsState() when $default != null:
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

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>(TResult Function( bool loading,  bool mutating,  String? configPath,  AntigravityPermissionLists permissions,  List<AntigravityApprovalHistoryItem> history,  AntigravityPermissionsFailure? failure,  String failureMessage,  String? actionError,  String? lastMutationSummary)?  $default,{required TResult orElse(),}) {final _that = this;
switch (_that) {
case _AntigravityPermissionsState() when $default != null:
return $default(_that.loading,_that.mutating,_that.configPath,_that.permissions,_that.history,_that.failure,_that.failureMessage,_that.actionError,_that.lastMutationSummary);case _:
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

@optionalTypeArgs TResult when<TResult extends Object?>(TResult Function( bool loading,  bool mutating,  String? configPath,  AntigravityPermissionLists permissions,  List<AntigravityApprovalHistoryItem> history,  AntigravityPermissionsFailure? failure,  String failureMessage,  String? actionError,  String? lastMutationSummary)  $default,) {final _that = this;
switch (_that) {
case _AntigravityPermissionsState():
return $default(_that.loading,_that.mutating,_that.configPath,_that.permissions,_that.history,_that.failure,_that.failureMessage,_that.actionError,_that.lastMutationSummary);case _:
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

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>(TResult? Function( bool loading,  bool mutating,  String? configPath,  AntigravityPermissionLists permissions,  List<AntigravityApprovalHistoryItem> history,  AntigravityPermissionsFailure? failure,  String failureMessage,  String? actionError,  String? lastMutationSummary)?  $default,) {final _that = this;
switch (_that) {
case _AntigravityPermissionsState() when $default != null:
return $default(_that.loading,_that.mutating,_that.configPath,_that.permissions,_that.history,_that.failure,_that.failureMessage,_that.actionError,_that.lastMutationSummary);case _:
  return null;

}
}

}

/// @nodoc


class _AntigravityPermissionsState implements AntigravityPermissionsState {
  const _AntigravityPermissionsState({this.loading = true, this.mutating = false, this.configPath, this.permissions = const AntigravityPermissionLists(),  List<AntigravityApprovalHistoryItem> history = const [], this.failure, this.failureMessage = '', this.actionError, this.lastMutationSummary}): _history = history;
  

@override@JsonKey() final  bool loading;
@override@JsonKey() final  bool mutating;
@override final  String? configPath;
@override@JsonKey() final  AntigravityPermissionLists permissions;
 final  List<AntigravityApprovalHistoryItem> _history;
@override@JsonKey() List<AntigravityApprovalHistoryItem> get history {
  if (_history is EqualUnmodifiableListView) return _history;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_history);
}

@override final  AntigravityPermissionsFailure? failure;
@override@JsonKey() final  String failureMessage;
@override final  String? actionError;
@override final  String? lastMutationSummary;

/// Create a copy of AntigravityPermissionsState
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
_$AntigravityPermissionsStateCopyWith<_AntigravityPermissionsState> get copyWith => __$AntigravityPermissionsStateCopyWithImpl<_AntigravityPermissionsState>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is _AntigravityPermissionsState&&(identical(other.loading, loading) || other.loading == loading)&&(identical(other.mutating, mutating) || other.mutating == mutating)&&(identical(other.configPath, configPath) || other.configPath == configPath)&&(identical(other.permissions, permissions) || other.permissions == permissions)&&const DeepCollectionEquality().equals(other.history, _history)&&(identical(other.failure, failure) || other.failure == failure)&&(identical(other.failureMessage, failureMessage) || other.failureMessage == failureMessage)&&(identical(other.actionError, actionError) || other.actionError == actionError)&&(identical(other.lastMutationSummary, lastMutationSummary) || other.lastMutationSummary == lastMutationSummary));
}


@override
int get hashCode {
    return Object.hash(runtimeType,loading,mutating,configPath,permissions,const DeepCollectionEquality().hash(_history),failure,failureMessage,actionError,lastMutationSummary);
}

@override
String toString() {
    return 'AntigravityPermissionsState(loading: $loading, mutating: $mutating, configPath: $configPath, permissions: $permissions, history: $history, failure: $failure, failureMessage: $failureMessage, actionError: $actionError, lastMutationSummary: $lastMutationSummary)';
}


}

/// @nodoc
abstract mixin class _$AntigravityPermissionsStateCopyWith<$Res> implements $AntigravityPermissionsStateCopyWith<$Res> {
  factory _$AntigravityPermissionsStateCopyWith(_AntigravityPermissionsState value, $Res Function(_AntigravityPermissionsState) _then) = __$AntigravityPermissionsStateCopyWithImpl;
@override @useResult
$Res call({
 bool loading, bool mutating, String? configPath, AntigravityPermissionLists permissions, List<AntigravityApprovalHistoryItem> history, AntigravityPermissionsFailure? failure, String failureMessage, String? actionError, String? lastMutationSummary
});




}
/// @nodoc
class __$AntigravityPermissionsStateCopyWithImpl<$Res>
    implements _$AntigravityPermissionsStateCopyWith<$Res> {
  __$AntigravityPermissionsStateCopyWithImpl(this._self, this._then);

  final _AntigravityPermissionsState _self;
  final $Res Function(_AntigravityPermissionsState) _then;

/// Create a copy of AntigravityPermissionsState
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? loading = null,Object? mutating = null,Object? configPath = freezed,Object? permissions = null,Object? history = null,Object? failure = freezed,Object? failureMessage = null,Object? actionError = freezed,Object? lastMutationSummary = freezed,}) {
  return _then(_AntigravityPermissionsState(
loading: null == loading ? _self.loading : loading // ignore: cast_nullable_to_non_nullable
as bool,mutating: null == mutating ? _self.mutating : mutating // ignore: cast_nullable_to_non_nullable
as bool,configPath: freezed == configPath ? _self.configPath : configPath // ignore: cast_nullable_to_non_nullable
as String?,permissions: null == permissions ? _self.permissions : permissions // ignore: cast_nullable_to_non_nullable
as AntigravityPermissionLists,history: null == history ? _self._history : history // ignore: cast_nullable_to_non_nullable
as List<AntigravityApprovalHistoryItem>,failure: freezed == failure ? _self.failure : failure // ignore: cast_nullable_to_non_nullable
as AntigravityPermissionsFailure?,failureMessage: null == failureMessage ? _self.failureMessage : failureMessage // ignore: cast_nullable_to_non_nullable
as String,actionError: freezed == actionError ? _self.actionError : actionError // ignore: cast_nullable_to_non_nullable
as String?,lastMutationSummary: freezed == lastMutationSummary ? _self.lastMutationSummary : lastMutationSummary // ignore: cast_nullable_to_non_nullable
as String?,
  ));
}


}

// dart format on
