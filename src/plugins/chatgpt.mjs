import { readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";

const send = (kind, value) => process.stdout.write(JSON.stringify({ kind, ...value }) + "\n");
const fail = (message) => send("error", { message });

function sdkPath() {
  if (process.env.JF_PI_SDK) return resolve(process.env.JF_PI_SDK);
  const root = process.env.PI_MANAGED_INSTALL_ROOT || join(homedir(), ".pi", "agent", "install");
  const version = readFileSync(join(root, "current-version"), "utf8").trim();
  if (!/^[0-9][0-9A-Za-z._+-]*$/.test(version)) throw new Error("Invalid Pi version");
  return join(root, "releases", version, "node_modules", "@earendil-works", "pi-coding-agent", "dist", "index.js");
}

async function run() {
  // Drain the request before returning an SDK or login error, so the caller
  // can finish writing the packet without a broken pipe.
  const chunks = [];
  for await (const chunk of process.stdin) chunks.push(chunk);
  let runtime;
  try {
    const { ModelRuntime } = await import(pathToFileURL(sdkPath()));
    // The SDK handles model metadata and streaming, not authentication.
    // Providing a store prevents it from opening any Pi auth.json.
    const credentials = {
      async read() { return undefined; },
      async list() { return []; },
      async modify() { throw new Error("Credentials are managed by jf"); },
      async delete() { throw new Error("Credentials are managed by jf"); },
    };
    runtime = await ModelRuntime.create({
      credentials, allowModelNetwork: false, modelsPath: null, refreshOnCreate: false,
    });
  } catch {
    return fail("Could not load the Pi SDK. Install Pi or set JF_PI_SDK to its dist/index.js.");
  }

  try {
    const request = JSON.parse(Buffer.concat(chunks).toString("utf8"));
    if (typeof request.access !== "string" || !/^[!-~]+$/.test(request.access) || request.access.startsWith("sk-"))
      return fail("Run `jf login` to sign in with ChatGPT. Subscription mode will not fall back to an API key.");
    const model = runtime.getPhysicalModel("openai", request.model);
    if (!model || model.api !== "openai-responses" || model.baseUrl !== "https://api.openai.com/v1")
      return fail("This model is not available for ChatGPT subscription inference. Check the installed SDK's OpenAI model list.");
    let checkedMax = false;
    let adjusted = false;
    let status = 0;
    const stream = runtime.streamSimple(model, request.context, {
      // This is the same bearer the SDK's OAuth toAuth() would give the
      // Responses client. Supplying it explicitly avoids any SDK refresh.
      apiKey: request.access,
      async fetch(input, init) {
        const response = await fetch(input, { ...init, redirect: "error" });
        status = response.status;
        return response;
      },
      reasoning: request.thinking === "off" ? undefined : request.thinking,
      signal: AbortSignal.timeout(300_000),
      onPayload(payload) {
        if (request.thinking !== "max") return;
        checkedMax = payload.reasoning?.effort === "max";
        if (!checkedMax) {
          adjusted = true;
          throw new Error("The provider did not accept max effort");
        }
      }
    });
    for await (const event of stream) {
      if (event.type === "text_delta") send("text", { text: event.delta });
    }
    const message = await stream.result();
    if (["stop", "toolUse", "length"].includes(message.stopReason)) {
      if (request.thinking === "max" && !checkedMax) return fail("Could not verify max thinking for this model.");
      send("reply", { message, contextWindow: model.contextWindow });
    } else if (adjusted) {
      fail("This model does not accept max thinking. Choose another level with /thinking.");
    } else {
      // Provider diagnostics may contain request data; do not print them.
      if (status === 401) send("unauthorized", {});
      else if (status === 403) fail("ChatGPT did not grant access to this model. Check your subscription or run `jf login` to reconnect.");
      else if (status === 429) fail("ChatGPT rate or subscription limit reached.");
      else fail("ChatGPT did not complete the response. Retry the request.");
    }
  } catch {
    fail("The Pi SDK could not complete the ChatGPT request.");
  }
}

await run();
