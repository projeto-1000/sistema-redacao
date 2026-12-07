import { aiCorrectionResponseSchema, validateCorrectionForEssay } from "@repo/validators";

export class AiCorrectionError extends Error {
  constructor(
    public readonly code: string,
    public readonly retryable: boolean
  ) {
    super(code);
    this.name = "AiCorrectionError";
  }
}

export function buildAiCorrectionPayload(
  value: unknown,
  content: string,
  createId: () => string = () => crypto.randomUUID()
) {
  const result = aiCorrectionResponseSchema.safeParse(value);
  if (!result.success) throw new AiCorrectionError("invalid_response", true);

  const highlights = result.data.highlights.map(({ occurrence, ...highlight }) => {
    let startIndex = -1;
    let searchFrom = 0;
    for (let index = 0; index <= occurrence; index++) {
      startIndex = content.indexOf(highlight.text, searchFrom);
      if (startIndex < 0) throw new AiCorrectionError("invalid_response", true);
      searchFrom = startIndex + 1;
    }
    return {
      ...highlight,
      id: createId(),
      startIndex,
      endIndex: startIndex + highlight.text.length,
    };
  });
  const validated = validateCorrectionForEssay({ ...result.data, highlights }, content);
  if (!validated.success) throw new AiCorrectionError("invalid_response", true);
  return validated.data;
}

export function classifyAiCorrectionError(error: unknown): AiCorrectionError {
  if (error instanceof AiCorrectionError) return error;
  if (error instanceof SyntaxError) return new AiCorrectionError("invalid_response", true);
  if (
    error instanceof Error &&
    (error.name === "APIConnectionTimeoutError" || error.name === "AbortError")
  ) {
    return new AiCorrectionError("request_timed_out", true);
  }
  if (typeof error === "object" && error !== null && "status" in error) {
    const status = error.status;
    if (status === 401 || status === 403)
      return new AiCorrectionError("provider_auth_error", false);
    if (status === 429) return new AiCorrectionError("provider_rate_limited", true);
    if (typeof status === "number" && status >= 500)
      return new AiCorrectionError("provider_unavailable", true);
    if (typeof status === "number" && status >= 400)
      return new AiCorrectionError("provider_request_error", false);
  }
  return new AiCorrectionError("processing_failed", true);
}
