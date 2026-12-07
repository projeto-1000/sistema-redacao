import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { Script } from "node:vm";
import test from "node:test";
import { Buffer } from "node:buffer";
import ts from "typescript";

const validatorRequire = createRequire(
  new URL("../../../../packages/validators/package.json", import.meta.url)
);

// Compile the actual implementation; mock only server, database and provider boundaries.
function loadModule(path, modules = {}, env = {}) {
  const source = readFileSync(new URL(path, import.meta.url), "utf8");
  const { outputText } = ts.transpileModule(source, {
    compilerOptions: {
      module: ts.ModuleKind.CommonJS,
      target: ts.ScriptTarget.ES2022,
      esModuleInterop: true,
    },
  });
  const exports = {};
  new Script(outputText, { filename: path }).runInNewContext({
    exports,
    Error,
    SyntaxError,
    JSON,
    crypto: globalThis.crypto,
    process: { env },
    console: { error() {} },
    Buffer,
    Response,
    Request,
    require(id) {
      if (id === "server-only") return {};
      if (id === "zod") return validatorRequire(id);
      if (!(id in modules)) throw new Error(`Unmocked dependency: ${id}`);
      return modules[id];
    },
  });
  return exports;
}

const validators = loadModule("../../../../packages/validators/src/correction.ts");
const policy = loadModule("./policy.ts", { "@repo/validators": validators });
const content = "🙂 A educação transforma. A educação transforma.";
const correction = () => ({
  scores: { c1: 160, c2: 160, c3: 120, c4: 160, c5: 120 },
  comments: {
    c1: "Linguagem.",
    c2: "Tema.",
    c3: "Argumentação.",
    c4: "Coesão.",
    c5: "Intervenção.",
  },
  general_comment: "Desenvolva os argumentos.",
  main_bottleneck: "Argumentação pouco desenvolvida.",
  next_essay_priorities: ["Desenvolver os argumentos."],
  rewrite_tasks: ["Detalhar a conclusão."],
  highlights: [
    { text: "A educação transforma.", compId: "c3", comment: "Explique como.", occurrence: 1 },
  ],
});
const job = {
  id: "10000000-0000-4000-8000-000000000001",
  essay_id: "10000000-0000-4000-8000-000000000002",
  lock_token: "10000000-0000-4000-8000-000000000003",
  model: "gpt-6.2-sol",
  prompt_version: "essay-correction-v1",
  methodology: "Metodologia fictícia para teste.",
  methodology_version: "fixture-v1",
  source_content: content,
  topic_snapshot: { title: "Educação", motivational_texts: [] },
};

test("anchors a repeated quote at its selected occurrence using JavaScript UTF-16 offsets", () => {
  const payload = policy.buildAiCorrectionPayload(correction(), content, () => "highlight-1");
  const highlight = payload.highlights[0];
  assert.equal(highlight.startIndex, content.lastIndexOf(highlight.text));
  assert.equal(content.slice(highlight.startIndex, highlight.endIndex), highlight.text);
  assert.equal(validators.validateCorrectionForEssay(payload, content).success, true);
});

test("rejects invented quotations, nonexistent occurrences, invalid scores and missing feedback", () => {
  for (const mutate of [
    (value) => {
      value.highlights[0].text = "Trecho inventado";
    },
    (value) => {
      value.highlights[0].occurrence = 2;
    },
    (value) => {
      value.scores.c1 = 150;
    },
    (value) => {
      value.comments.c2 = "";
    },
    (value) => {
      value.highlights[0].comment = "";
    },
    (value) => {
      value.next_essay_priorities = [];
    },
  ]) {
    const input = correction();
    mutate(input);
    assert.throws(
      () => policy.buildAiCorrectionPayload(input, content),
      (error) => error.code === "invalid_response"
    );
  }
});

test("rejects mismatched offsets and duplicate IDs when editing a generated correction", () => {
  const payload = policy.buildAiCorrectionPayload(correction(), content, () => "same-id");
  payload.highlights.push({ ...payload.highlights[0] });
  assert.equal(validators.validateCorrectionForEssay(payload, content).success, false);
  payload.highlights.pop();
  payload.highlights[0].startIndex++;
  assert.equal(validators.validateCorrectionForEssay(payload, content).success, false);
});

test("the provider schema uses required properties and rejects additional properties recursively", () => {
  function check(schema) {
    if (schema.type === "object") {
      assert.equal(schema.additionalProperties, false);
      assert.deepEqual([...schema.required].sort(), Object.keys(schema.properties).sort());
      for (const child of Object.values(schema.properties)) check(child);
    }
    if (schema.items) check(schema.items);
  }
  check(validators.createAiCorrectionResponseJsonSchema());
});

test("drafts allow incomplete feedback but finalized corrections do not", () => {
  const payload = policy.buildAiCorrectionPayload(correction(), content);
  payload.comments.c1 = "";
  assert.equal(validators.draftCorrectionSchema.safeParse(payload).success, true);
  assert.equal(validators.finalCorrectionSchema.safeParse(payload).success, false);
});

function generationFixture(response) {
  let request;
  let options;
  const generation = loadModule(
    "./generate.ts",
    {
      openai: {
        __esModule: true,
        default: class {
          constructor(config) {
            options = config;
          }
          responses = {
            create: async (value) => {
              request = value;
              return response;
            },
          };
        },
      },
      "@repo/validators": validators,
      "./policy": policy,
    },
    { OPENAI_API_KEY: "fixture-only-not-a-key" }
  );
  return {
    generation,
    run: () => generation.generateAiCorrection(job),
    request: () => request,
    options: () => options,
  };
}

function completedResponse(overrides = {}) {
  return {
    id: "resp_fixture",
    status: "completed",
    output: [],
    output_text: JSON.stringify(correction()),
    usage: { input_tokens: 100, output_tokens: 200 },
    ...overrides,
  };
}

test("the real generation adapter uses the selected model, medium reasoning, strict schema and bounded SDK calls", async () => {
  const fixture = generationFixture(completedResponse());
  const result = await fixture.run();
  assert.equal(result.responseId, "resp_fixture");
  assert.equal(fixture.request().model, "gpt-6.2-sol");
  assert.equal(fixture.request().reasoning.effort, "medium");
  assert.equal(fixture.request().store, false);
  assert.equal(fixture.request().text.format.strict, true);
  assert.equal(fixture.options().maxRetries, 0);
  assert.equal(fixture.options().timeout, 240000);
  const input = JSON.parse(fixture.request().input[0].content[0].text);
  assert.equal(input.essay, content);
  assert.ok(!("student_id" in input));
});

test("invalid or refused completions retain billable usage without exposing response text", async () => {
  for (const [response, expectedCode, retryable] of [
    [completedResponse({ output_text: "invalid-json" }), "invalid_response", true],
    [completedResponse({ status: "incomplete" }), "incomplete_response", true],
    [
      completedResponse({
        output: [{ type: "message", content: [{ type: "refusal", refusal: "private response" }] }],
      }),
      "provider_refusal",
      false,
    ],
  ]) {
    const fixture = generationFixture(response);
    await assert.rejects(fixture.run, (error) => {
      assert.ok(error instanceof fixture.generation.AiCorrectionResponseError);
      assert.equal(error.usage.outputTokens, 200);
      const failure = policy.classifyAiCorrectionError(error.cause);
      assert.equal(failure.code, expectedCode);
      assert.equal(failure.retryable, retryable);
      assert.ok(!error.message.includes("private response"));
      return true;
    });
  }
});

function processorFixture({
  claim = [job],
  finish = true,
  finishError = null,
  generateError = null,
  fail = true,
} = {}) {
  const calls = [];
  const ResponseError = generationFixture(completedResponse()).generation.AiCorrectionResponseError;
  const supabase = {
    async rpc(name, args) {
      calls.push({ name, args });
      if (name === "claim_ai_correction_job") return { data: claim, error: null };
      if (name === "finish_ai_correction_job") return { data: finish, error: finishError };
      if (name === "fail_ai_correction_job") return { data: fail, error: null };
      throw new Error(`Unexpected RPC ${name}`);
    },
  };
  let generations = 0;
  const generate = async () => {
    generations++;
    if (generateError) throw generateError;
    return {
      payload: policy.buildAiCorrectionPayload(correction(), content),
      responseId: "resp_test",
      inputTokens: 100,
      outputTokens: 200,
    };
  };
  const processor = loadModule("./index.ts", {
    "@repo/validators": validators,
    "@/lib/admin": { createAdminClient: () => supabase },
    "./generate": { generateAiCorrection: generate, AiCorrectionResponseError: ResponseError },
    "./policy": policy,
  });
  return {
    run: () => processor.processNextAiCorrectionJob({ supabase, generate }),
    calls,
    generations: () => generations,
  };
}

test("an empty or concurrency-limited queue never calls the provider", async () => {
  const fixture = processorFixture({ claim: [] });
  assert.equal((await fixture.run()).status, "idle");
  assert.equal(fixture.generations(), 0);
});

test("a successful generation is stored for review with its lease, usage and provider ID", async () => {
  const fixture = processorFixture();
  assert.equal((await fixture.run()).status, "awaiting_review");
  assert.equal(fixture.calls.length, 2);
  const finish = fixture.calls[1];
  assert.equal(finish.name, "finish_ai_correction_job");
  assert.equal(finish.args.p_lock_token, job.lock_token);
  assert.equal(finish.args.p_response_id, "resp_test");
  assert.equal(finish.args.p_input_tokens, 100);
  assert.equal(finish.args.p_output_tokens, 200);
  assert.ok(!fixture.calls.some((call) => /credit|approve|submit_essay/.test(call.name)));
});

test("failure to persist a completed generation retains its usage for the retry audit", async () => {
  const fixture = processorFixture({
    finishError: { message: "database temporarily unavailable" },
  });
  assert.equal((await fixture.run()).status, "attempt_failed");
  const failed = fixture.calls[2];
  assert.equal(failed.args.p_error_code, "save_failed");
  assert.equal(failed.args.p_response_id, "resp_test");
  assert.equal(failed.args.p_output_tokens, 200);
});

test("a cancelled or superseded lease is not published or retried by the worker", async () => {
  const fixture = processorFixture({ finish: false });
  assert.equal((await fixture.run()).status, "superseded");
  assert.equal(fixture.calls.length, 2);
});

test("rate limiting is retryable; authentication failures stop automatic retries", async () => {
  for (const [status, expectedCode, retryable] of [
    [429, "provider_rate_limited", true],
    [401, "provider_auth_error", false],
  ]) {
    const fixture = processorFixture({
      generateError: { status, message: "Do not expose this provider error" },
    });
    assert.equal((await fixture.run()).status, "attempt_failed");
    assert.equal(fixture.calls[1].name, "fail_ai_correction_job");
    assert.equal(fixture.calls[1].args.p_error_code, expectedCode);
    assert.equal(fixture.calls[1].args.p_retryable, retryable);
    assert.ok(!JSON.stringify(fixture.calls).includes("Do not expose"));
  }
});

test("an invalid claimed input is released without calling OpenAI", async () => {
  const fixture = processorFixture({ claim: [{ ...job, methodology: "" }] });
  await assert.rejects(fixture.run, /ai_correction_invalid_job/);
  assert.equal(fixture.generations(), 0);
  assert.equal(fixture.calls[1].args.p_retryable, false);
});

test("HTTP processor authenticates before processing and respects its kill switch", async () => {
  let calls = 0;
  const modules = {
    "node:crypto": createRequire(import.meta.url)("node:crypto"),
    "next/server": { NextResponse: { json: (body, init) => Response.json(body, init) } },
    "@/services/ai-correction": {
      processNextAiCorrectionJob: async () => {
        calls++;
        return { status: "idle" };
      },
    },
  };
  const env = { CRON_SECRET: "fixture-only", AI_CORRECTION_PROCESSOR_ENABLED: "true" };
  const route = loadModule("../../app/api/ai-corrections/process/route.ts", modules, env);
  for (const authorization of ["", "Bearer incorrect", "Bearer ãããããã"]) {
    const response = await route.GET(
      new Request("https://example.test/api/ai-corrections/process", { headers: { authorization } })
    );
    assert.equal(response.status, 401);
  }
  assert.equal(calls, 0);
  const request = () =>
    new Request("https://example.test/api/ai-corrections/process", {
      headers: { authorization: "Bearer fixture-only" },
    });
  env.AI_CORRECTION_PROCESSOR_ENABLED = "false";
  assert.equal((await route.GET(request())).status, 503);
  assert.equal(calls, 0);
  env.AI_CORRECTION_PROCESSOR_ENABLED = "true";
  assert.equal((await route.GET(request())).status, 200);
  assert.equal(calls, 1);
});

test("proxy bypass applies only to the authenticated processor endpoint", async () => {
  let sessionChecks = 0;
  const proxy = loadModule("../../proxy.ts", {
    "next/server": { NextResponse: { next: () => ({ next: true }) } },
    "@/lib/session": {
      updateSession: async () => {
        sessionChecks++;
        return { session: true };
      },
    },
  });
  await proxy.proxy({ nextUrl: { pathname: "/api/ai-corrections/process" } });
  assert.equal(sessionChecks, 0);
  await proxy.proxy({ nextUrl: { pathname: "/api/ai-corrections/process-extra" } });
  assert.equal(sessionChecks, 1);
});
