import type { IncomingMessage, ServerResponse } from "node:http";

/**
 * Parse an HTTP request target (`req.url`) without throwing.
 *
 * The target comes straight from the peer, before any authentication, and
 * `new URL()` throws on targets such as `//`, `/\` or `//x:99999/`. The base
 * is fixed on purpose: the `Host` header is supplied by the peer as well, and
 * a malformed one (`a b`, `[`) makes `new URL()` throw in the same way.
 * Returns null when the target cannot be parsed.
 */
export function parseRequestUrl(rawUrl: string | undefined): URL | null {
  try {
    return new URL(rawUrl ?? "/", "http://localhost");
  } catch {
    return null;
  }
}

type RequestListener = (req: IncomingMessage, res: ServerResponse) => void;

function sendPlain(res: ServerResponse, status: number, body: string): void {
  try {
    if (res.headersSent) {
      res.destroy();
      return;
    }
    res.writeHead(status, { "Content-Type": "text/plain" });
    res.end(body);
  } catch {
    res.destroy();
  }
}

/**
 * Wrap an HTTP request listener so that no request can end the process.
 *
 * An exception that escapes a request listener is an uncaught exception, and
 * the Bridge exits on those. A request target that cannot be parsed is
 * answered with 400 before [listener] runs, so no handler ever sees one. Any
 * other synchronous exception is a bug in a handler: it is logged and
 * answered with 500 instead of taking every session down with it.
 */
export function guardRequestListener(
  listener: RequestListener,
): RequestListener {
  return (req, res) => {
    if (parseRequestUrl(req.url) === null) {
      sendPlain(res, 400, "Bad Request");
      return;
    }
    try {
      listener(req, res);
    } catch (err) {
      console.error("[bridge] HTTP request handler failed:", err);
      sendPlain(res, 500, "Internal Server Error");
    }
  };
}
