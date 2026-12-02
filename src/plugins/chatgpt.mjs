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
    runtime = await ModelRuntime.create({ allowModelNetwork: false, modelsPath: null });
  } catch {
    return fail("Could not load the Pi SDK. Install Pi or set JF_PI_SDK to its dist/index.js.");
  }

  try {
    if (!runtime.isUsingOAuth("openai"))
      return fail("Sign in to OpenAI in Pi with /login. jf will not fall back to an API key.");
    const request = JSON.parse(Buffer.concat(chunks).toString("utf8"));
    const model = runtime.getPhysicalModel("openai", request.model);
    if (!model) return fail("This model is not available with Pi's OpenAI login. Check Pi's model list.");
    let checkedMax = false;
    let adjusted = false;
    const stream = runtime.streamSimple(model, request.context, {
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
      const detail = message.errorMessage ?? "";
      if (/\b(401|403)\b/.test(detail)) fail("ChatGPT authorization failed. Check your OpenAI login in Pi.");
      else if (/\b429\b/.test(detail)) fail("ChatGPT rate or subscription limit reached.");
      else fail("ChatGPT did not complete the response. Check your OpenAI login in Pi or retry.");
    }
  } catch {
    fail("The Pi SDK could not complete the ChatGPT request.");
  } finally {
    await runtime.settleCredentialWrites();
  }
}

await run();
