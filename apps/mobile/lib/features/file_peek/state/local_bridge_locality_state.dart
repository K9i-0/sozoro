import 'package:freezed_annotation/freezed_annotation.dart';

part 'local_bridge_locality_state.freezed.dart';

enum LocalBridgeLocality { unknown, checking, localMac, remote, unsupported }

@freezed
abstract class LocalBridgeLocalityState with _$LocalBridgeLocalityState {
  const factory LocalBridgeLocalityState({
    @Default(LocalBridgeLocality.unknown) LocalBridgeLocality locality,
    int? checkedEpoch,
  }) = _LocalBridgeLocalityState;
}
