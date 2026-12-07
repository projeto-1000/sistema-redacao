import "server-only";

import { claimedAiCorrectionJobSchema } from "@repo/validators";
import { createAdminClient } from "@/lib/admin";
import { generateAiCorrection, AiCorrectionResponseError } from "./generate";
import { AiCorrectionError, classifyAiCorrectionError } from "./policy";

export async function processNextAiCorrectionJob({
  supabase = createAdminClient(),
  generate = generateAiCorrection,
} = {}) {
  const { data, error } = await supabase.rpc("claim_ai_correction_job");
  if (error) throw new Error("ai_correction_claim_failed");
  const row: unknown = data?.[0];
  if (!row) return { status: "idle" as const };
  const parsed = claimedAiCorrectionJobSchema.safeParse(row);
  if (!parsed.success) {
    // A valid identity is needed to release a bad snapshot; otherwise its lease expires safely.
    if (
      typeof row === "object" &&
      row !== null &&
      "id" in row &&
      "lock_token" in row &&
      typeof row.id === "string" &&
      typeof row.lock_token === "string"
    ) {
      const { error: releaseError } = await supabase.rpc("fail_ai_correction_job", {
        p_job_id: row.id,
        p_lock_token: row.lock_token,
        p_error_code: "invalid_input",
        p_retryable: false,
      });
      if (releaseError) throw new Error("ai_correction_failure_save_failed");
    }
    throw new Error("ai_correction_invalid_job");
  }
  const job = parsed.data;
  try {
    const generated = await generate(job);
    const { data: finished, error: finishError } = await supabase.rpc("finish_ai_correction_job", {
      p_job_id: job.id,
      p_lock_token: job.lock_token,
      p_payload: generated.payload,
      p_response_id: generated.responseId,
      p_input_tokens: generated.inputTokens,
      p_output_tokens: generated.outputTokens,
    });
    if (finishError)
      throw new AiCorrectionResponseError(new AiCorrectionError("save_failed", true), generated);
    return { status: finished ? ("awaiting_review" as const) : ("superseded" as const) };
  } catch (error) {
    const failure = classifyAiCorrectionError(
      error instanceof AiCorrectionResponseError ? error.cause : error
    );
    const usage = error instanceof AiCorrectionResponseError ? error.usage : null;
    const { data: failed, error: failError } = await supabase.rpc("fail_ai_correction_job", {
      p_job_id: job.id,
      p_lock_token: job.lock_token,
      p_error_code: failure.code,
      p_retryable: failure.retryable,
      p_response_id: usage?.responseId ?? null,
      p_input_tokens: usage?.inputTokens ?? null,
      p_output_tokens: usage?.outputTokens ?? null,
    });
    if (failError) throw new Error("ai_correction_failure_save_failed");
    // Never include raw provider errors, student text or prompts in logs or HTTP responses.
    console.error("[AI_CORRECTION_ATTEMPT_FAILED]", { job_id: job.id, code: failure.code });
    return { status: failed ? ("attempt_failed" as const) : ("superseded" as const) };
  }
}
