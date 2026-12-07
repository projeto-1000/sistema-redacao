"use client";

import { useState, useTransition } from "react";
import { useRouter } from "next/navigation";
import Link from "next/link";
import { toast } from "sonner";
import { RefreshCw } from "lucide-react";
import { Button } from "@repo/ui/components/button";
import { TablePagination } from "@repo/ui/components/table-pagination";
import { recoverAiCorrection, type getAiCorrectionQueue } from "@/app/actions/ai-corrections";
import type { AiCorrectionJobStatus } from "@repo/types";

const STATUS_LABELS: Record<AiCorrectionJobStatus, string> = {
  queued: "Na fila",
  processing: "Gerando correção",
  retry_wait: "Aguardando nova tentativa",
  failed: "Precisa de atenção",
  awaiting_review: "Aguardando revisão",
  manual: "Em correção manual",
  completed: "Concluída",
  cancelled: "Cancelada",
};

function failureMessage(code: string | null) {
  switch (code) {
    case "configuration_missing":
    case "provider_auth_error":
    case "provider_request_error":
    case "unsupported_prompt_version":
      return "A configuração da geração precisa ser verificada antes de tentar novamente.";
    case "invalid_response":
    case "incomplete_response":
      return "A geração não produziu uma correção completa e válida.";
    case "provider_refusal":
      return "Não foi possível gerar uma proposta para este texto.";
    default:
      return "Não foi possível concluir a geração. Você pode tentar novamente ou corrigir manualmente.";
  }
}

export function AiCorrectionQueue({
  result,
}: {
  result: Awaited<ReturnType<typeof getAiCorrectionQueue>>;
}) {
  const router = useRouter();
  const [pending, startTransition] = useTransition();
  const [activeJob, setActiveJob] = useState<string | null>(null);
  const recover = (jobId: string, action: "retry" | "manual") => {
    if (pending) return;
    setActiveJob(jobId);
    startTransition(async () => {
      try {
        const response = await recoverAiCorrection(jobId, action);
        if (!response.success) {
          toast.error(response.error);
          return;
        }
        if (action === "manual") router.push(`/redacoes-pendentes/ia/${jobId}`);
        else {
          toast.success("Nova tentativa adicionada à fila.");
          router.refresh();
        }
      } catch {
        toast.error("Não foi possível executar a ação. Tente novamente.");
      } finally {
        setActiveJob(null);
      }
    });
  };
  return (
    <div className="space-y-4">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <p className="text-sm text-slate-600">
          As propostas concluídas aparecem em “Aguardando revisão”.
        </p>
        <Button variant="outline" onClick={() => router.refresh()} disabled={pending}>
          <RefreshCw className="size-4" /> Atualizar fila
        </Button>
      </div>
      {result.error ? (
        <p role="alert" className="rounded-xl bg-red-50 p-5 text-red-800">
          {result.error}
        </p>
      ) : result.jobs.length === 0 ? (
        <p className="rounded-3xl border bg-white p-8 text-center text-slate-500">
          Nenhuma redação em processamento no momento.
        </p>
      ) : (
        <div className="divide-y overflow-hidden rounded-3xl border border-slate-200 bg-white">
          {result.jobs.map((job) => (
            <div key={job.id} className="space-y-3 p-5 sm:p-6">
              <div className="flex flex-wrap items-start justify-between gap-3">
                <div>
                  <p className="font-bold text-slate-800">{job.title}</p>
                  <p className="text-sm text-slate-500">{job.studentName}</p>
                </div>
                <span
                  className={`rounded-full px-3 py-1 text-xs font-bold ${job.status === "failed" ? "bg-red-50 text-red-800" : "bg-violet-50 text-violet-800"}`}
                >
                  {STATUS_LABELS[job.status]}
                </span>
              </div>
              {job.status === "failed" && (
                <>
                  <p className="text-sm text-slate-600">{failureMessage(job.errorCode)}</p>
                  <div className="flex flex-wrap gap-2">
                    <Button
                      variant="outline"
                      disabled={pending}
                      isLoading={pending && activeJob === job.id}
                      onClick={() => recover(job.id, "retry")}
                    >
                      Tentar novamente
                    </Button>
                    <Button disabled={pending} onClick={() => recover(job.id, "manual")}>
                      Corrigir manualmente
                    </Button>
                  </div>
                </>
              )}
              {job.status === "manual" &&
                (job.isOwnManualCorrection ? (
                  <Button asChild variant="outline">
                    <Link href={`/redacoes-pendentes/ia/${job.id}`}>Continuar correção manual</Link>
                  </Button>
                ) : (
                  <p className="text-sm text-slate-500">Atribuída a outro administrador.</p>
                ))}
            </div>
          ))}
        </div>
      )}
      <TablePagination totalPages={result.totalPages} />
    </div>
  );
}
