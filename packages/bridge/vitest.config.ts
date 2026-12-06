import { defineConfig } from "vitest/config";

export default defineConfig({
  test: {
    environment: "node",
    include: ["src/**/*.test.ts"],
    // Session messaging is on by default and gives every session extra tools.
    // The suites are written without it; the ones that cover it turn it on.
    env: { BRIDGE_SESSION_MESSAGING: "0" },
    coverage: {
      provider: "v8",
      include: ["src/**/*.ts"],
      exclude: ["src/**/*.test.ts", "src/index.ts"],
    },
  },
});
