/// Turns Mermaid source into an SVG string.
///
/// `pele_dart` holds integer literals that dart2js cannot represent, so the
/// web build gets a stub that never draws and leaves the source as code.
library;

export 'mermaid_renderer_stub.dart'
    if (dart.library.io) 'mermaid_renderer_io.dart';
export 'mermaid_renderer_types.dart';
