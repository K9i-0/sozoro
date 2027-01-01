import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../models/messages.dart';
import '../../../widgets/app_spinner.dart';
import '../state/chat_session_cubit.dart';
import '../state/older_history.dart';
import 'context_compaction_card.dart';

/// What the user's scrolling says about the history they want to see.
///
/// Loading a page can drop another one. When a filter hides most messages both
/// can be on screen. So that they do not take turns, each loads by itself only
/// once until the user scrolls again.
class HistoryScroll extends ChangeNotifier {
  bool _toNewest = false;
  final _reloaded = <int>{};

  void moved({required bool toNewest}) {
    if (_reloaded.isEmpty && _toNewest == toNewest) return;
    _toNewest = toNewest;
    _reloaded.clear();
    notifyListeners();
  }
}

/// Stands for messages that are not loaded: all the older ones at the top of
/// the chat, or one [dropped] message.
///
/// The list only builds it shortly before it is on screen, which is when it
/// loads them.
class OlderHistoryRow extends StatefulWidget {
  const OlderHistoryRow({
    super.key,
    this.dropped,
    required this.scroll,
    required this.onOpenTranscript,
  });

  final DroppedHistoryRowMessage? dropped;
  final HistoryScroll scroll;

  /// Shows the whole conversation on a screen of its own.
  final VoidCallback onOpenTranscript;

  @override
  State<OlderHistoryRow> createState() => _OlderHistoryRowState();
}

class _OlderHistoryRowState extends State<OlderHistoryRow> {
  @override
  void initState() {
    super.initState();
    widget.scroll.addListener(_loadSoon);
    _loadSoon();
  }

  @override
  void didUpdateWidget(OlderHistoryRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scroll != widget.scroll) {
      oldWidget.scroll.removeListener(_loadSoon);
      widget.scroll.addListener(_loadSoon);
    }
    // Still here after a page was added: the filter hides most of its rows.
    _loadSoon();
  }

  @override
  void dispose() {
    widget.scroll.removeListener(_loadSoon);
    super.dispose();
  }

  void _loadSoon() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final scroll = widget.scroll;
      final status = context.read<ChatSessionCubit>().state.olderHistory.status;
      if (status != OlderHistoryStatus.idle) return;
      if (widget.dropped case final row?) {
        if (scroll._reloaded.add(row.pageStart)) _load();
      } else if (!scroll._toNewest) {
        _load();
      }
    });
  }

  void _load() {
    final cubit = context.read<ChatSessionCubit>();
    if (widget.dropped case final row?) {
      cubit.reloadOlderHistory(row.pageStart);
    } else {
      cubit.loadOlderHistory();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final (status, canLoad) = context.select(
      (ChatSessionCubit cubit) =>
          (cubit.state.olderHistory.status, cubit.pagesOlderHistory),
    );
    final dropped = widget.dropped;
    if (dropped == null &&
        (!canLoad || status == OlderHistoryStatus.separate)) {
      return OlderHistoryCard(onOpenTranscript: widget.onOpenTranscript);
    }
    // Nothing loads by itself after a failure, so a dropped row offers it.
    final failed =
        status == OlderHistoryStatus.failedOlder ||
        dropped != null && status == OlderHistoryStatus.failedReload;
    final loading = dropped == null
        ? status == OlderHistoryStatus.loadingOlder
        : status == OlderHistoryStatus.reloading ||
              !widget.scroll._reloaded.contains(dropped.pageStart);
    return SizedBox(
      height: 48,
      child: dropped != null && !dropped.showsProgress
          ? null
          : Center(
              child: loading && !failed
                  ? const AppSpinner(size: 18, strokeWidth: 2)
                  : TextButton.icon(
                      key: const ValueKey('load_older_history'),
                      onPressed: _load,
                      icon: Icon(failed ? Icons.refresh : Icons.expand_less),
                      label: Text(
                        failed ? l.transcriptLoadFailed : l.transcriptLoadOlder,
                      ),
                    ),
            ),
    );
  }
}
