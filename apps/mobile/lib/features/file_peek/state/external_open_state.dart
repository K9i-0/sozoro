import 'package:freezed_annotation/freezed_annotation.dart';

part 'external_open_state.freezed.dart';

@freezed
abstract class ExternalOpenState with _$ExternalOpenState {
  const factory ExternalOpenState({
    @Default(false) bool busy,
    String? errorCode,
  }) = _ExternalOpenState;
}
