import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../services/bridge_service.dart';
import '../../widgets/app_toast.dart';
import '../../widgets/markdown/ccpocket_markdown.dart';
import '../file_peek/file_path_syntax.dart';
import '../file_peek/file_peek_sheet.dart';
import 'bot_models.dart';
import 'state/bot_cubit.dart';

/// Both the Bot's summary and the original answer use the worker's checkout.
/// Only an explicit tap requests a local file through the normal Bridge reader.
class BotMarkdown extends HookWidget {
  // Inline code can also name an extensionless file. Plain-text matches in
  // BareFilePathRule need a dot or a slash.
  static final _possiblePath = RegExp(r'`|[./][\w-]');

  const BotMarkdown({
    super.key,
    required this.botId,
    required this.text,
    required this.operation,
  });

  final String botId;
  final String text;
  final BotOperation? operation;

  @override
  Widget build(BuildContext context) {
    final bridge = context.read<BridgeService>();
    final cubit = context.watch<BotCubit>();
    final bot = cubit.state.bot(botId);
    final op = operation;
    final roots = <String>{
      if (op?.worktree case final String path when path.isNotEmpty)
        path
      else if (op != null && op.roots.isNotEmpty)
        ...op.roots
      else if (bot != null)
        for (final project in cubit.state.assigned(bot)) ...project.roots,
    }.where((path) => path.isNotEmpty).toList();
    final sourceBridge = useRef(cubit.bridgeId).value;
    final ready = cubit.state.ready && cubit.bridgeId == sourceBridge;
    final root = ready && _possiblePath.hasMatch(text)
        ? roots.singleOrNull
        : null;
    // Rebuild on project events, but never reuse the previous socket's data
    // if the entire reconnect completes between two frames.
    useStream(
      root == null ? null : bridge.fileListMessagesForProject(root),
      preserveState: false,
    );
    useEffect(() {
      if (root != null && op != null) {
        cubit.ensureReportFiles(botId, op.id, root);
      }
      return null;
    }, [cubit, bridge.connectionEpoch, botId, op, root]);
    final files = root == null
        ? const <String>[]
        : bridge.currentFileListForProject(root);
    return CcpocketMarkdown(
      data: text,
      useChatLinkHandler: true,
      useChatImageBuilder: true,
      knownPathSuffixes: FilePathSyntax.cachedSuffixSet(files),
      onFileTap: (path) => _open(context, bridge, sourceBridge, roots, path),
    );
  }

  Future<void> _open(
    BuildContext context,
    BridgeService bridge,
    String? sourceBridge,
    List<String> roots,
    String path,
  ) async {
    final l = AppLocalizations.of(context);
    if (roots.isEmpty) {
      AppToast.of(context).show(l.botNoProjects);
      return;
    }
    final absolute =
        path.startsWith('/') || RegExp(r'^[A-Za-z]:[\\/]|^\\\\').hasMatch(path);
    final root = absolute || roots.length == 1
        ? roots.first
        : await showDialog<String>(
            context: context,
            builder: (context) => SimpleDialog(
              title: Text(l.botProjects),
              children: [
                for (final root in roots)
                  SimpleDialogOption(
                    onPressed: () => Navigator.pop(context, root),
                    child: Text(root),
                  ),
              ],
            ),
          );
    if (!context.mounted || root == null) return;
    final cubit = context.read<BotCubit>();
    if (!bridge.isConnected ||
        !cubit.state.ready ||
        cubit.bridgeId != sourceBridge) {
      AppToast.of(context).show(l.botDisconnected);
      return;
    }
    await openFilePeek(
      context,
      bridge: bridge,
      projectPath: root,
      filePath: path,
      projectFiles: bridge.currentFileListForProject(root),
    );
  }
}
