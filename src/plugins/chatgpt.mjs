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
    const signal = AbortSignal.timeout(300_000);
    for (let attempt = 0; ; attempt++) {
      let checkedMax = false, adjusted = false, streamed = false, status = 0, code;
      const stream = runtime.streamSimple(model, request.context, {
        // Only jf's current bearer is given to the SDK, never a refresh token.
        apiKey: request.access,
        async fetch(input, init) {
          const response = await fetch(input, { ...init, redirect: "error" });
          status = response.status;
          return response;
        },
        reasoning: request.thinking === "off" ? undefined : request.thinking,
        signal,
        onProviderStreamEvent(event) {
          if (event.type === "error") code = event.code;
          if (event.type === "response.failed") code = event.response?.error?.code;
        },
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
        if (event.type !== "text_delta") continue;
        streamed ||= !!event.delta;
        send("text", { text: event.delta });
      }
      const message = await stream.result();
      if (["stop", "toolUse", "length"].includes(message.stopReason)) {
        if (request.thinking === "max" && !checkedMax) return fail("Could not verify max thinking for this model.");
        return send("reply", { message, contextWindow: model.contextWindow });
      }
      // The SDK retries HTTP requests, but not failures inside a successful HTTP stream.
      // Retry once before exposing text; a completed reply is required to execute any tools.
      const interrupted = status === 200 && (code === "server_error" || code === "subscription_sharing_usage_unavailable" ||
        code === "subscription_sharing_user_unavailable" ||
        /\b(?:stream ended before a terminal response event|stream ended without a stop reason|terminated)\b/i.test(message.errorMessage ?? ""));
      if (interrupted && !streamed && !signal.aborted && attempt === 0) continue;

      // Use fixed diagnostics: raw provider error strings may contain request data.
      if (adjusted) return fail("This model does not accept max thinking. Choose another level with /thinking.");
      if (signal.aborted) return fail("The ChatGPT request timed out. Retry the request.");
      if (status === 401) return send("unauthorized", {});
      if (status === 403) return fail("ChatGPT did not grant access to this model. Check your subscription or run `jf login` to reconnect.");
      if (status === 429 || code === "subscription_sharing_usage_limit_exceeded" || code === "subscription_sharing_workplace_individual_usage_limit_exceeded")
        return fail("ChatGPT rate or subscription limit reached.");
      if (status >= 500) return fail(`ChatGPT is temporarily unavailable (HTTP ${status}). Try again shortly.`);
      if (status >= 400) return fail(`ChatGPT rejected the request (HTTP ${status}).`);
      if (interrupted) return fail(streamed ? "The ChatGPT stream was interrupted after the reply began. Retry the request." :
        "The ChatGPT stream was interrupted again after retrying. Try again shortly.");
      return fail("ChatGPT did not complete the response. Retry the request.");
    }
  } catch {
    fail("The Pi SDK could not complete the ChatGPT request.");
  }
}

await run();
