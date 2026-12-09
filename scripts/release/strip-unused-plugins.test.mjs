import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { pathToFileURL } from 'node:url';

import {
  extractDependencyOverridesBody,
  pruneUnusedSpmResolved,
  stripPlatformFromPubspec,
  stripUnusedPlugins,
} from './strip-unused-plugins.mjs';

test('stripPlatformFromPubspec removes target platform and workspace resolution only', () => {
  const input = [
    'name: firebase_core',
    'version: 5.2.0',
    'resolution: workspace',
    '',
    'flutter:',
    '  plugin:',
    '    platforms:',
    '      android:',
    '        package: io.flutter.plugins.firebase.core',
    '        pluginClass: FlutterFirebaseCorePlugin',
    '      ios:',
    '        pluginClass: FLTFirebaseCorePlugin',
    '      macos:',
    '        pluginClass: FLTFirebaseCorePlugin',
    '      web:',
    '        default_package: firebase_core_web',
    '      windows:',
    '        pluginClass: FirebaseCorePluginCApi',
    '',
    'firebase:',
    '  google_services_gradle_plugin_version: 4.4.4',
    '',
  ].join('\n');

  const { text, removed } = stripPlatformFromPubspec(input, 'macos');
  assert.equal(removed, true);
  assert.doesNotMatch(text, /^resolution:\s*workspace/m);
  assert.doesNotMatch(text, /^\s+macos:/m);
  assert.match(text, /^\s+ios:/m);
  assert.match(text, /^\s+windows:/m);
  assert.match(text, /^firebase:/m);
});

test('extractDependencyOverridesBody preserves existing overrides from pubspec.yaml', () => {
  const pubspec = [
    'name: ccpocket',
    'dependencies:',
    '  flutter:',
    '    sdk: flutter',
    '',
    'dependency_overrides:',
    '  media_kit:',
    '    git:',
    '      url: https://github.com/media-kit/media-kit.git',
    '      ref: abc123',
    '',
    'flutter:',
    '  uses-material-design: true',
  ].join('\n');

  const body = extractDependencyOverridesBody(pubspec);
  assert.deepEqual(body, [
    '  media_kit:',
    '    git:',
    '      url: https://github.com/media-kit/media-kit.git',
    '      ref: abc123',
  ]);
});

test('stripUnusedPlugins copies resolved packages and writes pubspec_overrides.yaml', () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'strip-plugins-test.'));
  try {
    const pluginSrc = path.join(root, 'pub-cache', 'firebase_core-5.2.0');
    const appDir = path.join(root, 'app');
    const outDir = path.join(root, 'out');
    fs.mkdirSync(path.join(pluginSrc, 'lib'), { recursive: true });
    fs.mkdirSync(path.join(appDir, '.dart_tool'), { recursive: true });

    fs.writeFileSync(
      path.join(pluginSrc, 'pubspec.yaml'),
      [
        'name: firebase_core',
        'version: 5.2.0',
        'resolution: workspace',
        'flutter:',
        '  plugin:',
        '    platforms:',
        '      ios:',
        '        pluginClass: FLTFirebaseCorePlugin',
        '      macos:',
        '        pluginClass: FLTFirebaseCorePlugin',
      ].join('\n'),
    );
    fs.writeFileSync(path.join(pluginSrc, 'lib', 'firebase_core.dart'), '// dart');

    fs.writeFileSync(
      path.join(appDir, 'pubspec.yaml'),
      [
        'name: ccpocket',
        'dependency_overrides:',
        '  media_kit:',
        '    path: ../media_kit',
        'flutter:',
        '  uses-material-design: true',
      ].join('\n'),
    );
    fs.writeFileSync(
      path.join(appDir, '.dart_tool', 'package_config.json'),
      JSON.stringify({
        configVersion: 2,
        packages: [
          {
            name: 'firebase_core',
            rootUri: pathToFileURL(pluginSrc).href,
            packageUri: 'lib/',
          },
        ],
      }),
    );

    const { overridesPath } = stripUnusedPlugins({
      appDir,
      platform: 'macos',
      outDir,
      plugins: ['firebase_core'],
    });

    const overrides = fs.readFileSync(overridesPath, 'utf8');
    assert.match(overrides, /media_kit:/);
    assert.match(overrides, /firebase_core:/);
    const copiedPubspec = fs.readFileSync(
      path.join(outDir, 'firebase_core', 'pubspec.yaml'),
      'utf8',
    );
    assert.doesNotMatch(copiedPubspec, /macos:/);
    assert.doesNotMatch(copiedPubspec, /resolution:\s*workspace/);
    assert.match(copiedPubspec, /ios:/);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('pruneUnusedSpmResolved removes Firebase and RevenueCat pins while keeping Sparkle and CwlCatchException', () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'prune-spm-test.'));
  try {
    const resolvedPath = path.join(root, 'Package.resolved');
    fs.writeFileSync(
      resolvedPath,
      JSON.stringify({
        pins: [
          { identity: 'firebase-ios-sdk', state: { version: '13.2.0' } },
          { identity: 'grpc-binary', state: { version: '1.83.1' } },
          { identity: 'purchases-ios-spm', state: { version: '5.106.0' } },
          { identity: 'cwlcatchexception', state: { version: '2.2.1' } },
          { identity: 'sparkle', state: { version: '2.9.6' } },
        ],
        version: 2,
      }),
    );

    const { updated, removedCount } = pruneUnusedSpmResolved(resolvedPath);
    assert.equal(updated, true);
    assert.equal(removedCount, 3);

    const remaining = JSON.parse(fs.readFileSync(resolvedPath, 'utf8')).pins.map(
      (p) => p.identity,
    );
    assert.deepEqual(remaining, ['cwlcatchexception', 'sparkle']);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});
