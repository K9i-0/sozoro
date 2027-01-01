import { tmpdir } from "node:os";
import { join } from "node:path";
import { defineConfig } from "vitest/config";

export default defineConfig({
  test: {
    environment: "node",
    include: ["src/**/*.test.ts"],
    // The tests get an empty home folder, so that they never change what the
    // developer's Bridge keeps there, such as the list of archived sessions.
    globalSetup: ["./vitest.global-setup.ts"],
    // Session messaging is on by default and gives every session extra tools.
    // The suites are written without it; the ones that cover it turn it on.
    // Reading the session environment starts the developer's login shell; the
    // suites run on the test process environment instead.
    // Only bot tests with an isolated store should resume scheduled checks.
    // The bot and worker registries never come from the developer's Bridge.
    // Neither do .gtrconfig hook approvals: the suites that run hooks approve
    // them in a file of their own. Nor does the record of trusted Claude
    // projects.
    env: {
      BRIDGE_BOTS: "0",
      BRIDGE_SESSION_MESSAGING: "0",
      BRIDGE_SESSION_SHELL_ENV: "0",
      SOZORO_BOTS_DIR: join(tmpdir(), `sozoro-vitest-bots-${process.pid}`),
      SOZORO_WORKTREE_HOOK_TRUST_FILE: join(
        tmpdir(),
        `sozoro-vitest-hook-trust-${process.pid}.json`,
      ),
      SOZORO_CLAUDE_PROJECT_TRUST_FILE: join(
        tmpdir(),
        `sozoro-vitest-claude-trust-${process.pid}.json`,
      ),
    },
    coverage: {
      provider: "v8",
      include: ["src/**/*.ts"],
      exclude: ["src/**/*.test.ts", "src/index.ts"],
    },
  },
});
