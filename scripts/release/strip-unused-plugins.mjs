#!/usr/bin/env node

import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

/**
 * Strips a single target platform entry under `flutter.plugin.platforms`
 * and any top-level `resolution: workspace` line from a plugin's pubspec.yaml.
 */
export function stripPlatformFromPubspec(yamlText, platform) {
  const newline = yamlText.includes('\r\n') ? '\r\n' : '\n';
  const lines = yamlText.split(/\r?\n/);
  const output = [];

  let inFlutter = false;
  let flutterIndent = -1;
  let inPlugin = false;
  let pluginIndent = -1;
  let inPlatforms = false;
  let platformsIndent = -1;
  let skippingPlatformIndent = -1;
  let removed = false;

  for (const line of lines) {
    const trimmed = line.trim();
    const isBlankOrComment = trimmed === '' || trimmed.startsWith('#');
    const indent = line.length - line.trimStart().length;

    if (skippingPlatformIndent >= 0) {
      if (isBlankOrComment || indent > skippingPlatformIndent) {
        continue;
      }
      skippingPlatformIndent = -1;
    }

    // Top-level `resolution: workspace` prevents a standalone local copy from
    // resolving via path override outside the upstream pub workspace.
    if (indent === 0 && /^resolution\s*:\s*workspace(\s+#.*)?$/.test(trimmed)) {
      continue;
    }

    if (!isBlankOrComment) {
      if (inPlatforms && indent <= platformsIndent) {
        inPlatforms = false;
        platformsIndent = -1;
      }
      if (inPlugin && indent <= pluginIndent) {
        inPlugin = false;
        pluginIndent = -1;
      }
      if (inFlutter && indent <= flutterIndent) {
        inFlutter = false;
        flutterIndent = -1;
      }

      if (indent === 0 && /^flutter\s*:/.test(trimmed)) {
        inFlutter = true;
        flutterIndent = indent;
      } else if (inFlutter && !inPlugin && /^plugin\s*:/.test(trimmed)) {
        inPlugin = true;
        pluginIndent = indent;
      } else if (inPlugin && !inPlatforms && /^platforms\s*:/.test(trimmed)) {
        inPlatforms = true;
        platformsIndent = indent;
      } else if (
        inPlatforms &&
        new RegExp(`^${escapeRegExp(platform)}\\s*:`).test(trimmed)
      ) {
        skippingPlatformIndent = indent;
        removed = true;
        continue;
      }
    }

    output.push(line);
  }

  return { text: output.join(newline), removed };
}

/**
 * Extracts any top-level `dependency_overrides:` block body lines from
 * the app's pubspec.yaml so they are preserved in pubspec_overrides.yaml
 * (Dart replaces pubspec.yaml's dependency_overrides when pubspec_overrides.yaml exists).
 */
export function extractDependencyOverridesBody(pubspecText) {
  const lines = pubspecText.split(/\r?\n/);
  const body = [];
  let capturing = false;

  for (const line of lines) {
    const trimmed = line.trim();
    const indent = line.length - line.trimStart().length;
    const isBlankOrComment = trimmed === '' || trimmed.startsWith('#');

    if (!capturing) {
      if (indent === 0 && /^dependency_overrides\s*:/.test(trimmed)) {
        capturing = true;
      }
      continue;
    }

    if (!isBlankOrComment && indent === 0) {
      break;
    }
    body.push(line);
  }

  while (body.length > 0 && body[body.length - 1].trim() === '') {
    body.pop();
  }
  return body;
}

function escapeRegExp(value) {
  return value.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

function quoteYamlString(value) {
  return JSON.stringify(value);
}

const UNUSED_APPLE_SPM_PINS = new Set([
  'abseil-cpp-binary',
  'app-check',
  'firebase-ios-sdk',
  'google-ads-on-device-conversion-ios-sdk',
  'googleappmeasurement',
  'googledatatransport',
  'googleutilities',
  'grpc-binary',
  'gtm-session-fetcher',
  'interop-ios-for-google-sdks',
  'leveldb',
  'nanopb',
  'promises',
  'purchases-hybrid-common',
  'purchases-ios-spm',
]);

/**
 * Prunes Firebase/RevenueCat SwiftPM pins from Package.resolved files so
 * `xcodebuild -resolvePackageDependencies` does not clone/download ~1.1 GB
 * of unused repositories and binary artifacts before building macOS.
 */
export function pruneUnusedSpmResolved(resolvedPath, pinsToRemove = UNUSED_APPLE_SPM_PINS) {
  if (!fs.existsSync(resolvedPath)) {
    return { updated: false, removedCount: 0 };
  }
  const data = JSON.parse(fs.readFileSync(resolvedPath, 'utf8'));
  if (!Array.isArray(data.pins)) {
    return { updated: false, removedCount: 0 };
  }
  const before = data.pins.length;
  data.pins = data.pins.filter(
    (pin) => !pinsToRemove.has(String(pin.identity || '').toLowerCase()),
  );
  const removedCount = before - data.pins.length;
  if (removedCount === 0) {
    return { updated: false, removedCount: 0 };
  }
  fs.writeFileSync(resolvedPath, `${JSON.stringify(data, null, 2)}\n`, 'utf8');
  return { updated: true, removedCount };
}

export function stripUnusedPlugins({
  appDir,
  platform,
  outDir,
  plugins,
}) {
  const resolvedAppDir = path.resolve(appDir);
  const resolvedOutDir = path.resolve(outDir);
  const packageConfigPath = path.join(
    resolvedAppDir,
    '.dart_tool',
    'package_config.json',
  );
  if (!fs.existsSync(packageConfigPath)) {
    throw new Error(
      `Missing ${packageConfigPath}. Run "flutter pub get" before stripping plugins.`,
    );
  }

  const packageConfig = JSON.parse(fs.readFileSync(packageConfigPath, 'utf8'));
  const packageMap = new Map(
    (packageConfig.packages || []).map((pkg) => [pkg.name, pkg]),
  );

  fs.rmSync(resolvedOutDir, { recursive: true, force: true });
  fs.mkdirSync(resolvedOutDir, { recursive: true });

  const overrideEntries = [];

  for (const pluginName of plugins) {
    const pkg = packageMap.get(pluginName);
    if (!pkg || !pkg.rootUri) {
      throw new Error(
        `Plugin "${pluginName}" was not found in ${packageConfigPath}`,
      );
    }

    const srcDir = pkg.rootUri.startsWith('file://')
      ? fileURLToPath(pkg.rootUri)
      : path.resolve(path.dirname(packageConfigPath), pkg.rootUri);
    const destDir = path.join(resolvedOutDir, pluginName);
    fs.cpSync(srcDir, destDir, { recursive: true });

    const pubspecPath = path.join(destDir, 'pubspec.yaml');
    const originalYaml = fs.readFileSync(pubspecPath, 'utf8');
    const { text: strippedYaml, removed } = stripPlatformFromPubspec(
      originalYaml,
      platform,
    );
    if (!removed) {
      throw new Error(
        `Plugin "${pluginName}" did not declare flutter.plugin.platforms.${platform} in ${pubspecPath}`,
      );
    }
    fs.writeFileSync(pubspecPath, strippedYaml, 'utf8');

    // Use forward slashes so YAML stays valid on Windows too.
    overrideEntries.push({
      name: pluginName,
      path: destDir.split(path.sep).join('/'),
    });
  }

  const appPubspecPath = path.join(resolvedAppDir, 'pubspec.yaml');
  const existingOverridesBody = extractDependencyOverridesBody(
    fs.readFileSync(appPubspecPath, 'utf8'),
  );

  const overrideLines = [
    `# Generated by scripts/release/strip-unused-plugins.mjs for ${platform} builds.`,
    'dependency_overrides:',
    ...existingOverridesBody,
  ];
  for (const entry of overrideEntries) {
    overrideLines.push(`  ${entry.name}:`);
    overrideLines.push(`    path: ${quoteYamlString(entry.path)}`);
  }
  overrideLines.push('');

  const overridesPath = path.join(resolvedAppDir, 'pubspec_overrides.yaml');
  fs.writeFileSync(overridesPath, overrideLines.join('\n'), 'utf8');

  let removedSpmPins = 0;
  if (platform === 'macos') {
    const resolvedCandidates = [
      path.join(
        resolvedAppDir,
        'macos',
        'Runner.xcodeproj',
        'project.xcworkspace',
        'xcshareddata',
        'swiftpm',
        'Package.resolved',
      ),
      path.join(
        resolvedAppDir,
        'macos',
        'Runner.xcworkspace',
        'xcshareddata',
        'swiftpm',
        'Package.resolved',
      ),
    ];
    for (const candidate of resolvedCandidates) {
      const { removedCount } = pruneUnusedSpmResolved(candidate);
      removedSpmPins += removedCount;
    }
  }

  return { overridesPath, stripped: overrideEntries, removedSpmPins };
}

function parseCliArgs(argv) {
  const args = {};
  for (let i = 0; i < argv.length; i += 1) {
    const key = argv[i];
    if (!key.startsWith('--')) {
      throw new Error(`Unexpected argument: ${key}`);
    }
    const value = argv[i + 1];
    if (!value || value.startsWith('--')) {
      throw new Error(`Missing value for ${key}`);
    }
    args[key.slice(2)] = value;
    i += 1;
  }
  const required = ['app-dir', 'platform', 'out-dir', 'plugins'];
  for (const name of required) {
    if (!args[name]) {
      throw new Error(`Missing required argument --${name}`);
    }
  }
  return {
    appDir: args['app-dir'],
    platform: args.platform,
    outDir: args['out-dir'],
    plugins: args.plugins
      .split(',')
      .map((item) => item.trim())
      .filter(Boolean),
  };
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const options = parseCliArgs(process.argv.slice(2));
  const result = stripUnusedPlugins(options);
  const spmNote =
    result.removedSpmPins > 0
      ? ` (pruned ${result.removedSpmPins} unused SwiftPM pins)`
      : '';
  console.log(
    `Stripped ${options.platform} platform from ${result.stripped.map((e) => e.name).join(', ')} -> ${result.overridesPath}${spmNote}`,
  );
}
