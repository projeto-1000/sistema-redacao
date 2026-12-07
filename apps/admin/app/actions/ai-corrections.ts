"use server";

import { createClient } from "@/lib/server";
import { getEssayById } from "@/app/actions/essays";
import { revalidatePath } from "next/cache";
import { draftCorrectionSchema } from "@repo/validators";
import type { AiCorrectionJobStatus } from "@repo/types";

export interface AiCorrectionQueueItem {
  id: string;
  essayId: string;
  title: string;
  studentName: string;
  status: AiCorrectionJobStatus;
  attempts: number;
  errorCode: string | null;
  isOwnManualCorrection: boolean;
}

interface QueueJobRow {
  id: string;
  essay_id: string;
  status: AiCorrectionJobStatus;
  attempt_count: number;
  last_error_code: string | null;
  manual_reviewer_id: string | null;
  essay: { title: string; student: { full_name: string } | null };
}

export async function getAiCorrectionQueue(page: number = 1) {
  const supabase = await createClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user) return { jobs: [], totalCount: 0, totalPages: 0, error: "Usuário não autenticado." };
  const currentPage = Number.isInteger(page) && page > 0 ? page : 1;
  const { data, count, error } = await supabase
    .from("ai_correction_jobs")
    .select(
      `id, essay_id, status, attempt_count, last_error_code, manual_reviewer_id,
      essay:essays!ai_correction_jobs_essay_id_fkey(title, student:profiles!essays_student_id_fkey(full_name))`,
      { count: "exact" }
    )
    .in("status", ["queued", "processing", "retry_wait", "failed", "manual"])
    .order("created_at", { ascending: true })
    .range((currentPage - 1) * 10, currentPage * 10 - 1);
  if (error)
    return {
      jobs: [],
      totalCount: 0,
      totalPages: 0,
      error: "Não foi possível carregar o processamento das correções.",
    };
  const jobs: AiCorrectionQueueItem[] = ((data ?? []) as unknown as QueueJobRow[]).map((job) => ({
    id: job.id,
    essayId: job.essay_id,
    title: job.essay.title,
    studentName: job.essay.student?.full_name ?? "Aluno não identificado",
    status: job.status,
    attempts: job.attempt_count,
    errorCode: job.last_error_code,
    isOwnManualCorrection: job.manual_reviewer_id === user.id,
  }));
  return { jobs, totalCount: count ?? 0, totalPages: Math.ceil((count ?? 0) / 10), error: null };
}

export async function recoverAiCorrection(jobId: string, action: "retry" | "manual") {
  if (action !== "retry" && action !== "manual") return { success: false, error: "Ação inválida." };
  const supabase = await createClient();
  const { data, error } = await supabase.rpc("manage_failed_ai_correction", {
    p_job_id: jobId,
    p_action: action,
  });
  if (error || typeof data !== "string") {
    return {
      success: false,
      error:
        "Não foi possível executar a ação. Atualize a fila e verifique se o processamento está habilitado.",
    };
  }
  revalidatePath("/redacoes-pendentes");
  return { success: true };
}

export async function getManualAiCorrection(jobId: string) {
  const supabase = await createClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user) return null;
  const { data: job, error } = await supabase
    .from("ai_correction_jobs")
    .select("id, essay_id")
    .eq("id", jobId)
    .eq("status", "manual")
    .eq("manual_reviewer_id", user.id)
    .maybeSingle();
  if (error) throw new Error("Não foi possível recuperar a correção manual.");
  if (!job) return null;
  const [essay, workspaceResult] = await Promise.all([
    getEssayById(job.essay_id),
    supabase
      .from("correction_review_workspaces")
      .select("payload, revision")
      .eq("essay_id", job.essay_id)
      .is("submission_id", null)
      .eq("reviewer_id", user.id)
      .maybeSingle(),
  ]);
  if (workspaceResult.error) throw new Error("Não foi possível recuperar o rascunho.");
  const workspace = workspaceResult.data;
  const draft = workspace ? draftCorrectionSchema.safeParse(workspace.payload) : null;
  if (draft && !draft.success) throw new Error("O rascunho contém dados inválidos.");
  if (!essay) return null;
  return {
    jobId: job.id,
    essay,
    draft: draft?.success ? draft.data : null,
    draftRevision: workspace?.revision ?? 0,
  };
}
