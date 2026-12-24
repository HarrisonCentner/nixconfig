import jsffi from "./core_jsffi.js";
import { createWasiImports } from "./wasi.js";

const forwarded = [
  "Accept-Ranges",
  "Content-Length",
  "Content-Range",
  "ETag",
  "Last-Modified",
];
const bodies = {
  401: "unauthorized\n",
  404: "not found\n",
  405: "method not allowed\n",
  502: "storage unavailable\n",
};

// in the order Main.hs reads them
const settings = [
  "B2_ENDPOINT",
  "B2_REGION",
  "B2_BUCKET",
  "B2_KEY_ID",
  "B2_APP_KEY",
  "READER_RWZFS",
  "READER_ZYLPHIA",
  "READER_CI",
];

const headersFrom = (fields) => {
  const headers = new Headers();
  for (let i = 0; i + 1 < fields.length; i += 2)
    headers.set(fields[i], fields[i + 1]);
  return headers;
};

export const instantiate = (module) => {
  const hs = {};
  const instance = new WebAssembly.Instance(module, {
    wasi_snapshot_preview1: createWasiImports(() => instance.exports.memory),
    ghc_wasm_jsffi: jsffi(hs),
  });
  Object.assign(hs, instance.exports);
  instance.exports._initialize();
  return hs;
};

export const makeHandle = (hs) => async (request, env) => {
  const header = (name) => request.headers.get(name) ?? "";
  const path = new URL(request.url).pathname.slice(1);
  const [url, status, ...fields] = hs
    .decide(
      [
        new Date().toISOString().replace(/[-:]|\.\d+/g, ""),
        request.method,
        path,
        header("Authorization"),
        header("Range"),
        ...settings.map((name) => (env[name] ?? "").trim()),
      ].join("\n"),
    )
    .split("\n");
  if (!url)
    return new Response(bodies[status], {
      status: Number(status),
      headers: headersFrom(fields),
    });

  let b2;
  try {
    b2 = await fetch(
      new Request(url, {
        method: request.method,
        headers: headersFrom(fields),
      }),
    );
  } catch (error) {
    console.error("B2 unreachable", error);
    b2 = new Response(null, { status: 502 });
  }
  const [code, ...answer] = hs.respond(path, b2.status).split("\n");
  const headers = headersFrom(answer);
  if (code !== "200" && code !== "206")
    return new Response(bodies[code], { status: Number(code), headers });
  for (const name of forwarded)
    if (b2.headers.has(name)) headers.set(name, b2.headers.get(name));
  const encodeBody = headers.has("Content-Encoding") ? "manual" : "automatic";
  return new Response(b2.body, { status: Number(code), headers, encodeBody });
};
