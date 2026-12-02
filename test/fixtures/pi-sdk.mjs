import assert from "node:assert/strict";

export class ModelRuntime {
  static async create({ allowModelNetwork, modelsPath }) {
    assert.equal(allowModelNetwork, false);
    assert.equal(modelsPath, null);
    return new ModelRuntime();
  }
  isUsingOAuth(provider) {
    assert.equal(provider, "openai");
    return process.env.JF_TEST_OAUTH === "yes";
  }
  getPhysicalModel(provider, id) {
    assert.equal(provider, "openai");
    assert.equal(id, "gpt-6.2-sol");
    return { provider, id, contextWindow: 272_000 };
  }
  streamSimple(model, context, options) {
    assert.equal(options.reasoning, "max");
    assert.equal(context.messages[0].content, "probe");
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
  async settleCredentialWrites() {}
}
