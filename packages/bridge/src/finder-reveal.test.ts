import { chmod, mkdir, mkdtemp, writeFile, rm, symlink, utimes } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createServer, type Server, type Socket } from "node:net";
import { afterEach, describe, expect, it, vi } from "vitest";
import {
  consumeFinderProof,
  isBlockedExternalOpenFileName,
  isSafeExternalOpenPath,
  openFileExternally,
  verifyFinderSocketProof,
  revealInFinder,
} from "./finder-reveal.js";

const execMock = vi.hoisted(() => vi.fn((_file, _args, _options, callback) => callback(null, "", "")));
vi.mock("node:child_process", () => ({ execFile: execMock }));

const directories: string[] = [];
const token = "a".repeat(64);
const servers: Server[] = [];
const sockets = new Set<Socket>();
async function listener(respond: (socket: Socket) => void): Promise<number> {
  const server = createServer(socket => {
    sockets.add(socket);
    socket.on("error", () => {});
    socket.on("close", () => sockets.delete(socket));
    respond(socket);
  });
  servers.push(server);
  await new Promise<void>(resolve => server.listen(0, "127.0.0.1", resolve));
  const address = server.address();
  if (!address || typeof address === "string") throw new Error("No port");
  return address.port;
}
async function proof() {
  const directory = await mkdtemp(join(tmpdir(), "ccpocket-finder-"));
  directories.push(directory);
  const path = join(directory, "proof");
  await writeFile(path, token, { mode: 0o600 });
  return path;
}

afterEach(async () => {
  for (const socket of sockets) socket.destroy();
  await Promise.all(servers.splice(0).map(server => new Promise<void>(resolve => server.close(() => resolve()))));
  await Promise.all(directories.splice(0).map(path => rm(path, { recursive: true, force: true })));
  vi.clearAllMocks();
});

describe("Finder socket proof", () => {
  it("accepts an exact local token split across packets without sending requests", async () => {
    let received = 0;
    const port = await listener(socket => {
      socket.on("data", data => { received += data.length; });
      socket.write(token.slice(0, 10));
      socket.end(token.slice(10));
    });
    expect(await verifyFinderSocketProof(port, token)).toBe(true);
    expect(received).toBe(0);
  });

  it("rejects missing, wrong, truncated, oversized and non-ASCII replies", async () => {
    for (const reply of ["", "b".repeat(64), token.slice(1), token + "a", Buffer.alloc(64, 0xe1)]) {
      const port = await listener(socket => socket.end(reply));
      expect(await verifyFinderSocketProof(port, token)).toBe(false);
    }
    const port = await listener(socket => socket.destroy());
    expect(await verifyFinderSocketProof(port, token)).toBe(false);
  });

  it("bounds silent connections and rejects invalid ports or tokens", async () => {
    const port = await listener(() => {});
    expect(await verifyFinderSocketProof(port, token)).toBe(false);
    for (const invalidPort of [-1, 0, 80, 65536, 1024.5]) {
      expect(await verifyFinderSocketProof(invalidPort, token)).toBe(false);
    }
    expect(await verifyFinderSocketProof(port, "invalid")).toBe(false);
  });
});

describe.skipIf(process.platform === "win32")("Finder locality proof", () => {
  it("consumes a matching local proof only once", async () => {
    const path = await proof();
    expect(await consumeFinderProof(path, token)).toBe(true);
    expect(await consumeFinderProof(path, token)).toBe(false);
  });

  it("rejects missing, mismatching and expired proofs", async () => {
    const path = await proof();
    expect(await consumeFinderProof(path + "missing", token)).toBe(false);
    expect(await consumeFinderProof(path, "b".repeat(64))).toBe(false);
    const old = new Date(Date.now() - 60_000);
    await utimes(path, old, old);
    expect(await consumeFinderProof(path, token)).toBe(false);
  });

  it("rejects symlinks and over-sized files", async () => {
    const path = await proof();
    const target = path + "-target";
    await writeFile(target, token);
    await rm(path);
    await symlink(target, path);
    expect(await consumeFinderProof(path, token)).toBe(false);
    await rm(path);
    await writeFile(path, token.repeat(2));
    expect(await consumeFinderProof(path, token)).toBe(false);
  });

  it("passes paths as a single reveal-only argument without a shell", async () => {
    await revealInFinder('/tmp/動画 $(touch unwanted).mp4');
    expect(execMock).toHaveBeenCalledWith('/usr/bin/open', ['-R', '/tmp/動画 $(touch unwanted).mp4'],
      { timeout: 5000 }, expect.any(Function));
  });
});

describe.skipIf(process.platform === "win32")("External file open guards", () => {
  async function makeDir(): Promise<string> {
    const dir = await mkdtemp(join(tmpdir(), "ccpocket-open-"));
    directories.push(dir);
    return dir;
  }

  it("blocks relative paths, bundles, extensionless names, dotfiles, trailing dots, and dangerous extensions", () => {
    for (const blocked of [
      "relative/index.html",
      "/tmp/MyApp.app",
      "/tmp/MyApp.APP/Contents/Resources/index.html",
      "/tmp/Action.workflow/Contents/Info.plist",
      "/tmp/Installer.pkg",
      "/tmp/README",
      "/tmp/.env",
      "/tmp/index.",
      "/tmp/run.sh",
      "/tmp/script.COMMAND",
      "/tmp/archive.dmg",
      "/tmp/link.webloc",
      "/tmp/tool.exe",
      "/tmp/app.jar",
      "/tmp/lib.dylib",
      "/tmp/cert.p12",
      "/tmp/update.xip",
      "/tmp/book.xlsm",
      "/tmp/Ext.appex/Contents/Resources/index.html",
      "/tmp/run.jse",
      "/tmp/addon.node",
    ]) {
      expect(isBlockedExternalOpenFileName(blocked), blocked).toBe(true);
    }

    for (const allowed of [
      "/tmp/index.html",
      "/tmp/report.pdf",
      "/tmp/photo.PNG",
      "/tmp/script.py",
      "/tmp/notes.md",
      "/tmp/slides.keyx",
      "/tmp/.config.html",
    ]) {
      expect(isBlockedExternalOpenFileName(allowed), allowed).toBe(false);
    }
  });

  it("allows safe regular files and executable allowlisted documents", async () => {
    const dir = await makeDir();
    for (const name of ["index.html", "doc.pdf", "image.png", "main.py", "deck.keyx"]) {
      const path = join(dir, name);
      await writeFile(path, "fixture", { mode: 0o644 });
      expect(await isSafeExternalOpenPath(path), name).toBe(true);
    }

    for (const name of ["exec.html", "exec.keyx"]) {
      const execDoc = join(dir, name);
      await writeFile(execDoc, "fixture", { mode: 0o755 });
      await chmod(execDoc, 0o755);
      expect(await isSafeExternalOpenPath(execDoc), name).toBe(true);
    }
  });

  it("rejects dangerous extensions, bundles, directories, extensionless files, dotfiles, and executable code files", async () => {
    const dir = await makeDir();

    for (const name of ["run.sh", "launch.command", "README", ".env"]) {
      const path = join(dir, name);
      await writeFile(path, "fixture", { mode: 0o644 });
      expect(await isSafeExternalOpenPath(path), name).toBe(false);
    }

    const execPy = join(dir, "script.py");
    await writeFile(execPy, "print(1)", { mode: 0o755 });
    await chmod(execPy, 0o755);
    expect(await isSafeExternalOpenPath(execPy)).toBe(false);

    const htmlDir = join(dir, "folder.html");
    await mkdir(htmlDir);
    expect(await isSafeExternalOpenPath(htmlDir)).toBe(false);

    const appBundle = join(dir, "Fake.app");
    const appInnerDir = join(appBundle, "Contents", "Resources");
    await mkdir(appInnerDir, { recursive: true });
    const appInnerHtml = join(appInnerDir, "index.html");
    await writeFile(appInnerHtml, "<h1>inside app</h1>");
    expect(await isSafeExternalOpenPath(appBundle)).toBe(false);
    expect(await isSafeExternalOpenPath(appInnerHtml)).toBe(false);
  });

  it("propagates stat errors for missing files", async () => {
    const dir = await makeDir();
    await expect(isSafeExternalOpenPath(join(dir, "missing.html"))).rejects.toThrow();
  });

  it("passes canonical POSIX paths to /usr/bin/open without a shell and rejects non-absolute paths", async () => {
    await expect(openFileExternally("relative/index.html")).rejects.toThrow(
      "Expected absolute POSIX path",
    );
    expect(execMock).not.toHaveBeenCalled();

    const target = "/tmp/レポート $(touch unwanted).html";
    await openFileExternally(target);
    expect(execMock).toHaveBeenCalledWith(
      "/usr/bin/open",
      [target],
      { timeout: 5000 },
      expect.any(Function),
    );
  });
});
