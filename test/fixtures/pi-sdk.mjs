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
    if (process.env.JF_TEST_REJECT_ACCESS === options.apiKey) {
      return {
        async *[Symbol.asyncIterator]() {},
        async result() {
          globalThis.fetch = async (url, init) => {
            assert.equal(init.redirect, "error");
            return new Response(null, { status: 401 });
          };
          await options.fetch(model.baseUrl + "/responses");
          return { stopReason: "error" };
        }
      };
    }
    options.onPayload({ reasoning: { effort: process.env.JF_TEST_EFFORT || options.reasoning } });
    return {
      async *[Symbol.asyncIterator]() { yield { type: "text_delta", delta: "fixture " }; },
      async result() {
        return {
          role: "assistant", provider: model.provider, model: model.id, stopReason: "stop",
          content: [{ type: "text", text: "fixture reply" }],
          usage: { input: 1, output: 2, cacheRead: 0, cacheWrite: 0, reasoning: 0, cost: { total: 0.012 } }
        };
      }
    };
  }
}
