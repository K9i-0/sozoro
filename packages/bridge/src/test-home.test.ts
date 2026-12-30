import { homedir, tmpdir } from "node:os";
import { dirname, normalize } from "node:path";
import { expect, it } from "vitest";

// ArchiveStore and others write to the home folder. A test must never replace
// the archived sessions of the developer who runs it.
it("runs the tests with a home folder of their own", () => {
  expect(dirname(homedir())).toBe(normalize(tmpdir()));
  expect(homedir()).toContain("sozoro-vitest-home-");
});
