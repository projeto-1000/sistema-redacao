import { timingSafeEqual } from "node:crypto";
import { NextResponse } from "next/server";
import { processNextAiCorrectionJob } from "@/services/ai-correction";

export const runtime = "nodejs";
export const maxDuration = 300;
export const dynamic = "force-dynamic";

// One bounded job per invocation. Enable frequent scheduling only on the Pro plan.
export async function GET(request: Request) {
  const secret = process.env.CRON_SECRET;
  const received = request.headers.get("authorization") ?? "";
  const expected = secret ? `Bearer ${secret}` : "";
  if (
    !secret ||
    Buffer.byteLength(received) !== Buffer.byteLength(expected) ||
    !timingSafeEqual(Buffer.from(received), Buffer.from(expected))
  ) {
    return NextResponse.json({ error: "Não autorizado." }, { status: 401 });
  }
  if (process.env.AI_CORRECTION_PROCESSOR_ENABLED !== "true") {
    return NextResponse.json({ status: "disabled" }, { status: 503 });
  }
  try {
    return NextResponse.json(await processNextAiCorrectionJob(), {
      headers: { "Cache-Control": "no-store" },
    });
  } catch {
    console.error("[AI_CORRECTION_PROCESSOR_ERROR]");
    return NextResponse.json(
      { error: "Não foi possível processar a fila de correções." },
      { status: 503 }
    );
  }
}
