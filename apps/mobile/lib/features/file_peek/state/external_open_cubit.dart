import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../services/bridge_service.dart';
import '../local_file_actions.dart';
import 'external_open_state.dart';

class ExternalOpenCubit extends Cubit<ExternalOpenState> {
  final BridgeService bridge;
  final Duration timeout;
  Completer<String?>? _response;
  Future<void>? _operation;

  ExternalOpenCubit(this.bridge, {this.timeout = const Duration(seconds: 10)})
    : super(const ExternalOpenState());

  Future<void> open(String projectPath, String filePath) {
    if (isClosed || state.busy) return Future.value();
    return _operation = _open(projectPath, filePath);
  }

  Future<void> _open(String projectPath, String filePath) async {
    emit(const ExternalOpenState(busy: true));
    final response = _response = Completer<String?>();
    final errorCode = await openFileLocally(
      bridge: bridge,
      projectPath: projectPath,
      filePath: filePath,
      timeout: timeout,
      cancelCompleter: response,
    );
    _response = null;
    if (!isClosed) emit(ExternalOpenState(errorCode: errorCode));
  }

  @override
  Future<void> close() async {
    final response = _response;
    if (response != null && !response.isCompleted) {
      response.complete('cancelled');
    }
    await super.close();
    await _operation;
  }
}
