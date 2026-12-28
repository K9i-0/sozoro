import '../l10n/app_localizations.dart';
import '../models/provider_descriptor.dart';

/// Texts that name the CLI. Null for Claude and Codex, which have their own.
String? acpMessagePlaceholder(AppLocalizations l, Provider provider) =>
    switch (provider) {
      Provider.antigravity => l.antigravityMessagePlaceholder,
      _ when provider.isOptional => l.providerMessagePlaceholder(
        provider.label,
      ),
      _ => null,
    };

String? acpAutoModeDescription(AppLocalizations l, Provider provider) =>
    switch (provider) {
      Provider.antigravity => l.permissionAutoDescriptionAntigravity,
      _ when provider.isOptional => l.permissionAutoDescriptionProvider(
        provider.label,
      ),
      _ => null,
    };
