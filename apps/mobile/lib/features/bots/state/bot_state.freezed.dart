// GENERATED CODE - DO NOT MODIFY BY HAND
// coverage:ignore-file
// ignore_for_file: type=lint, type=warning, deprecated_member_use, deprecated_member_use_from_same_package
// ignore_for_file: unused_element, deprecated_member_use, deprecated_member_use_from_same_package, use_function_type_syntax_for_parameters, unnecessary_const, avoid_init_to_null, invalid_override_different_default_values_named, prefer_expression_function_bodies, annotate_overrides, invalid_annotation_target, unnecessary_question_mark

part of 'bot_state.dart';

// **************************************************************************
// FreezedGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// dart format off
T _$identity<T>(T value) => value;
/// @nodoc
mixin _$BotState {

 BotDisplay get display; bool get botsFirst; bool get botsSelected; bool get supported; bool get checkingSupport;/// Keep the last snapshot on screen until the same Bridge supplies a
/// fresh list and the details of the open conversations.
 bool get restoring; bool get canCall; bool get canWatch; bool get canAutoCloseWorkers; bool get canSetEffort; bool get canSetPersona; bool get canSchedule; bool get canAutoDelegate; bool get canResume; bool get canConfigurePermissions;/// The Bridge runs Claude workers. It also offers the shared worker
/// settings while its bots are off or hidden on this device.
 bool get canUseClaudeWorkers;/// The Bridge runs Copilot as a worker and as the bot itself.
 bool get canUseCopilot; BotWorkerDefaults? get workerDefaults; bool get loaded; List<BotProfile> get bots; List<BotProject> get projects; Map<String, BotThread> get threads; BotCallState? get activeCall; String? get error; String? get callError;
/// Create a copy of BotState
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$BotStateCopyWith<BotState> get copyWith => _$BotStateCopyWithImpl<BotState>(this as BotState, _$identity);



@override
bool operator ==(Object other) {
  final _this = this as BotState;
  return identical(this, other) || (other.runtimeType == runtimeType&&other is BotState&&(identical(other.display, _this.display) || other.display == _this.display)&&(identical(other.botsFirst, _this.botsFirst) || other.botsFirst == _this.botsFirst)&&(identical(other.botsSelected, _this.botsSelected) || other.botsSelected == _this.botsSelected)&&(identical(other.supported, _this.supported) || other.supported == _this.supported)&&(identical(other.checkingSupport, _this.checkingSupport) || other.checkingSupport == _this.checkingSupport)&&(identical(other.restoring, _this.restoring) || other.restoring == _this.restoring)&&(identical(other.canCall, _this.canCall) || other.canCall == _this.canCall)&&(identical(other.canWatch, _this.canWatch) || other.canWatch == _this.canWatch)&&(identical(other.canAutoCloseWorkers, _this.canAutoCloseWorkers) || other.canAutoCloseWorkers == _this.canAutoCloseWorkers)&&(identical(other.canSetEffort, _this.canSetEffort) || other.canSetEffort == _this.canSetEffort)&&(identical(other.canSetPersona, _this.canSetPersona) || other.canSetPersona == _this.canSetPersona)&&(identical(other.canSchedule, _this.canSchedule) || other.canSchedule == _this.canSchedule)&&(identical(other.canAutoDelegate, _this.canAutoDelegate) || other.canAutoDelegate == _this.canAutoDelegate)&&(identical(other.canResume, _this.canResume) || other.canResume == _this.canResume)&&(identical(other.canConfigurePermissions, _this.canConfigurePermissions) || other.canConfigurePermissions == _this.canConfigurePermissions)&&(identical(other.canUseClaudeWorkers, _this.canUseClaudeWorkers) || other.canUseClaudeWorkers == _this.canUseClaudeWorkers)&&(identical(other.canUseCopilot, _this.canUseCopilot) || other.canUseCopilot == _this.canUseCopilot)&&(identical(other.workerDefaults, _this.workerDefaults) || other.workerDefaults == _this.workerDefaults)&&(identical(other.loaded, _this.loaded) || other.loaded == _this.loaded)&&const DeepCollectionEquality().equals(other.bots, _this.bots)&&const DeepCollectionEquality().equals(other.projects, _this.projects)&&const DeepCollectionEquality().equals(other.threads, _this.threads)&&(identical(other.activeCall, _this.activeCall) || other.activeCall == _this.activeCall)&&(identical(other.error, _this.error) || other.error == _this.error)&&(identical(other.callError, _this.callError) || other.callError == _this.callError));
}


@override
int get hashCode {
  final _this = this as BotState;
  return Object.hashAll([runtimeType,_this.display,_this.botsFirst,_this.botsSelected,_this.supported,_this.checkingSupport,_this.restoring,_this.canCall,_this.canWatch,_this.canAutoCloseWorkers,_this.canSetEffort,_this.canSetPersona,_this.canSchedule,_this.canAutoDelegate,_this.canResume,_this.canConfigurePermissions,_this.canUseClaudeWorkers,_this.canUseCopilot,_this.workerDefaults,_this.loaded,const DeepCollectionEquality().hash(_this.bots),const DeepCollectionEquality().hash(_this.projects),const DeepCollectionEquality().hash(_this.threads),_this.activeCall,_this.error,_this.callError]);
}

@override
String toString() {
  final _this = this as BotState;
  return 'BotState(display: ${_this.display}, botsFirst: ${_this.botsFirst}, botsSelected: ${_this.botsSelected}, supported: ${_this.supported}, checkingSupport: ${_this.checkingSupport}, restoring: ${_this.restoring}, canCall: ${_this.canCall}, canWatch: ${_this.canWatch}, canAutoCloseWorkers: ${_this.canAutoCloseWorkers}, canSetEffort: ${_this.canSetEffort}, canSetPersona: ${_this.canSetPersona}, canSchedule: ${_this.canSchedule}, canAutoDelegate: ${_this.canAutoDelegate}, canResume: ${_this.canResume}, canConfigurePermissions: ${_this.canConfigurePermissions}, canUseClaudeWorkers: ${_this.canUseClaudeWorkers}, canUseCopilot: ${_this.canUseCopilot}, workerDefaults: ${_this.workerDefaults}, loaded: ${_this.loaded}, bots: ${_this.bots}, projects: ${_this.projects}, threads: ${_this.threads}, activeCall: ${_this.activeCall}, error: ${_this.error}, callError: ${_this.callError})';
}


}

/// @nodoc
abstract mixin class $BotStateCopyWith<$Res>  {
  factory $BotStateCopyWith(BotState value, $Res Function(BotState) _then) = _$BotStateCopyWithImpl;
@useResult
$Res call({
 BotDisplay display, bool botsFirst, bool botsSelected, bool supported, bool checkingSupport, bool restoring, bool canCall, bool canWatch, bool canAutoCloseWorkers, bool canSetEffort, bool canSetPersona, bool canSchedule, bool canAutoDelegate, bool canResume, bool canConfigurePermissions, bool canUseClaudeWorkers, bool canUseCopilot, BotWorkerDefaults? workerDefaults, bool loaded, List<BotProfile> bots, List<BotProject> projects, Map<String, BotThread> threads, BotCallState? activeCall, String? error, String? callError
});


$BotCallStateCopyWith<$Res>? get activeCall;

}
/// @nodoc
class _$BotStateCopyWithImpl<$Res>
    implements $BotStateCopyWith<$Res> {
  _$BotStateCopyWithImpl(this._self, this._then);

  final BotState _self;
  final $Res Function(BotState) _then;

/// Create a copy of BotState
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') @override $Res call({Object? display = null,Object? botsFirst = null,Object? botsSelected = null,Object? supported = null,Object? checkingSupport = null,Object? restoring = null,Object? canCall = null,Object? canWatch = null,Object? canAutoCloseWorkers = null,Object? canSetEffort = null,Object? canSetPersona = null,Object? canSchedule = null,Object? canAutoDelegate = null,Object? canResume = null,Object? canConfigurePermissions = null,Object? canUseClaudeWorkers = null,Object? canUseCopilot = null,Object? workerDefaults = freezed,Object? loaded = null,Object? bots = null,Object? projects = null,Object? threads = null,Object? activeCall = freezed,Object? error = freezed,Object? callError = freezed,}) {
  return _then(BotState(
display: null == display ? _self.display : display // ignore: cast_nullable_to_non_nullable
as BotDisplay,botsFirst: null == botsFirst ? _self.botsFirst : botsFirst // ignore: cast_nullable_to_non_nullable
as bool,botsSelected: null == botsSelected ? _self.botsSelected : botsSelected // ignore: cast_nullable_to_non_nullable
as bool,supported: null == supported ? _self.supported : supported // ignore: cast_nullable_to_non_nullable
as bool,checkingSupport: null == checkingSupport ? _self.checkingSupport : checkingSupport // ignore: cast_nullable_to_non_nullable
as bool,restoring: null == restoring ? _self.restoring : restoring // ignore: cast_nullable_to_non_nullable
as bool,canCall: null == canCall ? _self.canCall : canCall // ignore: cast_nullable_to_non_nullable
as bool,canWatch: null == canWatch ? _self.canWatch : canWatch // ignore: cast_nullable_to_non_nullable
as bool,canAutoCloseWorkers: null == canAutoCloseWorkers ? _self.canAutoCloseWorkers : canAutoCloseWorkers // ignore: cast_nullable_to_non_nullable
as bool,canSetEffort: null == canSetEffort ? _self.canSetEffort : canSetEffort // ignore: cast_nullable_to_non_nullable
as bool,canSetPersona: null == canSetPersona ? _self.canSetPersona : canSetPersona // ignore: cast_nullable_to_non_nullable
as bool,canSchedule: null == canSchedule ? _self.canSchedule : canSchedule // ignore: cast_nullable_to_non_nullable
as bool,canAutoDelegate: null == canAutoDelegate ? _self.canAutoDelegate : canAutoDelegate // ignore: cast_nullable_to_non_nullable
as bool,canResume: null == canResume ? _self.canResume : canResume // ignore: cast_nullable_to_non_nullable
as bool,canConfigurePermissions: null == canConfigurePermissions ? _self.canConfigurePermissions : canConfigurePermissions // ignore: cast_nullable_to_non_nullable
as bool,canUseClaudeWorkers: null == canUseClaudeWorkers ? _self.canUseClaudeWorkers : canUseClaudeWorkers // ignore: cast_nullable_to_non_nullable
as bool,canUseCopilot: null == canUseCopilot ? _self.canUseCopilot : canUseCopilot // ignore: cast_nullable_to_non_nullable
as bool,workerDefaults: freezed == workerDefaults ? _self.workerDefaults : workerDefaults // ignore: cast_nullable_to_non_nullable
as BotWorkerDefaults?,loaded: null == loaded ? _self.loaded : loaded // ignore: cast_nullable_to_non_nullable
as bool,bots: null == bots ? _self.bots : bots // ignore: cast_nullable_to_non_nullable
as List<BotProfile>,projects: null == projects ? _self.projects : projects // ignore: cast_nullable_to_non_nullable
as List<BotProject>,threads: null == threads ? _self.threads : threads // ignore: cast_nullable_to_non_nullable
as Map<String, BotThread>,activeCall: freezed == activeCall ? _self.activeCall : activeCall // ignore: cast_nullable_to_non_nullable
as BotCallState?,error: freezed == error ? _self.error : error // ignore: cast_nullable_to_non_nullable
as String?,callError: freezed == callError ? _self.callError : callError // ignore: cast_nullable_to_non_nullable
as String?,
  ));
}
/// Create a copy of BotState
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$BotCallStateCopyWith<$Res>? get activeCall {
    if (_self.activeCall == null) {
    return null;
  }

  return $BotCallStateCopyWith<$Res>(_self.activeCall!, (value) {
    return _then(_self.copyWith(activeCall: value));
  });
}
}


/// Adds pattern-matching-related methods to [BotState].
extension BotStatePatterns on BotState {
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

@optionalTypeArgs TResult maybeMap<TResult extends Object?>(TResult Function( _BotState value)?  $default,{required TResult orElse(),}){
final _that = this;
switch (_that) {
case _BotState() when $default != null:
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

@optionalTypeArgs TResult map<TResult extends Object?>(TResult Function( _BotState value)  $default,){
final _that = this;
switch (_that) {
case _BotState():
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

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>(TResult? Function( _BotState value)?  $default,){
final _that = this;
switch (_that) {
case _BotState() when $default != null:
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

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>(TResult Function( BotDisplay display,  bool botsFirst,  bool botsSelected,  bool supported,  bool checkingSupport,  bool restoring,  bool canCall,  bool canWatch,  bool canAutoCloseWorkers,  bool canSetEffort,  bool canSetPersona,  bool canSchedule,  bool canAutoDelegate,  bool canResume,  bool canConfigurePermissions,  bool canUseClaudeWorkers,  bool canUseCopilot,  BotWorkerDefaults? workerDefaults,  bool loaded,  List<BotProfile> bots,  List<BotProject> projects,  Map<String, BotThread> threads,  BotCallState? activeCall,  String? error,  String? callError)?  $default,{required TResult orElse(),}) {final _that = this;
switch (_that) {
case _BotState() when $default != null:
return $default(_that.display,_that.botsFirst,_that.botsSelected,_that.supported,_that.checkingSupport,_that.restoring,_that.canCall,_that.canWatch,_that.canAutoCloseWorkers,_that.canSetEffort,_that.canSetPersona,_that.canSchedule,_that.canAutoDelegate,_that.canResume,_that.canConfigurePermissions,_that.canUseClaudeWorkers,_that.canUseCopilot,_that.workerDefaults,_that.loaded,_that.bots,_that.projects,_that.threads,_that.activeCall,_that.error,_that.callError);case _:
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

@optionalTypeArgs TResult when<TResult extends Object?>(TResult Function( BotDisplay display,  bool botsFirst,  bool botsSelected,  bool supported,  bool checkingSupport,  bool restoring,  bool canCall,  bool canWatch,  bool canAutoCloseWorkers,  bool canSetEffort,  bool canSetPersona,  bool canSchedule,  bool canAutoDelegate,  bool canResume,  bool canConfigurePermissions,  bool canUseClaudeWorkers,  bool canUseCopilot,  BotWorkerDefaults? workerDefaults,  bool loaded,  List<BotProfile> bots,  List<BotProject> projects,  Map<String, BotThread> threads,  BotCallState? activeCall,  String? error,  String? callError)  $default,) {final _that = this;
switch (_that) {
case _BotState():
return $default(_that.display,_that.botsFirst,_that.botsSelected,_that.supported,_that.checkingSupport,_that.restoring,_that.canCall,_that.canWatch,_that.canAutoCloseWorkers,_that.canSetEffort,_that.canSetPersona,_that.canSchedule,_that.canAutoDelegate,_that.canResume,_that.canConfigurePermissions,_that.canUseClaudeWorkers,_that.canUseCopilot,_that.workerDefaults,_that.loaded,_that.bots,_that.projects,_that.threads,_that.activeCall,_that.error,_that.callError);case _:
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

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>(TResult? Function( BotDisplay display,  bool botsFirst,  bool botsSelected,  bool supported,  bool checkingSupport,  bool restoring,  bool canCall,  bool canWatch,  bool canAutoCloseWorkers,  bool canSetEffort,  bool canSetPersona,  bool canSchedule,  bool canAutoDelegate,  bool canResume,  bool canConfigurePermissions,  bool canUseClaudeWorkers,  bool canUseCopilot,  BotWorkerDefaults? workerDefaults,  bool loaded,  List<BotProfile> bots,  List<BotProject> projects,  Map<String, BotThread> threads,  BotCallState? activeCall,  String? error,  String? callError)?  $default,) {final _that = this;
switch (_that) {
case _BotState() when $default != null:
return $default(_that.display,_that.botsFirst,_that.botsSelected,_that.supported,_that.checkingSupport,_that.restoring,_that.canCall,_that.canWatch,_that.canAutoCloseWorkers,_that.canSetEffort,_that.canSetPersona,_that.canSchedule,_that.canAutoDelegate,_that.canResume,_that.canConfigurePermissions,_that.canUseClaudeWorkers,_that.canUseCopilot,_that.workerDefaults,_that.loaded,_that.bots,_that.projects,_that.threads,_that.activeCall,_that.error,_that.callError);case _:
  return null;

}
}

}

/// @nodoc


class _BotState extends BotState {
  const _BotState({this.display = BotDisplay.hidden, this.botsFirst = false, this.botsSelected = false, this.supported = false, this.checkingSupport = false, this.restoring = false, this.canCall = false, this.canWatch = false, this.canAutoCloseWorkers = false, this.canSetEffort = false, this.canSetPersona = false, this.canSchedule = false, this.canAutoDelegate = false, this.canResume = false, this.canConfigurePermissions = false, this.canUseClaudeWorkers = false, this.canUseCopilot = false, this.workerDefaults, this.loaded = false,  List<BotProfile> bots = const <BotProfile>[],  List<BotProject> projects = const <BotProject>[],  Map<String, BotThread> threads = const <String, BotThread>{}, this.activeCall, this.error, this.callError}): _bots = bots,_projects = projects,_threads = threads,super._();
  

@override@JsonKey() final  BotDisplay display;
@override@JsonKey() final  bool botsFirst;
@override@JsonKey() final  bool botsSelected;
@override@JsonKey() final  bool supported;
@override@JsonKey() final  bool checkingSupport;
/// Keep the last snapshot on screen until the same Bridge supplies a
/// fresh list and the details of the open conversations.
@override@JsonKey() final  bool restoring;
@override@JsonKey() final  bool canCall;
@override@JsonKey() final  bool canWatch;
@override@JsonKey() final  bool canAutoCloseWorkers;
@override@JsonKey() final  bool canSetEffort;
@override@JsonKey() final  bool canSetPersona;
@override@JsonKey() final  bool canSchedule;
@override@JsonKey() final  bool canAutoDelegate;
@override@JsonKey() final  bool canResume;
@override@JsonKey() final  bool canConfigurePermissions;
/// The Bridge runs Claude workers. It also offers the shared worker
/// settings while its bots are off or hidden on this device.
@override@JsonKey() final  bool canUseClaudeWorkers;
/// The Bridge runs Copilot as a worker and as the bot itself.
@override@JsonKey() final  bool canUseCopilot;
@override final  BotWorkerDefaults? workerDefaults;
@override@JsonKey() final  bool loaded;
 final  List<BotProfile> _bots;
@override@JsonKey() List<BotProfile> get bots {
  if (_bots is EqualUnmodifiableListView) return _bots;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_bots);
}

 final  List<BotProject> _projects;
@override@JsonKey() List<BotProject> get projects {
  if (_projects is EqualUnmodifiableListView) return _projects;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_projects);
}

 final  Map<String, BotThread> _threads;
@override@JsonKey() Map<String, BotThread> get threads {
  if (_threads is EqualUnmodifiableMapView) return _threads;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableMapView(_threads);
}

@override final  BotCallState? activeCall;
@override final  String? error;
@override final  String? callError;

/// Create a copy of BotState
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
_$BotStateCopyWith<_BotState> get copyWith => __$BotStateCopyWithImpl<_BotState>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is _BotState&&(identical(other.display, display) || other.display == display)&&(identical(other.botsFirst, botsFirst) || other.botsFirst == botsFirst)&&(identical(other.botsSelected, botsSelected) || other.botsSelected == botsSelected)&&(identical(other.supported, supported) || other.supported == supported)&&(identical(other.checkingSupport, checkingSupport) || other.checkingSupport == checkingSupport)&&(identical(other.restoring, restoring) || other.restoring == restoring)&&(identical(other.canCall, canCall) || other.canCall == canCall)&&(identical(other.canWatch, canWatch) || other.canWatch == canWatch)&&(identical(other.canAutoCloseWorkers, canAutoCloseWorkers) || other.canAutoCloseWorkers == canAutoCloseWorkers)&&(identical(other.canSetEffort, canSetEffort) || other.canSetEffort == canSetEffort)&&(identical(other.canSetPersona, canSetPersona) || other.canSetPersona == canSetPersona)&&(identical(other.canSchedule, canSchedule) || other.canSchedule == canSchedule)&&(identical(other.canAutoDelegate, canAutoDelegate) || other.canAutoDelegate == canAutoDelegate)&&(identical(other.canResume, canResume) || other.canResume == canResume)&&(identical(other.canConfigurePermissions, canConfigurePermissions) || other.canConfigurePermissions == canConfigurePermissions)&&(identical(other.canUseClaudeWorkers, canUseClaudeWorkers) || other.canUseClaudeWorkers == canUseClaudeWorkers)&&(identical(other.canUseCopilot, canUseCopilot) || other.canUseCopilot == canUseCopilot)&&(identical(other.workerDefaults, workerDefaults) || other.workerDefaults == workerDefaults)&&(identical(other.loaded, loaded) || other.loaded == loaded)&&const DeepCollectionEquality().equals(other.bots, _bots)&&const DeepCollectionEquality().equals(other.projects, _projects)&&const DeepCollectionEquality().equals(other.threads, _threads)&&(identical(other.activeCall, activeCall) || other.activeCall == activeCall)&&(identical(other.error, error) || other.error == error)&&(identical(other.callError, callError) || other.callError == callError));
}


@override
int get hashCode {
    return Object.hashAll([runtimeType,display,botsFirst,botsSelected,supported,checkingSupport,restoring,canCall,canWatch,canAutoCloseWorkers,canSetEffort,canSetPersona,canSchedule,canAutoDelegate,canResume,canConfigurePermissions,canUseClaudeWorkers,canUseCopilot,workerDefaults,loaded,const DeepCollectionEquality().hash(_bots),const DeepCollectionEquality().hash(_projects),const DeepCollectionEquality().hash(_threads),activeCall,error,callError]);
}

@override
String toString() {
    return 'BotState(display: $display, botsFirst: $botsFirst, botsSelected: $botsSelected, supported: $supported, checkingSupport: $checkingSupport, restoring: $restoring, canCall: $canCall, canWatch: $canWatch, canAutoCloseWorkers: $canAutoCloseWorkers, canSetEffort: $canSetEffort, canSetPersona: $canSetPersona, canSchedule: $canSchedule, canAutoDelegate: $canAutoDelegate, canResume: $canResume, canConfigurePermissions: $canConfigurePermissions, canUseClaudeWorkers: $canUseClaudeWorkers, canUseCopilot: $canUseCopilot, workerDefaults: $workerDefaults, loaded: $loaded, bots: $bots, projects: $projects, threads: $threads, activeCall: $activeCall, error: $error, callError: $callError)';
}


}

/// @nodoc
abstract mixin class _$BotStateCopyWith<$Res> implements $BotStateCopyWith<$Res> {
  factory _$BotStateCopyWith(_BotState value, $Res Function(_BotState) _then) = __$BotStateCopyWithImpl;
@override @useResult
$Res call({
 BotDisplay display, bool botsFirst, bool botsSelected, bool supported, bool checkingSupport, bool restoring, bool canCall, bool canWatch, bool canAutoCloseWorkers, bool canSetEffort, bool canSetPersona, bool canSchedule, bool canAutoDelegate, bool canResume, bool canConfigurePermissions, bool canUseClaudeWorkers, bool canUseCopilot, BotWorkerDefaults? workerDefaults, bool loaded, List<BotProfile> bots, List<BotProject> projects, Map<String, BotThread> threads, BotCallState? activeCall, String? error, String? callError
});


@override $BotCallStateCopyWith<$Res>? get activeCall;

}
/// @nodoc
class __$BotStateCopyWithImpl<$Res>
    implements _$BotStateCopyWith<$Res> {
  __$BotStateCopyWithImpl(this._self, this._then);

  final _BotState _self;
  final $Res Function(_BotState) _then;

/// Create a copy of BotState
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? display = null,Object? botsFirst = null,Object? botsSelected = null,Object? supported = null,Object? checkingSupport = null,Object? restoring = null,Object? canCall = null,Object? canWatch = null,Object? canAutoCloseWorkers = null,Object? canSetEffort = null,Object? canSetPersona = null,Object? canSchedule = null,Object? canAutoDelegate = null,Object? canResume = null,Object? canConfigurePermissions = null,Object? canUseClaudeWorkers = null,Object? canUseCopilot = null,Object? workerDefaults = freezed,Object? loaded = null,Object? bots = null,Object? projects = null,Object? threads = null,Object? activeCall = freezed,Object? error = freezed,Object? callError = freezed,}) {
  return _then(_BotState(
display: null == display ? _self.display : display // ignore: cast_nullable_to_non_nullable
as BotDisplay,botsFirst: null == botsFirst ? _self.botsFirst : botsFirst // ignore: cast_nullable_to_non_nullable
as bool,botsSelected: null == botsSelected ? _self.botsSelected : botsSelected // ignore: cast_nullable_to_non_nullable
as bool,supported: null == supported ? _self.supported : supported // ignore: cast_nullable_to_non_nullable
as bool,checkingSupport: null == checkingSupport ? _self.checkingSupport : checkingSupport // ignore: cast_nullable_to_non_nullable
as bool,restoring: null == restoring ? _self.restoring : restoring // ignore: cast_nullable_to_non_nullable
as bool,canCall: null == canCall ? _self.canCall : canCall // ignore: cast_nullable_to_non_nullable
as bool,canWatch: null == canWatch ? _self.canWatch : canWatch // ignore: cast_nullable_to_non_nullable
as bool,canAutoCloseWorkers: null == canAutoCloseWorkers ? _self.canAutoCloseWorkers : canAutoCloseWorkers // ignore: cast_nullable_to_non_nullable
as bool,canSetEffort: null == canSetEffort ? _self.canSetEffort : canSetEffort // ignore: cast_nullable_to_non_nullable
as bool,canSetPersona: null == canSetPersona ? _self.canSetPersona : canSetPersona // ignore: cast_nullable_to_non_nullable
as bool,canSchedule: null == canSchedule ? _self.canSchedule : canSchedule // ignore: cast_nullable_to_non_nullable
as bool,canAutoDelegate: null == canAutoDelegate ? _self.canAutoDelegate : canAutoDelegate // ignore: cast_nullable_to_non_nullable
as bool,canResume: null == canResume ? _self.canResume : canResume // ignore: cast_nullable_to_non_nullable
as bool,canConfigurePermissions: null == canConfigurePermissions ? _self.canConfigurePermissions : canConfigurePermissions // ignore: cast_nullable_to_non_nullable
as bool,canUseClaudeWorkers: null == canUseClaudeWorkers ? _self.canUseClaudeWorkers : canUseClaudeWorkers // ignore: cast_nullable_to_non_nullable
as bool,canUseCopilot: null == canUseCopilot ? _self.canUseCopilot : canUseCopilot // ignore: cast_nullable_to_non_nullable
as bool,workerDefaults: freezed == workerDefaults ? _self.workerDefaults : workerDefaults // ignore: cast_nullable_to_non_nullable
as BotWorkerDefaults?,loaded: null == loaded ? _self.loaded : loaded // ignore: cast_nullable_to_non_nullable
as bool,bots: null == bots ? _self._bots : bots // ignore: cast_nullable_to_non_nullable
as List<BotProfile>,projects: null == projects ? _self._projects : projects // ignore: cast_nullable_to_non_nullable
as List<BotProject>,threads: null == threads ? _self._threads : threads // ignore: cast_nullable_to_non_nullable
as Map<String, BotThread>,activeCall: freezed == activeCall ? _self.activeCall : activeCall // ignore: cast_nullable_to_non_nullable
as BotCallState?,error: freezed == error ? _self.error : error // ignore: cast_nullable_to_non_nullable
as String?,callError: freezed == callError ? _self.callError : callError // ignore: cast_nullable_to_non_nullable
as String?,
  ));
}

/// Create a copy of BotState
/// with the given fields replaced by the non-null parameter values.
@override
@pragma('vm:prefer-inline')
$BotCallStateCopyWith<$Res>? get activeCall {
    if (_self.activeCall == null) {
    return null;
  }

  return $BotCallStateCopyWith<$Res>(_self.activeCall!, (value) {
    return _then(_self.copyWith(activeCall: value));
  });
}
}

/// @nodoc
mixin _$BotCallState {

 String get botId; String get id; List<String> get targets; bool get muted; bool get connected; bool get changing;
/// Create a copy of BotCallState
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$BotCallStateCopyWith<BotCallState> get copyWith => _$BotCallStateCopyWithImpl<BotCallState>(this as BotCallState, _$identity);



@override
bool operator ==(Object other) {
  final _this = this as BotCallState;
  return identical(this, other) || (other.runtimeType == runtimeType&&other is BotCallState&&(identical(other.botId, _this.botId) || other.botId == _this.botId)&&(identical(other.id, _this.id) || other.id == _this.id)&&const DeepCollectionEquality().equals(other.targets, _this.targets)&&(identical(other.muted, _this.muted) || other.muted == _this.muted)&&(identical(other.connected, _this.connected) || other.connected == _this.connected)&&(identical(other.changing, _this.changing) || other.changing == _this.changing));
}


@override
int get hashCode {
  final _this = this as BotCallState;
  return Object.hash(runtimeType,_this.botId,_this.id,const DeepCollectionEquality().hash(_this.targets),_this.muted,_this.connected,_this.changing);
}

@override
String toString() {
  final _this = this as BotCallState;
  return 'BotCallState(botId: ${_this.botId}, id: ${_this.id}, targets: ${_this.targets}, muted: ${_this.muted}, connected: ${_this.connected}, changing: ${_this.changing})';
}


}

/// @nodoc
abstract mixin class $BotCallStateCopyWith<$Res>  {
  factory $BotCallStateCopyWith(BotCallState value, $Res Function(BotCallState) _then) = _$BotCallStateCopyWithImpl;
@useResult
$Res call({
 String botId, String id, List<String> targets, bool muted, bool connected, bool changing
});




}
/// @nodoc
class _$BotCallStateCopyWithImpl<$Res>
    implements $BotCallStateCopyWith<$Res> {
  _$BotCallStateCopyWithImpl(this._self, this._then);

  final BotCallState _self;
  final $Res Function(BotCallState) _then;

/// Create a copy of BotCallState
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') @override $Res call({Object? botId = null,Object? id = null,Object? targets = null,Object? muted = null,Object? connected = null,Object? changing = null,}) {
  return _then(BotCallState(
botId: null == botId ? _self.botId : botId // ignore: cast_nullable_to_non_nullable
as String,id: null == id ? _self.id : id // ignore: cast_nullable_to_non_nullable
as String,targets: null == targets ? _self.targets : targets // ignore: cast_nullable_to_non_nullable
as List<String>,muted: null == muted ? _self.muted : muted // ignore: cast_nullable_to_non_nullable
as bool,connected: null == connected ? _self.connected : connected // ignore: cast_nullable_to_non_nullable
as bool,changing: null == changing ? _self.changing : changing // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}

}


/// Adds pattern-matching-related methods to [BotCallState].
extension BotCallStatePatterns on BotCallState {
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

@optionalTypeArgs TResult maybeMap<TResult extends Object?>(TResult Function( _BotCallState value)?  $default,{required TResult orElse(),}){
final _that = this;
switch (_that) {
case _BotCallState() when $default != null:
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

@optionalTypeArgs TResult map<TResult extends Object?>(TResult Function( _BotCallState value)  $default,){
final _that = this;
switch (_that) {
case _BotCallState():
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

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>(TResult? Function( _BotCallState value)?  $default,){
final _that = this;
switch (_that) {
case _BotCallState() when $default != null:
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

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>(TResult Function( String botId,  String id,  List<String> targets,  bool muted,  bool connected,  bool changing)?  $default,{required TResult orElse(),}) {final _that = this;
switch (_that) {
case _BotCallState() when $default != null:
return $default(_that.botId,_that.id,_that.targets,_that.muted,_that.connected,_that.changing);case _:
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

@optionalTypeArgs TResult when<TResult extends Object?>(TResult Function( String botId,  String id,  List<String> targets,  bool muted,  bool connected,  bool changing)  $default,) {final _that = this;
switch (_that) {
case _BotCallState():
return $default(_that.botId,_that.id,_that.targets,_that.muted,_that.connected,_that.changing);case _:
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

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>(TResult? Function( String botId,  String id,  List<String> targets,  bool muted,  bool connected,  bool changing)?  $default,) {final _that = this;
switch (_that) {
case _BotCallState() when $default != null:
return $default(_that.botId,_that.id,_that.targets,_that.muted,_that.connected,_that.changing);case _:
  return null;

}
}

}

/// @nodoc


class _BotCallState implements BotCallState {
  const _BotCallState({required this.botId, required this.id,  List<String> targets = const <String>[], this.muted = false, this.connected = false, this.changing = false}): _targets = targets;
  

@override final  String botId;
@override final  String id;
 final  List<String> _targets;
@override@JsonKey() List<String> get targets {
  if (_targets is EqualUnmodifiableListView) return _targets;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_targets);
}

@override@JsonKey() final  bool muted;
@override@JsonKey() final  bool connected;
@override@JsonKey() final  bool changing;

/// Create a copy of BotCallState
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
_$BotCallStateCopyWith<_BotCallState> get copyWith => __$BotCallStateCopyWithImpl<_BotCallState>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is _BotCallState&&(identical(other.botId, botId) || other.botId == botId)&&(identical(other.id, id) || other.id == id)&&const DeepCollectionEquality().equals(other.targets, _targets)&&(identical(other.muted, muted) || other.muted == muted)&&(identical(other.connected, connected) || other.connected == connected)&&(identical(other.changing, changing) || other.changing == changing));
}


@override
int get hashCode {
    return Object.hash(runtimeType,botId,id,const DeepCollectionEquality().hash(_targets),muted,connected,changing);
}

@override
String toString() {
    return 'BotCallState(botId: $botId, id: $id, targets: $targets, muted: $muted, connected: $connected, changing: $changing)';
}


}

/// @nodoc
abstract mixin class _$BotCallStateCopyWith<$Res> implements $BotCallStateCopyWith<$Res> {
  factory _$BotCallStateCopyWith(_BotCallState value, $Res Function(_BotCallState) _then) = __$BotCallStateCopyWithImpl;
@override @useResult
$Res call({
 String botId, String id, List<String> targets, bool muted, bool connected, bool changing
});




}
/// @nodoc
class __$BotCallStateCopyWithImpl<$Res>
    implements _$BotCallStateCopyWith<$Res> {
  __$BotCallStateCopyWithImpl(this._self, this._then);

  final _BotCallState _self;
  final $Res Function(_BotCallState) _then;

/// Create a copy of BotCallState
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? botId = null,Object? id = null,Object? targets = null,Object? muted = null,Object? connected = null,Object? changing = null,}) {
  return _then(_BotCallState(
botId: null == botId ? _self.botId : botId // ignore: cast_nullable_to_non_nullable
as String,id: null == id ? _self.id : id // ignore: cast_nullable_to_non_nullable
as String,targets: null == targets ? _self._targets : targets // ignore: cast_nullable_to_non_nullable
as List<String>,muted: null == muted ? _self.muted : muted // ignore: cast_nullable_to_non_nullable
as bool,connected: null == connected ? _self.connected : connected // ignore: cast_nullable_to_non_nullable
as bool,changing: null == changing ? _self.changing : changing // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

// dart format on
