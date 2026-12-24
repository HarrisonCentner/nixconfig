import module from "./core.wasm";
import { instantiate, makeHandle } from "./glue.js";

const handle = makeHandle(instantiate(module));

export default { fetch: (request, env) => handle(request, env) };
