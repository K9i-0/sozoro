// GENERATED CODE - DO NOT MODIFY BY HAND
// coverage:ignore-file
// ignore_for_file: type=lint, type=warning, deprecated_member_use, deprecated_member_use_from_same_package
// ignore_for_file: unused_element, deprecated_member_use, deprecated_member_use_from_same_package, use_function_type_syntax_for_parameters, unnecessary_const, avoid_init_to_null, invalid_override_different_default_values_named, prefer_expression_function_bodies, annotate_overrides, invalid_annotation_target, unnecessary_question_mark

part of 'terminal_state.dart';

// **************************************************************************
// FreezedGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// dart format off
T _$identity<T>(T value) => value;
/// @nodoc
mixin _$TerminalState {

 String? get projectPath; String? get sessionId; List<TerminalSummary> get terminals; String? get activeTerminalId; bool get isLoading; bool get isOpening; TerminalFailureKind? get failureKind; String? get errorMessage; TerminalModifierMode get ctrlMode; TerminalModifierMode get altMode;
/// Create a copy of TerminalState
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$TerminalStateCopyWith<TerminalState> get copyWith => _$TerminalStateCopyWithImpl<TerminalState>(this as TerminalState, _$identity);



@override
bool operator ==(Object other) {
  final _this = this as TerminalState;
  return identical(this, other) || (other.runtimeType == runtimeType&&other is TerminalState&&(identical(other.projectPath, _this.projectPath) || other.projectPath == _this.projectPath)&&(identical(other.sessionId, _this.sessionId) || other.sessionId == _this.sessionId)&&const DeepCollectionEquality().equals(other.terminals, _this.terminals)&&(identical(other.activeTerminalId, _this.activeTerminalId) || other.activeTerminalId == _this.activeTerminalId)&&(identical(other.isLoading, _this.isLoading) || other.isLoading == _this.isLoading)&&(identical(other.isOpening, _this.isOpening) || other.isOpening == _this.isOpening)&&(identical(other.failureKind, _this.failureKind) || other.failureKind == _this.failureKind)&&(identical(other.errorMessage, _this.errorMessage) || other.errorMessage == _this.errorMessage)&&(identical(other.ctrlMode, _this.ctrlMode) || other.ctrlMode == _this.ctrlMode)&&(identical(other.altMode, _this.altMode) || other.altMode == _this.altMode));
}


@override
int get hashCode {
  final _this = this as TerminalState;
  return Object.hash(runtimeType,_this.projectPath,_this.sessionId,const DeepCollectionEquality().hash(_this.terminals),_this.activeTerminalId,_this.isLoading,_this.isOpening,_this.failureKind,_this.errorMessage,_this.ctrlMode,_this.altMode);
}

@override
String toString() {
  final _this = this as TerminalState;
  return 'TerminalState(projectPath: ${_this.projectPath}, sessionId: ${_this.sessionId}, terminals: ${_this.terminals}, activeTerminalId: ${_this.activeTerminalId}, isLoading: ${_this.isLoading}, isOpening: ${_this.isOpening}, failureKind: ${_this.failureKind}, errorMessage: ${_this.errorMessage}, ctrlMode: ${_this.ctrlMode}, altMode: ${_this.altMode})';
}


}

/// @nodoc
abstract mixin class $TerminalStateCopyWith<$Res>  {
  factory $TerminalStateCopyWith(TerminalState value, $Res Function(TerminalState) _then) = _$TerminalStateCopyWithImpl;
@useResult
$Res call({
 String? projectPath, String? sessionId, List<TerminalSummary> terminals, String? activeTerminalId, bool isLoading, bool isOpening, TerminalFailureKind? failureKind, String? errorMessage, TerminalModifierMode ctrlMode, TerminalModifierMode altMode
});




}
/// @nodoc
class _$TerminalStateCopyWithImpl<$Res>
    implements $TerminalStateCopyWith<$Res> {
  _$TerminalStateCopyWithImpl(this._self, this._then);

  final TerminalState _self;
  final $Res Function(TerminalState) _then;

/// Create a copy of TerminalState
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') @override $Res call({Object? projectPath = freezed,Object? sessionId = freezed,Object? terminals = null,Object? activeTerminalId = freezed,Object? isLoading = null,Object? isOpening = null,Object? failureKind = freezed,Object? errorMessage = freezed,Object? ctrlMode = null,Object? altMode = null,}) {
  return _then(TerminalState(
projectPath: freezed == projectPath ? _self.projectPath : projectPath // ignore: cast_nullable_to_non_nullable
as String?,sessionId: freezed == sessionId ? _self.sessionId : sessionId // ignore: cast_nullable_to_non_nullable
as String?,terminals: null == terminals ? _self.terminals : terminals // ignore: cast_nullable_to_non_nullable
as List<TerminalSummary>,activeTerminalId: freezed == activeTerminalId ? _self.activeTerminalId : activeTerminalId // ignore: cast_nullable_to_non_nullable
as String?,isLoading: null == isLoading ? _self.isLoading : isLoading // ignore: cast_nullable_to_non_nullable
as bool,isOpening: null == isOpening ? _self.isOpening : isOpening // ignore: cast_nullable_to_non_nullable
as bool,failureKind: freezed == failureKind ? _self.failureKind : failureKind // ignore: cast_nullable_to_non_nullable
as TerminalFailureKind?,errorMessage: freezed == errorMessage ? _self.errorMessage : errorMessage // ignore: cast_nullable_to_non_nullable
as String?,ctrlMode: null == ctrlMode ? _self.ctrlMode : ctrlMode // ignore: cast_nullable_to_non_nullable
as TerminalModifierMode,altMode: null == altMode ? _self.altMode : altMode // ignore: cast_nullable_to_non_nullable
as TerminalModifierMode,
  ));
}

}


/// Adds pattern-matching-related methods to [TerminalState].
extension TerminalStatePatterns on TerminalState {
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

@optionalTypeArgs TResult maybeMap<TResult extends Object?>(TResult Function( _TerminalState value)?  $default,{required TResult orElse(),}){
final _that = this;
switch (_that) {
case _TerminalState() when $default != null:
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

@optionalTypeArgs TResult map<TResult extends Object?>(TResult Function( _TerminalState value)  $default,){
final _that = this;
switch (_that) {
case _TerminalState():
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

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>(TResult? Function( _TerminalState value)?  $default,){
final _that = this;
switch (_that) {
case _TerminalState() when $default != null:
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

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>(TResult Function( String? projectPath,  String? sessionId,  List<TerminalSummary> terminals,  String? activeTerminalId,  bool isLoading,  bool isOpening,  TerminalFailureKind? failureKind,  String? errorMessage,  TerminalModifierMode ctrlMode,  TerminalModifierMode altMode)?  $default,{required TResult orElse(),}) {final _that = this;
switch (_that) {
case _TerminalState() when $default != null:
return $default(_that.projectPath,_that.sessionId,_that.terminals,_that.activeTerminalId,_that.isLoading,_that.isOpening,_that.failureKind,_that.errorMessage,_that.ctrlMode,_that.altMode);case _:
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

@optionalTypeArgs TResult when<TResult extends Object?>(TResult Function( String? projectPath,  String? sessionId,  List<TerminalSummary> terminals,  String? activeTerminalId,  bool isLoading,  bool isOpening,  TerminalFailureKind? failureKind,  String? errorMessage,  TerminalModifierMode ctrlMode,  TerminalModifierMode altMode)  $default,) {final _that = this;
switch (_that) {
case _TerminalState():
return $default(_that.projectPath,_that.sessionId,_that.terminals,_that.activeTerminalId,_that.isLoading,_that.isOpening,_that.failureKind,_that.errorMessage,_that.ctrlMode,_that.altMode);case _:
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

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>(TResult? Function( String? projectPath,  String? sessionId,  List<TerminalSummary> terminals,  String? activeTerminalId,  bool isLoading,  bool isOpening,  TerminalFailureKind? failureKind,  String? errorMessage,  TerminalModifierMode ctrlMode,  TerminalModifierMode altMode)?  $default,) {final _that = this;
switch (_that) {
case _TerminalState() when $default != null:
return $default(_that.projectPath,_that.sessionId,_that.terminals,_that.activeTerminalId,_that.isLoading,_that.isOpening,_that.failureKind,_that.errorMessage,_that.ctrlMode,_that.altMode);case _:
  return null;

}
}

}

/// @nodoc


class _TerminalState implements TerminalState {
  const _TerminalState({this.projectPath, this.sessionId,  List<TerminalSummary> terminals = const <TerminalSummary>[], this.activeTerminalId, this.isLoading = false, this.isOpening = false, this.failureKind, this.errorMessage, this.ctrlMode = TerminalModifierMode.off, this.altMode = TerminalModifierMode.off}): _terminals = terminals;
  

@override final  String? projectPath;
@override final  String? sessionId;
 final  List<TerminalSummary> _terminals;
@override@JsonKey() List<TerminalSummary> get terminals {
  if (_terminals is EqualUnmodifiableListView) return _terminals;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_terminals);
}

@override final  String? activeTerminalId;
@override@JsonKey() final  bool isLoading;
@override@JsonKey() final  bool isOpening;
@override final  TerminalFailureKind? failureKind;
@override final  String? errorMessage;
@override@JsonKey() final  TerminalModifierMode ctrlMode;
@override@JsonKey() final  TerminalModifierMode altMode;

/// Create a copy of TerminalState
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
_$TerminalStateCopyWith<_TerminalState> get copyWith => __$TerminalStateCopyWithImpl<_TerminalState>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is _TerminalState&&(identical(other.projectPath, projectPath) || other.projectPath == projectPath)&&(identical(other.sessionId, sessionId) || other.sessionId == sessionId)&&const DeepCollectionEquality().equals(other.terminals, _terminals)&&(identical(other.activeTerminalId, activeTerminalId) || other.activeTerminalId == activeTerminalId)&&(identical(other.isLoading, isLoading) || other.isLoading == isLoading)&&(identical(other.isOpening, isOpening) || other.isOpening == isOpening)&&(identical(other.failureKind, failureKind) || other.failureKind == failureKind)&&(identical(other.errorMessage, errorMessage) || other.errorMessage == errorMessage)&&(identical(other.ctrlMode, ctrlMode) || other.ctrlMode == ctrlMode)&&(identical(other.altMode, altMode) || other.altMode == altMode));
}


@override
int get hashCode {
    return Object.hash(runtimeType,projectPath,sessionId,const DeepCollectionEquality().hash(_terminals),activeTerminalId,isLoading,isOpening,failureKind,errorMessage,ctrlMode,altMode);
}

@override
String toString() {
    return 'TerminalState(projectPath: $projectPath, sessionId: $sessionId, terminals: $terminals, activeTerminalId: $activeTerminalId, isLoading: $isLoading, isOpening: $isOpening, failureKind: $failureKind, errorMessage: $errorMessage, ctrlMode: $ctrlMode, altMode: $altMode)';
}


}

/// @nodoc
abstract mixin class _$TerminalStateCopyWith<$Res> implements $TerminalStateCopyWith<$Res> {
  factory _$TerminalStateCopyWith(_TerminalState value, $Res Function(_TerminalState) _then) = __$TerminalStateCopyWithImpl;
@override @useResult
$Res call({
 String? projectPath, String? sessionId, List<TerminalSummary> terminals, String? activeTerminalId, bool isLoading, bool isOpening, TerminalFailureKind? failureKind, String? errorMessage, TerminalModifierMode ctrlMode, TerminalModifierMode altMode
});




}
/// @nodoc
class __$TerminalStateCopyWithImpl<$Res>
    implements _$TerminalStateCopyWith<$Res> {
  __$TerminalStateCopyWithImpl(this._self, this._then);

  final _TerminalState _self;
  final $Res Function(_TerminalState) _then;

/// Create a copy of TerminalState
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? projectPath = freezed,Object? sessionId = freezed,Object? terminals = null,Object? activeTerminalId = freezed,Object? isLoading = null,Object? isOpening = null,Object? failureKind = freezed,Object? errorMessage = freezed,Object? ctrlMode = null,Object? altMode = null,}) {
  return _then(_TerminalState(
projectPath: freezed == projectPath ? _self.projectPath : projectPath // ignore: cast_nullable_to_non_nullable
as String?,sessionId: freezed == sessionId ? _self.sessionId : sessionId // ignore: cast_nullable_to_non_nullable
as String?,terminals: null == terminals ? _self._terminals : terminals // ignore: cast_nullable_to_non_nullable
as List<TerminalSummary>,activeTerminalId: freezed == activeTerminalId ? _self.activeTerminalId : activeTerminalId // ignore: cast_nullable_to_non_nullable
as String?,isLoading: null == isLoading ? _self.isLoading : isLoading // ignore: cast_nullable_to_non_nullable
as bool,isOpening: null == isOpening ? _self.isOpening : isOpening // ignore: cast_nullable_to_non_nullable
as bool,failureKind: freezed == failureKind ? _self.failureKind : failureKind // ignore: cast_nullable_to_non_nullable
as TerminalFailureKind?,errorMessage: freezed == errorMessage ? _self.errorMessage : errorMessage // ignore: cast_nullable_to_non_nullable
as String?,ctrlMode: null == ctrlMode ? _self.ctrlMode : ctrlMode // ignore: cast_nullable_to_non_nullable
as TerminalModifierMode,altMode: null == altMode ? _self.altMode : altMode // ignore: cast_nullable_to_non_nullable
as TerminalModifierMode,
  ));
}


}

// dart format on
