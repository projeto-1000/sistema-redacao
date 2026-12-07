"use client";

import { useCallback, useRef, useState } from "react";
import type { CorrectionPayload } from "@repo/types";
import { saveReviewWorkspace } from "@/app/actions/correction-reviews";

export function useReviewDraft(
  essayId: string,
  submissionId: string | null,
  initialRevision: number
) {
  const revision = useRef(initialRevision);
  const [error, setError] = useState<string | null>(null);
  const getRevision = useCallback(() => revision.current, []);
  const saveDraft = useCallback(
    async (payload: CorrectionPayload) => {
      try {
        const result = await saveReviewWorkspace(essayId, submissionId, payload, revision.current);
        if (!result.success || result.revision === undefined) {
          const message = result.error ?? "Não foi possível salvar o rascunho da revisão.";
          setError(message);
          throw new Error(message);
        }
        revision.current = result.revision;
        setError(null);
      } catch {
        const message =
          "Não foi possível salvar o rascunho. Verifique sua conexão e se a revisão foi alterada em outra aba antes de continuar.";
        setError(message);
        throw new Error(message);
      }
    },
    [essayId, submissionId]
  );
  return { saveDraft, getRevision, draftError: error };
}
