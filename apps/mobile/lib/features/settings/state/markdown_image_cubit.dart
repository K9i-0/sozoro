import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum ImageMode { ask, trusted, disabled }

typedef ImagePolicy = ({ImageMode mode, Set<String> origins});

/// Local user decisions only. Never registered with Bridge settings sync.
class MarkdownImageCubit extends Cubit<ImagePolicy> {
  static const _key = 'markdownImagePolicy.v1';
  final SharedPreferences _prefs;

  MarkdownImageCubit(this._prefs) : super(_read(_prefs));

  static ImagePolicy _read(SharedPreferences prefs) {
    final values = prefs.getStringList(_key) ?? const [];
    return (
      mode: ImageMode.values.asNameMap()[values.firstOrNull] ?? ImageMode.ask,
      origins: Set<String>.unmodifiable(values.skip(1)),
    );
  }

  Future<void> _save(ImageMode mode, Set<String> origins) async {
    emit((mode: mode, origins: Set<String>.unmodifiable(origins)));
    await _prefs.setStringList(_key, [mode.name, ...origins]);
  }

  Future<void> select(ImageMode mode) => _save(mode, state.origins);
  Future<void> revoke(String origin) =>
      _save(state.mode, {...state.origins}..remove(origin));

  Future<void> trust(Uri uri) async {
    if (state.mode == ImageMode.disabled || uri.scheme != 'https') return;
    await _save(ImageMode.trusted, {...state.origins, uri.origin});
  }
}
