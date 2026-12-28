import {
  createServer,
  type IncomingMessage,
  type Server,
  type ServerResponse,
} from "node:http";
import { connect, type AddressInfo } from "node:net";
import { afterEach, describe, expect, it, vi } from "vitest";
import { handleAdminRequest, type AdminContext } from "./admin-api.js";
import { GalleryStore, type GalleryImageMeta } from "./gallery-store.js";
import { guardRequestListener, parseRequestUrl } from "./http-guard.js";
import { ImageStore } from "./image-store.js";
import { MediaStore } from "./media-store.js";
import { UploadStore } from "./upload-store.js";

/** Request targets Node's HTTP parser accepts and `new URL()` rejects. */
const UNPARSEABLE_TARGETS = [
  "//",
  "//?token=1",
  "//[",
  "//a:b",
  "//%",
  "/\\",
  "http://",
  "http://[",
  "//x:99999/",
];

/** `Host` values that make `new URL("/", "http://" + host)` throw. */
const MALFORMED_HOSTS = ["a b", "[", "[::1", "", "x:99999"];

describe("parseRequestUrl", () => {
  it("parses request targets on a fixed base", () => {
    expect(parseRequestUrl("/health")?.pathname).toBe("/health");
    expect(parseRequestUrl("/api/gallery?project=%2Ftmp%2Fp")?.pathname).toBe(
      "/api/gallery",
    );
    expect(
      parseRequestUrl("/api/gallery?project=%2Ftmp%2Fp")?.searchParams.get(
        "project",
      ),
    ).toBe("/tmp/p");
    expect(parseRequestUrl("/?token=abc")?.searchParams.get("token")).toBe(
      "abc",
    );
    expect(parseRequestUrl(undefined)?.pathname).toBe("/");
    expect(parseRequestUrl("")?.pathname).toBe("/");
  });

  it("keeps odd but parseable targets as they were", () => {
    expect(parseRequestUrl("*")?.pathname).toBe("/*");
    expect(parseRequestUrl("/%ZZ")?.pathname).toBe("/%ZZ");
    expect(parseRequestUrl("/a b")?.pathname).toBe("/a%20b");
    expect(parseRequestUrl("///x")?.pathname).toBe("/");
  });

  it("returns null instead of throwing", () => {
    for (const target of UNPARSEABLE_TARGETS) {
      expect(parseRequestUrl(target), target).toBeNull();
    }
  });
});

/** Send raw bytes and collect everything until the server closes. */
function rawRequest(port: number, bytes: string): Promise<string> {
  return new Promise((resolve, reject) => {
    const socket = connect({ host: "127.0.0.1", port });
    const chunks: Buffer[] = [];
    socket.setTimeout(3000, () => {
      reject(new Error("the server did not close the connection"));
      socket.destroy();
    });
    socket.on("data", (chunk: Buffer) => chunks.push(chunk));
    socket.on("error", reject);
    socket.on("close", () =>
      resolve(Buffer.concat(chunks).toString("latin1")),
    );
    socket.on("connect", () => socket.write(bytes));
  });
}

describe("guardRequestListener", () => {
  let server: Server | undefined;
  afterEach(() => {
    server?.close();
    server = undefined;
    vi.restoreAllMocks();
  });

  async function listen(
    listener: (req: IncomingMessage, res: ServerResponse) => void,
  ): Promise<number> {
    server = createServer(guardRequestListener(listener));
    await new Promise<void>((resolve) =>
      server!.listen(0, "127.0.0.1", resolve),
    );
    return (server.address() as AddressInfo).port;
  }

  it("answers 400 to a request target that cannot be parsed, before the listener runs", async () => {
    const listener = vi.fn((_req: IncomingMessage, res: ServerResponse) => {
      res.end("ok");
    });
    const port = await listen(listener);

    for (const target of UNPARSEABLE_TARGETS) {
      const response = await rawRequest(
        port,
        `GET ${target} HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n`,
      );
      expect(response, target).toMatch(/^HTTP\/1\.1 400 Bad Request\r\n/);
    }
    // The method and a missing Host header make no difference.
    expect(
      await rawRequest(
        port,
        "OPTIONS // HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n",
      ),
    ).toMatch(/^HTTP\/1\.1 400 /);
    expect(await rawRequest(port, "GET // HTTP/1.0\r\n\r\n")).toMatch(
      /^HTTP\/1\.1 400 /,
    );
    expect(listener).not.toHaveBeenCalled();

    // The server is still up, and a malformed Host header is not its concern.
    expect(
      await rawRequest(
        port,
        "GET /health HTTP/1.1\r\nHost: a b\r\nConnection: close\r\n\r\n",
      ),
    ).toMatch(/^HTTP\/1\.1 200 OK\r\n[^]*\r\n\r\nok$/);
    expect(listener).toHaveBeenCalledOnce();
  });

  it("answers 500 when the listener throws and keeps serving", async () => {
    const logged = vi.spyOn(console, "error").mockImplementation(() => {});
    const port = await listen((req, res) => {
      if (req.url === "/boom") throw new Error("handler bug");
      res.end("ok");
    });

    expect(
      await rawRequest(
        port,
        "GET /boom HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n",
      ),
    ).toMatch(/^HTTP\/1\.1 500 Internal Server Error\r\n/);
    expect(logged).toHaveBeenCalledWith(
      "[bridge] HTTP request handler failed:",
      expect.any(Error),
    );
    expect(
      await rawRequest(
        port,
        "GET /fine HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n",
      ),
    ).toMatch(/^HTTP\/1\.1 200 OK\r\n/);
  });

  it("drops the connection when the listener throws after it started the response", async () => {
    vi.spyOn(console, "error").mockImplementation(() => {});
    const port = await listen((_req, res) => {
      res.writeHead(200, { "Content-Type": "text/plain" });
      res.write("partial");
      throw new Error("handler bug");
    });

    // No "Connection: close": the request only ends because the socket is
    // destroyed instead of being left half-answered.
    const response = await rawRequest(
      port,
      "GET /boom HTTP/1.1\r\nHost: x\r\n\r\n",
    );
    expect(response).not.toContain("Internal Server Error");
    expect(
      await rawRequest(
        port,
        "GET // HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n",
      ),
    ).toMatch(/^HTTP\/1\.1 400 /);
  });
});

describe("HTTP handlers", () => {
  const stores: UploadStore[] = [];
  afterEach(async () => {
    await Promise.all(stores.splice(0).map((store) => store.dispose()));
  });

  function request(url: string, host = "x", method = "GET"): IncomingMessage {
    return { url, method, headers: { host } } as unknown as IncomingMessage;
  }
  /** Fails the test if a handler writes to it. */
  const untouched = {} as ServerResponse;

  it("leave a request target that cannot be parsed to the next handler", () => {
    const uploads = new UploadStore();
    stores.push(uploads);
    for (const target of UNPARSEABLE_TARGETS) {
      expect(
        handleAdminRequest(request(target), untouched, {} as AdminContext),
        target,
      ).toBe(false);
      expect(
        new ImageStore().handleRequest(request(target), untouched),
        target,
      ).toBe(false);
      expect(
        new MediaStore().handleRequest(request(target), untouched),
        target,
      ).toBe(false);
      expect(uploads.handleRequest(request(target), untouched), target).toBe(
        false,
      );
      expect(
        new GalleryStore().handleRequest(request(target), untouched),
        target,
      ).toBe(false);
    }
  });

  it("list the gallery without reading the Host header", () => {
    const meta = (id: string, projectPath: string): GalleryImageMeta => ({
      id,
      filename: `${id}.png`,
      mimeType: "image/png",
      projectPath,
      sourcePath: "base64_upload",
      addedAt: new Date(0).toISOString(),
      sizeBytes: 1,
    });
    const gallery = new GalleryStore();
    (gallery as any).index = [meta("one", "/tmp/p"), meta("two", "/tmp/q")];

    function list(url: string, host: string): { status: number; ids: string[] } {
      let status = 0;
      let body = "";
      const response = {
        writeHead(nextStatus: number) {
          status = nextStatus;
        },
        end(chunk: string) {
          body = chunk;
        },
      } as unknown as ServerResponse;
      expect(gallery.handleRequest(request(url, host), response)).toBe(true);
      const images = (JSON.parse(body) as { images: { id: string }[] }).images;
      return { status, ids: images.map((image) => image.id).sort() };
    }

    for (const host of [...MALFORMED_HOSTS, "evil.example", "127.0.0.1:8765"]) {
      expect(list("/api/gallery", host), host).toEqual({
        status: 200,
        ids: ["one", "two"],
      });
      expect(list("/api/gallery?project=%2Ftmp%2Fq", host), host).toEqual({
        status: 200,
        ids: ["two"],
      });
    }
  });
});
