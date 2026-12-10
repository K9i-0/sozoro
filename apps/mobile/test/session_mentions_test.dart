import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/utils/session_mentions.dart';
import 'package:flutter_test/flutter_test.dart';

SessionInfo _session(
  String id, {
  String provider = 'claude',
  String projectPath = '/work/app',
  String? name,
  String lastMessage = '',
  List<String>? roots,
}) {
  return SessionInfo.fromJson({
    'id': id,
    'provider': provider,
    'projectPath': projectPath,
    'status': 'idle',
    'createdAt': '2026-12-01T00:00:00.000Z',
    'lastActivityAt': '2026-12-01T00:00:00.000Z',
    'gitBranch': 'main',
    'lastMessage': lastMessage,
    'name': ?name,
    if (roots != null) 'workspace': {'kind': 'project', 'rootPaths': roots},
  });
}

List<String> _commands(
  List<SessionInfo> sessions, {
  String current = 'me',
  bool anyProject = false,
}) => sessionMentionCandidates(
  sessions: sessions,
  currentSessionId: current,
  anyProject: anyProject,
).map((c) => c.command).toList();

void main() {
  test('offers the sessions of every project, the same project first', () {
    final candidates = sessionMentionCandidates(
      sessions: [
        _session('me'),
        _session('cc33', projectPath: '/work/other', name: 'Elsewhere'),
        _session(
          'dd44',
          provider: 'codex',
          projectPath: '/work/site/',
          name: 'Site',
          lastMessage: 'Deployed',
        ),
        _session('aa11', name: 'Render'),
      ],
      currentSessionId: 'me',
    );
    expect(candidates.map((c) => c.command), [
      '@Render',
      '@Elsewhere',
      '@Site',
    ]);
    expect(candidates[0].description, 'Claude');
    // A session of another project says which one.
    expect(candidates[1].description, 'Claude · other');
    expect(candidates[2].description, 'Codex · site · Deployed');
  });

  test('offers every session when the current project is unknown', () {
    expect(
      _commands(
        [_session('aa11', name: 'Render')],
        current: 'pending',
        anyProject: true,
      ),
      ['@Render'],
    );
  });

  test('tells sessions of two projects with one name apart by id', () {
    expect(
      _commands([
        _session('me'),
        _session('aa11', name: 'Ideas'),
        _session('bb22', projectPath: '/work/other', name: 'Ideas'),
      ], anyProject: true),
      ['@Ideas (aa11)', '@Ideas (bb22)'],
    );
  });

  // The rest is a Bridge without `session_messaging_any_project_v1`, which
  // only delivers within a project.
  test('offers the other sessions of the same project', () {
    final candidates = sessionMentionCandidates(
      sessions: [
        _session('me'),
        _session(
          'aa11',
          provider: 'codex',
          name: 'Render',
          lastMessage: 'Saved\nout.png',
        ),
        _session('bb22', provider: 'antigravity'),
        _session('cc33', projectPath: '/work/other', name: 'Elsewhere'),
      ],
      currentSessionId: 'me',
      anyProject: false,
    );
    expect(candidates.map((c) => c.command), [
      '@Render',
      // Unnamed sessions use the name the Bridge gives them.
      '@antigravity-bb22',
    ]);
    expect(candidates[0].description, 'Codex · Saved out.png');
    expect(candidates[1].description, 'Antigravity');
  });

  test('treats sessions sharing a workspace root as one project', () {
    expect(
      _commands([
        _session('me', projectPath: '/work/app', roots: ['/work/app', '/lib']),
        _session('aa11', projectPath: '/lib', name: 'Library'),
        _session('bb22', projectPath: '/docs', name: 'Docs'),
      ]),
      ['@Library'],
    );
  });

  test('adds the id when two sessions share a name', () {
    expect(
      _commands([
        _session('me'),
        _session('aa11', name: 'Ideas'),
        _session('bb22', name: 'ideas'),
        _session('cc33', name: 'Render'),
      ]),
      ['@Ideas (aa11)', '@ideas (bb22)', '@Render'],
    );
  });

  test('offers nothing alone or for an unknown session', () {
    expect(_commands([_session('me')]), isEmpty);
    expect(_commands([_session('aa11')], current: 'pending'), isEmpty);
  });

  test(
    'falls back to currentProjectPath when current session is not listed yet',
    () {
      final candidates = sessionMentionCandidates(
        sessions: [
          _session('aa11', provider: 'codex', name: 'Render'),
          _session('bb22', projectPath: '/work/other', name: 'Elsewhere'),
        ],
        currentSessionId: 'new-session',
        currentProjectPath: '/work/app',
        anyProject: false,
      );
      expect(candidates.map((c) => c.command), ['@Render']);
    },
  );

  test('falls back to currentWorkspace roots when current session is not listed yet', () {
    final candidates = sessionMentionCandidates(
      sessions: [
        _session('aa11', projectPath: '/lib', name: 'Library'),
        _session('bb22', projectPath: '/docs', name: 'Docs'),
      ],
      currentSessionId: 'new-session',
      currentProjectPath: '/work/app',
      currentWorkspace: const SessionWorkspaceInfo(
        kind: 'project',
        projectId: 'p1',
        projectName: 'App + Lib',
        rootPaths: ['/work/app', '/lib'],
      ),
      anyProject: false,
    );
    expect(candidates.map((c) => c.command), ['@Library']);
  });

  test('prefers listed current session roots over fallback projectPath once available', () {
    final candidates = sessionMentionCandidates(
      sessions: [
        _session('me', projectPath: '/work/app', roots: ['/work/app', '/lib']),
        _session('aa11', projectPath: '/lib', name: 'Library'),
      ],
      currentSessionId: 'me',
      currentProjectPath: '/work/app',
      anyProject: false,
    );
    expect(candidates.map((c) => c.command), ['@Library']);
  });

  test('filters by the text typed after @', () {
    final candidates = sessionMentionCandidates(
      sessions: [
        _session('me'),
        _session('aa11', name: '動画ネタA'),
        _session('bb22', name: 'Render'),
      ],
      currentSessionId: 'me',
    );
    expect(filterSessionMentions(candidates, ''), candidates);
    expect(filterSessionMentions(candidates, 'ネタ').map((c) => c.command), [
      '@動画ネタA',
    ]);
    expect(filterSessionMentions(candidates, 'REN').map((c) => c.command), [
      '@Render',
    ]);
    expect(filterSessionMentions(candidates, 'zzz'), isEmpty);
  });
}
