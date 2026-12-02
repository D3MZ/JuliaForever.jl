import assert from "node:assert/strict";

export class ModelRuntime {
  static async create({ credentials, allowModelNetwork, modelsPath, refreshOnCreate }) {
    assert.equal(allowModelNetwork, false);
    assert.equal(modelsPath, null);
    assert.equal(refreshOnCreate, false);
    assert.equal(await credentials.read("openai"), undefined);
    assert.deepEqual(await credentials.list(), []);
    await assert.rejects(credentials.modify("openai"));
    return new ModelRuntime();
  }
  getPhysicalModel(provider, id) {
    assert.equal(provider, "openai");
    assert.equal(id, "gpt-6.2-sol");
    return { provider, id, api: "openai-responses", baseUrl: "https://api.openai.com/v1", contextWindow: 272_000 };
  }
  streamSimple(model, context, options) {
    assert.equal(options.reasoning, "max");
    assert.equal(context.messages[0].content, "probe");
    assert.match(options.apiKey, /^jf-fixture-access/);
    const scenario = process.env.JF_TEST_STREAM;
    const attempt = this.attempts = (this.attempts ?? 0) + 1;
    assert.ok(attempt <= 2);
    const status = process.env.JF_TEST_REJECT_ACCESS === options.apiKey ? 401 : scenario === "unavailable" ? 503 : 200;
    const dropped = (attempt === 1 && (scenario === "drop-once" || scenario === "partial")) || scenario === "drop-twice";
    const streamError = attempt === 1 && scenario === "server-error" ? "server_error" : scenario === "quota" ? "subscription_sharing_usage_limit_exceeded" : null;
    options.onPayload({ reasoning: { effort: process.env.JF_TEST_EFFORT || options.reasoning } });
    return {
      async *[Symbol.asyncIterator]() {
        globalThis.fetch = async (url, init) => {
          assert.equal(init.redirect, "error");
          return new Response(null, { status });
        };
        await options.fetch(model.baseUrl + "/responses");
        if (status === 200 && !streamError && (!dropped || scenario === "partial")) yield { type: "text_delta", delta: "fixture " };
        if (streamError) options.onProviderStreamEvent({ type: "response.failed", response: { error: { code: streamError } } });
      },
      async result() {
        if (status !== 200 || streamError) return { stopReason: "error", errorMessage: "private fixture details" };
        if (dropped) return { stopReason: "error", errorMessage: "OpenAI Responses stream ended before a terminal response event" };
        return {
          role: "assistant", provider: model.provider, model: model.id, stopReason: "stop",
          content: [{ type: "text", text: "fixture reply" }],
          usage: { input: 1, output: 2, cacheRead: 0, cacheWrite: 0, reasoning: 0, cost: { total: 0.012 } }
        };
      }
    };
  }
}
