import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

/** Gives the tests an empty home folder and removes it after the run. */
export default function setup(): () => void {
  const home = mkdtempSync(join(tmpdir(), "sozoro-vitest-home-"));
  // Set here and not in `test.env`: in a worker thread, os.homedir() follows
  // only the environment of the main process.
  process.env.HOME = home;
  process.env.USERPROFILE = home;
  return () => rmSync(home, { recursive: true, force: true, maxRetries: 3 });
}
