import { execFile } from "node:child_process";
import { constants } from "node:fs";
import { open, realpath, stat, unlink } from "node:fs/promises";
import { tmpdir } from "node:os";
import { createConnection } from "node:net";
import { basename, dirname, extname, isAbsolute } from "node:path";
import { promisify } from "node:util";

const execFileAsync = promisify(execFile);

/** Verify the app's one-shot loopback listener without reading its sandbox. */
export function verifyFinderSocketProof(port: number, token: string): Promise<boolean> {
  if (!Number.isInteger(port) || port < 1024 || port > 65535 ||
      !/^[a-f0-9]{64}$/.test(token)) return Promise.resolve(false);
  return new Promise((resolve) => {
    const socket = createConnection({ host: "127.0.0.1", port });
    let received = Buffer.alloc(0);
    let settled = false;
    const finish = (valid: boolean) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      socket.destroy();
      resolve(valid);
    };
    // Absolute deadline, including connect time; a slow peer cannot extend it.
    const timer = setTimeout(() => finish(false), 1500);
    socket.on("data", (chunk: Buffer) => {
      if (received.length + chunk.length > 64) { finish(false); return; }
      received = Buffer.concat([received, chunk]);
    });
    socket.on("end", () => finish(received.equals(Buffer.from(token, "ascii"))));
    socket.on("error", () => finish(false));
    socket.on("close", () => finish(false));
    // Deliberately send no bytes to the port. This is not a generic HTTP proxy.
  });
}

/** A short-lived, one-use proof that the app can write this Mac's local disk. */
export async function consumeFinderProof(path: string, token: string): Promise<boolean> {
  if (!isAbsolute(path) || basename(path) !== "proof" ||
      !/^ccpocket-finder-[A-Za-z0-9]+$/.test(basename(dirname(path))) ||
      !/^[a-f0-9]{64}$/.test(token)) return false;
  try {
    const handle = await open(path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
    try {
      const info = await handle.stat();
      const localDisk = await stat(await realpath(tmpdir()));
      const age = Date.now() - info.mtimeMs;
      if (!info.isFile() || info.size !== 64 || info.dev !== localDisk.dev ||
          info.uid !== process.getuid?.() || age < -1000 || age > 30_000) return false;
      const contents = Buffer.alloc(64);
      const { bytesRead } = await handle.read(contents, 0, 64, 0);
      if (bytesRead !== 64 || contents.toString("ascii") !== token) return false;
      await unlink(path);
      return true;
    } finally {
      await handle.close();
    }
  } catch {
    return false;
  }
}

const MACOS_BUNDLE_EXTENSIONS = new Set([
  ".app",
  ".appex",
  ".workflow",
  ".action",
  ".pkg",
  ".mpkg",
  ".scptd",
  ".prefpane",
  ".qlgenerator",
  ".plugin",
  ".bundle",
  ".kext",
  ".dext",
  ".systemextension",
  ".xpc",
  ".osax",
  ".component",
  ".mdimporter",
  ".service",
  ".wdgt",
  ".saver",
  ".framework",
]);

const BLOCKED_EXTERNAL_OPEN_EXTENSIONS = new Set([
  ".app",
  ".command",
  ".tool",
  ".sh",
  ".bash",
  ".zsh",
  ".csh",
  ".tcsh",
  ".ksh",
  ".fish",
  ".scpt",
  ".scptd",
  ".applescript",
  ".osascript",
  ".workflow",
  ".action",
  ".terminal",
  ".term",
  ".pkg",
  ".mpkg",
  ".xip",
  ".dmg",
  ".cdr",
  ".iso",
  ".img",
  ".sparseimage",
  ".sparsebundle",
  ".mobileconfig",
  ".provisionprofile",
  ".inetloc",
  ".webloc",
  ".fileloc",
  ".url",
  ".jar",
  ".jnlp",
  ".war",
  ".ear",
  ".class",
  ".exe",
  ".msi",
  ".msp",
  ".msu",
  ".msc",
  ".bat",
  ".cmd",
  ".com",
  ".ps1",
  ".psm1",
  ".psd1",
  ".vbs",
  ".vbe",
  ".jse",
  ".wsf",
  ".wsh",
  ".hta",
  ".scf",
  ".chm",
  ".scr",
  ".pif",
  ".cpl",
  ".lnk",
  ".reg",
  ".inf",
  ".desktop",
  ".appimage",
  ".flatpakref",
  ".deb",
  ".rpm",
  ".docm",
  ".xlsm",
  ".pptm",
  ".dotm",
  ".xltm",
  ".potm",
  ".xlam",
  ".ppam",
  ".bin",
  ".run",
  ".out",
  ".so",
  ".dylib",
  ".dll",
  ".node",
  ".macho",
  ".o",
  ".cer",
  ".crt",
  ".p12",
  ".pfx",
]);

const EXEC_BIT_ALLOWED_EXTENSIONS = new Set([
  ".html",
  ".htm",
  ".pdf",
  ".png",
  ".jpg",
  ".jpeg",
  ".gif",
  ".webp",
  ".avif",
  ".heic",
  ".bmp",
  ".ico",
  ".tiff",
  ".tif",
  ".svg",
  ".mp4",
  ".mov",
  ".m4v",
  ".webm",
  ".mkv",
  ".avi",
  ".mp3",
  ".m4a",
  ".wav",
  ".aac",
  ".flac",
  ".ogg",
  ".opus",
  ".csv",
  ".tsv",
  ".txt",
  ".md",
  ".markdown",
  ".rtf",
  ".doc",
  ".docx",
  ".xls",
  ".xlsx",
  ".ppt",
  ".pptx",
  ".odt",
  ".ods",
  ".odp",
  ".pages",
  ".numbers",
  ".key",
  ".keyx",
  ".epub",
  ".psd",
  ".ai",
  ".sketch",
  ".json",
  ".yaml",
  ".yml",
  ".xml",
  ".toml",
]);

/** Pure filename/path check blocking bundles, extensionless files, dotfiles, and dangerous extensions. */
export function isBlockedExternalOpenFileName(filePath: string): boolean {
  if (!isAbsolute(filePath)) return true;
  if (
    filePath.split("/").some((segment) =>
      MACOS_BUNDLE_EXTENSIONS.has(extname(segment).toLowerCase())
    )
  ) {
    return true;
  }
  const base = basename(filePath);
  const ext = extname(base).toLowerCase();
  if (ext === "" || ext === ".") return true;
  return BLOCKED_EXTERNAL_OPEN_EXTENSIONS.has(ext);
}

/** Check whether a canonical path is a regular, non-executable file safe to pass to `/usr/bin/open`. */
export async function isSafeExternalOpenPath(canonicalPath: string): Promise<boolean> {
  if (isBlockedExternalOpenFileName(canonicalPath)) return false;
  const info = await stat(canonicalPath);
  if (!info.isFile()) return false;
  if ((info.mode & 0o111) !== 0) {
    const ext = extname(basename(canonicalPath)).toLowerCase();
    return EXEC_BIT_ALLOWED_EXTENSIONS.has(ext);
  }
  return true;
}

/** Reveal only; never execute or open the file with its associated application. */
export async function revealInFinder(canonicalPath: string): Promise<void> {
  await execFileAsync("/usr/bin/open", ["-R", canonicalPath], { timeout: 5000 });
}

/** Open a validated local file with its default macOS application without a shell. */
export async function openFileExternally(canonicalPath: string): Promise<void> {
  if (!canonicalPath.startsWith("/")) {
    throw new Error("Expected absolute POSIX path");
  }
  await execFileAsync("/usr/bin/open", [canonicalPath], { timeout: 5000 });
}
