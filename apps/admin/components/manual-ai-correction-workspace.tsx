"use client";

import type { getManualAiCorrection } from "@/app/actions/ai-corrections";
import { approveManualAiCorrection } from "@/app/actions/correction-reviews";
import { useReviewDraft } from "@/hooks/use-review-draft";
import { EssayCorrectionWorkspace } from "@repo/ui/components/features/grading/components/essay-correction-workspace";

export function ManualAiCorrectionWorkspace({
  correction,
}: {
  correction: NonNullable<Awaited<ReturnType<typeof getManualAiCorrection>>>;
}) {
  const { saveDraft, getRevision, draftError } = useReviewDraft(
    correction.essay.id,
    null,
    correction.draftRevision
  );
  return (
    <div className="space-y-4">
      <p className="rounded-2xl border border-amber-200 bg-amber-50 p-4 text-sm text-amber-900">
        Você assumiu esta correção manualmente. A geração automática está interrompida para esta
        redação. Ao finalizar, a correção será aprovada por você e liberada ao aluno.
      </p>
      {draftError && (
        <p role="alert" className="rounded-xl bg-red-50 p-4 text-sm text-red-800">
          {draftError}
        </p>
      )}
      <EssayCorrectionWorkspace
        essay={correction.essay}
        initialDraft={correction.draft}
        onAutoSave={saveDraft}
        onSaveCorrection={(payload) =>
          approveManualAiCorrection(correction.jobId, payload, getRevision())
        }
        redirectPath="/redacoes-pendentes?tab=ia"
        saveButtonLabel="Finalizar e liberar correção"
        savingLabel="Finalizando..."
        successMessage="Correção manual concluída e enviada ao aluno."
      />
    </div>
  );
}
