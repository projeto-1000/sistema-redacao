import { getManualAiCorrection } from "@/app/actions/ai-corrections";
import { ManualAiCorrectionWorkspace } from "@/components/manual-ai-correction-workspace";
import { notFound } from "next/navigation";
import Link from "next/link";
import { ArrowLeft } from "lucide-react";

export default async function ManualAiCorrectionPage({
  params,
}: {
  params: Promise<{ id: string }>;
}) {
  const { id } = await params;
  const correction = await getManualAiCorrection(id);
  if (!correction) notFound();
  return (
    <div className="space-y-6 px-2 py-4 md:px-10 lg:px-12">
      <Link
        href="/redacoes-pendentes?tab=ia"
        className="flex w-fit items-center gap-2 text-sm text-slate-600"
      >
        <ArrowLeft className="size-4" /> Voltar para processamento
      </Link>
      <ManualAiCorrectionWorkspace correction={correction} />
    </div>
  );
}
