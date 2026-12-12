import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'bot_client.dart';

abstract interface class BotAudio {
  Future<String> offer();
  Future<void> answer(String sdp);
  void mute(bool muted);
  Future<void> close();
}

/// One WebRTC peer per call. The Bridge exchanges SDP only. The microphone
/// and remote audio remain local to the initiating device.
class BotWebRtcAudio implements BotAudio {
  BotWebRtcAudio(this.onLost);

  final VoidCallback onLost;
  RTCPeerConnection? _peer;
  MediaStream? _local;
  RTCDataChannel? _events;
  RTCVideoRenderer? _webAudio;
  final _connected = Completer<void>();
  bool _closed = false;

  @override
  Future<String> offer() async {
    final MediaStream stream;
    try {
      stream = await navigator.mediaDevices.getUserMedia({
        'audio': {'echoCancellation': true, 'noiseSuppression': true},
        'video': false,
      });
    } catch (_) {
      throw const BotException('microphone');
    }
    if (_closed || stream.getAudioTracks().isEmpty) {
      await _release(stream);
      throw const BotException('microphone');
    }
    _local = stream;
    final peer = await createPeerConnection({
      'iceServers': [],
      'sdpSemantics': 'unified-plan',
    });
    if (_closed) {
      await peer.dispose();
      throw const BotException('call_ended');
    }
    _peer = peer;
    if (kIsWeb) {
      final renderer = RTCVideoRenderer();
      await renderer.initialize();
      if (_closed) {
        await renderer.dispose();
        throw const BotException('call_ended');
      }
      _webAudio = renderer;
      peer.onTrack = (event) {
        if (!_closed && event.streams.isNotEmpty) {
          renderer.srcObject = event.streams.first;
        }
      };
    }
    final ice = Completer<void>();
    peer.onIceGatheringState = (state) {
      if (state == RTCIceGatheringState.RTCIceGatheringStateComplete &&
          !ice.isCompleted) {
        ice.complete();
      }
    };
    peer.onConnectionState = (state) {
      if (_closed) return;
      if (state == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
        if (!_connected.isCompleted) _connected.complete();
      } else if (state == RTCPeerConnectionState.RTCPeerConnectionStateClosed ||
          state == RTCPeerConnectionState.RTCPeerConnectionStateDisconnected ||
          state == RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
        onLost();
      }
    };
    await peer.addTrack(stream.getAudioTracks().first, stream);
    _events = await peer.createDataChannel('oai-events', RTCDataChannelInit());
    await peer.setLocalDescription(await peer.createOffer());
    await ice.future.timeout(const Duration(seconds: 3), onTimeout: () {});
    final local = await peer.getLocalDescription();
    if (_closed || local?.sdp == null) throw const BotException('call_failed');
    return local!.sdp!;
  }

  @override
  Future<void> answer(String sdp) async {
    if (_closed) throw const BotException('call_ended');
    await _peer!.setRemoteDescription(RTCSessionDescription(sdp, 'answer'));
    await _connected.future.timeout(
      const Duration(seconds: 20),
      onTimeout: () => throw const BotException('call_timeout'),
    );
    if (_closed) throw const BotException('call_ended');
  }

  @override
  void mute(bool muted) {
    for (final track in _local?.getAudioTracks() ?? <MediaStreamTrack>[]) {
      track.enabled = !muted;
    }
  }

  Future<void> _release(MediaStream stream) async {
    for (final track in stream.getTracks()) {
      track.enabled = false;
      await track.stop().catchError((_) {});
    }
    await stream.dispose().catchError((_) {});
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    if (!_connected.isCompleted) _connected.complete();
    if (_local case final stream?) await _release(stream);
    await _events?.close().catchError((_) {});
    await _peer?.close().catchError((_) {});
    await _peer?.dispose().catchError((_) {});
    await _webAudio?.dispose().catchError((_) {});
  }
}
