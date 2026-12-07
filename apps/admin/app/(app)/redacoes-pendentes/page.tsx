import { PendingEssayFiltersBar } from "@/components/pending-essays-filters-bar";
import PendingEssaysTable from "@/components/pending-essays-table";
import CorrectionReviewQueue from "@/components/correction-review-queue";
import { getPendingCorrectionReviews } from "@/app/actions/correction-reviews";
import { parsePendingEssaysFilters } from "@/utils/parse-filters";
import { PageHeader } from "@repo/ui/components/page-header";
import { Skeleton } from "@repo/ui/components/skeleton";
import { Suspense } from "react";
import Link from "next/link";
import { getAiCorrectionQueue } from "@/app/actions/ai-corrections";
import { AiCorrectionQueue } from "@/components/ai-correction-queue";

export default async function PendingEssaysPage({
  searchParams,
}: {
  searchParams: Promise<{ [key: string]: string | string[] | undefined }>;
}) {
  const resolvedParams = await searchParams;
  const filters = parsePendingEssaysFilters(resolvedParams);
  const tabParam = Array.isArray(resolvedParams.tab) ? resolvedParams.tab[0] : resolvedParams.tab;
  const activeTab = tabParam === "revisoes" ? "revisoes" : tabParam === "ia" ? "ia" : "pendentes";

  const page = Number(resolvedParams?.page) || 1;
  const suspenseKey = JSON.stringify(resolvedParams);
  const [reviewQueueResult, aiQueueResult] = await Promise.all([
    getPendingCorrectionReviews({ page }),
    getAiCorrectionQueue(page),
  ]);

  return (
    <div className="min-h-dvh space-y-4 px-2 py-4 md:px-10 lg:px-12">
      <PageHeader
        title="Redações Pendentes"
        subtitle="Acompanhe as filas de correção e de revisão administrativa."
      />

      <nav
        role="tablist"
        aria-label="Filas administrativas de redações"
        className="flex w-fit max-w-full flex-wrap gap-1 rounded-2xl border border-slate-200 bg-slate-100 p-1"
      >
        <Link
          href="/redacoes-pendentes"
          role="tab"
          aria-selected={activeTab === "pendentes"}
          className={`rounded-xl px-4 py-2 text-sm font-bold transition-colors ${
            activeTab === "pendentes" ? "bg-white shadow-sm" : "text-slate-500 hover:text-slate-700"
          }`}
        >
          Redações pendentes
        </Link>
        <Link
          href="/redacoes-pendentes?tab=ia"
          role="tab"
          aria-selected={activeTab === "ia"}
          className={`rounded-xl px-4 py-2 text-sm font-bold transition-colors ${activeTab === "ia" ? "bg-white shadow-sm" : "text-slate-500 hover:text-slate-700"}`}
        >
          Processamento IA ({aiQueueResult.totalCount})
        </Link>
        <Link
          href="/redacoes-pendentes?tab=revisoes"
          role="tab"
          aria-selected={activeTab === "revisoes"}
          className={`rounded-xl px-4 py-2 text-sm font-bold transition-colors ${
            activeTab === "revisoes" ? "bg-white shadow-sm" : "text-slate-500 hover:text-slate-700"
          }`}
        >
          Aguardando revisão ({reviewQueueResult.totalCount})
        </Link>
      </nav>

      {activeTab === "pendentes" ? (
        <>
          <PendingEssayFiltersBar />

          <Suspense
            key={suspenseKey}
            fallback={<Skeleton className="mt-6 min-h-62.5 rounded-3xl bg-slate-200" />}
          >
            <PendingEssaysTable filters={filters} page={page} />
          </Suspense>
        </>
      ) : activeTab === "ia" ? (
        <AiCorrectionQueue result={aiQueueResult} />
      ) : (
        <CorrectionReviewQueue result={reviewQueueResult} />
      )}
    </div>
  );
}
