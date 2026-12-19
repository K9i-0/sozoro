enum LocalFileOpenMode { externalApp, inAppPreview, ask }

LocalFileOpenMode localFileOpenModeFromRaw(String? raw) => switch (raw) {
  'inAppPreview' => LocalFileOpenMode.inAppPreview,
  'ask' => LocalFileOpenMode.ask,
  _ => LocalFileOpenMode.externalApp,
};
