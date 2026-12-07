import 'package:flutter/widgets.dart';
import 'package:flutter_hooks/flutter_hooks.dart';

bool _isBackgroundLifecycleState(AppLifecycleState? state) =>
    state == AppLifecycleState.paused ||
    state == AppLifecycleState.hidden ||
    state == AppLifecycleState.detached;

/// Calls [onResume] only on genuine resume from background
/// (paused/hidden/detached),
/// not from inactive (e.g. Android notification shade).
void useAppResumeCallback(
  AppLifecycleState? lifecycleState,
  VoidCallback onResume,
) {
  final wasBackgrounded = useRef(false);
  final onResumeRef = useRef(onResume);
  onResumeRef.value = onResume;

  // Record background transitions synchronously even when Flutter suppresses
  // frame builds while hidden/paused (framesEnabled == false).
  useOnAppLifecycleStateChange((_, state) {
    if (_isBackgroundLifecycleState(state)) {
      wasBackgrounded.value = true;
    } else if (state == AppLifecycleState.resumed && wasBackgrounded.value) {
      wasBackgrounded.value = false;
      onResumeRef.value();
    }
  });

  useEffect(() {
    if (_isBackgroundLifecycleState(lifecycleState)) {
      wasBackgrounded.value = true;
    } else if (lifecycleState == AppLifecycleState.resumed &&
        wasBackgrounded.value) {
      wasBackgrounded.value = false;
      onResumeRef.value();
    }
    return null;
  }, [lifecycleState]);
}
