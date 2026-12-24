import { tmpdir } from "node:os";
import { join } from "node:path";
import { defineConfig } from "vitest/config";

export default defineConfig({
  test: {
    environment: "node",
    include: ["src/**/*.test.ts"],
    // Session messaging is on by default and gives every session extra tools.
    // The suites are written without it; the ones that cover it turn it on.
    // Reading the session environment starts the developer's login shell; the
    // suites run on the test process environment instead.
    // Only bot tests with an isolated store should resume scheduled checks.
    // The bot and worker registries never come from the developer's Bridge.
    env: {
      BRIDGE_BOTS: "0",
      BRIDGE_SESSION_MESSAGING: "0",
      BRIDGE_SESSION_SHELL_ENV: "0",
      SOZORO_BOTS_DIR: join(tmpdir(), `sozoro-vitest-bots-${process.pid}`),
    },
    coverage: {
      provider: "v8",
      include: ["src/**/*.ts"],
      exclude: ["src/**/*.test.ts", "src/index.ts"],
    },
  },
});
