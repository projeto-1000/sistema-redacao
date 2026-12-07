export type ThematicAxis =
  | "Meio Ambiente"
  | "Questões Sociais"
  | "Saúde"
  | "Cultura"
  | "Direitos e Cidadania"
  | "Educação"
  | "Tecnologia"
  | "Economia";
export interface MotivationalText {
  id: string;
  topic_id: string;
  text_number: number;
  body_text: string | null;
  image_url: string | null;
  source_reference: string | null;
}
export interface EssayTopic {
  id: string;
  title: string;
  axis: ThematicAxis;
  source_type: "ENEM" | "AUTORAL" | "ENEM PPL/Reaplicação";
  source_year: number | null;
  active: boolean;
  created_at: string;
}
export interface EssayTopicDetail extends EssayTopic {
  motivational_texts: MotivationalText[];
}

export type UserRole = "STUDENT" | "ADMIN" | "TEACHER";

export type UserStatus = "active" | "inactive" | "blocked" | "pending";
export interface UserData {
  id: string;
  name: string;
  email: string;
  credits: number;
  avatarUrl: string | null;
  role: UserRole;
  onboarding_completed: boolean;
}

export type EssayStatus = "draft" | "pending" | "correcting" | "corrected" | "returned" | "draft";

export interface Essay {
  id: string;
  student_id: string;
  title: string;
  thematic_axis: string;
  content: string;
  best_essay_consent: boolean;
  pedagogical_use_consent: boolean;
  submission_date: string;
  status: EssayStatus;
  credit_cost: number;
  teacher_id: string | null;
  correction_date: string | null;
  general_comment: string | null;
  score_c1: number;
  score_c2: number;
  score_c3: number;
  score_c4: number;
  score_c5: number;
  total_score: number;
  comment_c1: string | null;
  comment_c2: string | null;
  comment_c3: string | null;
  comment_c4: string | null;
  comment_c5: string | null;
  created_at: string;
  updated_at: string;
}

export interface Competencies {
  id: number;
  name: string;
  description: string;
  score: number;
  comment: string | null;
}
// export interface CorrectionPayload {
//   scores: Record<string, number>;
//   comments: Record<string, string>;
//   general_comment: string;
//   highlights: {
//     id: string;
//     text: string;
//     compId: string;
//   }[];
// }

export type CorrectionCompetencyId = "c1" | "c2" | "c3" | "c4" | "c5";
export type CorrectionSource = "teacher" | "ai" | "admin";

export interface CorrectionHighlight {
  id: string;
  text: string;
  compId: CorrectionCompetencyId;
  comment: string;
  /** Inclusive UTF-16 offset in the original essay content. */
  startIndex: number;
  /** Exclusive UTF-16 offset in the original essay content. */
  endIndex: number;
}

export interface CorrectionPayload {
  scores: Record<CorrectionCompetencyId, number>;
  comments: Record<CorrectionCompetencyId, string>;
  general_comment: string;
  main_bottleneck: string;
  next_essay_priorities: string[];
  rewrite_tasks: string[];
  highlights: CorrectionHighlight[];
}

export type CorrectionReviewSubmissionStatus =
  "pending_review" | "returned_to_teacher" | "approved" | "approved_with_changes";

export type CorrectionReviewActionType =
  "approved" | "approved_with_changes" | "returned_to_teacher";

export interface CorrectionReviewHistoryAction {
  action: CorrectionReviewActionType;
  feedback: string | null;
  createdAt: string;
  adminName: string;
}

export interface CorrectionReviewHistoryRound {
  id: string;
  roundNumber: number;
  submittedAt: string;
  status: CorrectionReviewSubmissionStatus;
  payload: CorrectionPayload;
  action: CorrectionReviewHistoryAction | null;
  source?: CorrectionSource;
}

export type EssayType = {
  id: string;
  student: string;
  topic: string;
  submissionDate: string;
  deadline: string;
  status: "urgent" | "warning" | "normal" | "expired";
  deadlineLabel: string;
};

export type DeadlineStatus = "urgent" | "warning" | "normal" | "expired";

export interface DeadlineInfo {
  status: DeadlineStatus;
  label: string;
  text: string;
}

export interface PendingEssaysFilter {
  search?: string;
  from?: string;
  to?: string;
}

export interface GradedEssaysFilter {
  search?: string;
  thematic_axis?: string;
  from?: string;
  to?: string;
}
export interface PendingEssayListItem {
  id: string;
  title: string;
  created_at: string;
  due_date: string;
  essay_remaining_business_seconds: number;
  submission_date: string;
  student_name: string;
  avatar_url: string;
  email?: string;
  status?: string;
  teacher_name?: string;
  teacher_avatar?: string;
  correction_review_status?: "pending_review" | "returned_to_teacher" | null;
}

export interface CorrectionReviewListItem {
  id: string;
  essayTitle: string;
  studentName: string;
  studentAvatarUrl: string | null;
  teacherName?: string;
  dueDate: string;
  remainingBusinessSeconds: number;
  submittedAt: string;
  source?: CorrectionSource;
}

export type AiCorrectionJobStatus =
  | "queued"
  | "processing"
  | "retry_wait"
  | "failed"
  | "awaiting_review"
  | "manual"
  | "completed"
  | "cancelled";

export interface GradedEssayListItem {
  correction_mode?: "manual" | "ai";
  id: string;
  title: string;
  correction_date: string;
  total_score: number;
  student_name: string;
  avatar_url: string;
  teacher_name?: string;
}

export interface StudentsFilter {
  search?: string;
  status?: string;
  plan?: string;
  from?: string;
  to?: string;
}

export type SubscriptionStatus = "active" | "trial" | "past_due" | "canceled" | "unpaid";

export type SubscriptionContractStatus = "active" | "pending" | "superseded" | "canceled";

export type SubscriptionContractSource =
  "checkout" | "upgrade" | "downgrade" | "backfill" | "free_trial" | "mentorship";

export type SubscriptionContractBillingMode = "recurring" | "one_time" | "free";

export type SubscriptionContractInterval = "day" | "week" | "month" | "year" | "lifetime";

export interface SubscriptionContract {
  id: string;
  subscription_id: string;
  version: number;
  status: SubscriptionContractStatus;
  source: SubscriptionContractSource;
  billing_mode: SubscriptionContractBillingMode;
  effective_at: string;
  ended_at: string | null;
  plan_id: string;
  plan_name: string;
  price_cents: number;
  currency: string;
  credits_included: number;
  interval: SubscriptionContractInterval;
  interval_count: number | null;
  credits_expiration_days: number;
  provider_plan_id: string | null;
  provider_subscription_item_id: string | null;
  benefits_schema_version: number;
  benefits_snapshot: Record<string, unknown>;
  metadata: Record<string, unknown>;
  created_at: string;
  updated_at: string;
}

export interface StudentSubscription {
  id: string;
  user_id: string;
  plan_id: string;
  status: SubscriptionStatus;

  current_period_start: string | null;
  current_period_end: string | null;
  cancel_at_period_end: boolean;
  next_billing_at: string | null;
  cancellation_mode: "end_of_period" | "withdrawal" | null;
  withdrawal_status: "under_review" | "refund_processing" | "refunded" | "operational_issue" | null;
  active_withdrawal_request_id: string | null;
  withdrawal_eligible: boolean;
  withdrawal_processing_mode: "automatic" | "manual" | null;
  withdrawal_eligibility_deadline_at: string | null;

  pending_plan_id: string | null;
  pending_change_type: "downgrade" | null;
  pending_change_at: string | null;
  pending_plan_name: string | null;

  cancellation_requested_at: string | null;
  cancellation_effective_at: string | null;
  cancellation_reason: string | null;
  cancellation_provider_status: string | null;
  provider_canceled_at: string | null;
  canceled_at: string | null;

  created_at: string;
  updated_at: string;

  plan_name: string;
  plan_external_id: string | null;

  interval: "day" | "week" | "month" | "year" | "lifetime";

  interval_count: number | null;

  price: number;
  credits_included: number;

  mentorship_cycle_number: number | null;
  mentorship_cycle_remaining: number | null;
  mentorship_cycle_total: number | null;
  mentorship_cycle_end: string | null;
}
export interface StudentCredits {
  free_credits: number;
  free_credit_expires_at: string | null;

  plan_credits: number;

  extra_credits: number;

  mentorship_credits: number;
  mentorship_credit_expires_at: string | null;

  total_credits: number;
  renew_date: string | null;
}
export interface StudentProfile {
  id: string;
  email: string;
  full_name: string;
  document: string | null;
  phone: string | null;
  phone_country_code: string | null;
  pagarme_customer_id: string | null;
  role: UserRole;
  created_at: string;
  status: UserStatus;
  avatar_url: string | null;
  subscription: StudentSubscription;
  credits: StudentCredits;
}

export type ManualCreditGrantType = "mentorship" | "plan" | "extra";

export type ManualCreditGrantReason =
  | "mentorship_bonus"
  | "administrative_adjustment"
  | "technical_issue_compensation"
  | "credit_replacement"
  | "courtesy"
  | "promotional_campaign"
  | "other";

export interface ManualCreditGrantContext {
  studentId: string;
  studentName: string;
  blocked: boolean;
  balances: {
    mentorship: number;
    plan: number;
    extra: number;
  };
  options: Record<
    ManualCreditGrantType,
    {
      available: boolean;
      expiresAt: string | null;
      unavailableReason: string | null;
    }
  >;
}

export interface TeacherProfile {
  id: string;
  full_name: string;
  status: string;
  created_at: string;
  email: string;
  avatar_url: string | null;
  document: string | null;
  phone: string | null;
  correction_review_required: boolean;
}

export type TeacherPaymentStatus = "paid" | "pending" | "processing" | "cancelled" | "refunded";

export interface TeacherPaymentMetrics {
  totalEssays: number;
  onTime: number;
  delayed: number;
  valuePerCorrection: number;
  dailyAverage: number;
  totalAmount: number;
  status: TeacherPaymentStatus | null;
  receiptUrl?: string;
}

export type TeacherPaymentAccountType = "pix" | "bank_account";
export type TeacherPaymentPixType = "cpf" | "cnpj" | "phone" | "email" | "random";
export type TeacherBankAccountVariant = "corrente" | "poupanca";

export interface TeacherPaymentAccount {
  id: string;
  teacher_id: string;
  type: TeacherPaymentAccountType;
  owner_name: string;
  owner_document: string;
  is_default: boolean;
  pix_type: TeacherPaymentPixType | null;
  pix_key: string | null;
  bank_name: string | null;
  agency: string | null;
  account_number: string | null;
  account_variant: TeacherBankAccountVariant | null;
  created_at?: string;
  updated_at?: string;
}

export interface TeacherPaymentHistoryItem {
  id: string;
  processed_at: string | null;
  billing_month: string;
  essays_count: number;
  unit_value: number;
  total_amount: number;
  status: TeacherPaymentStatus;
  receipt_url?: string | null;
}

export interface TeacherCorrectionRate {
  id: string;
  teacher_id: string | null;
  amount: number;
  effective_from: string;
  effective_to: string | null;
  created_by: string | null;
  created_at: string;
  updated_at: string;
}

export interface TopicsFilter {
  search?: string;
  axis?: ThematicAxis | "Todos";
}
export interface Plans {
  id: string;
  name: string;
  subtitle: string | null;
  description: string | null;
  external_id: string | null;
  credits_included: number;
  credits_expiration_days: number;
  trial_days: number;
  interval: "day" | "week" | "month" | "year" | "lifetime";
  interval_count: number | null;
  price: number;
  payment_methods: string[];
  statement_descriptor: string | null;
  is_active: boolean;
  is_public: boolean;
  is_recommended: boolean;
  discount_percentage: number | null;
  created_at: string;
  updated_at: string;
}

export interface ExtraCreditPackage {
  id: string;
  name: string;
  description: string | null;
  credits_amount: number;
  price_cents: number;
  is_active: boolean;
  created_at: string;
  updated_at: string;
}

export type ExtraCreditPurchaseStatus = "processing" | "pending" | "paid" | "failed";

export type ExtraCreditPurchaseResult =
  | {
      success: true;
      paymentId: string;
      status: "pending" | "paid";
      creditsAmount: number;
    }
  | {
      success: false;
      paymentId: string | null;
      status: "processing" | "failed";
      creditsAmount: number | null;
      message: string;
    };

export type TransactionType =
  | "plan_renewal"
  | "standalone_purchase"
  | "essay_usage"
  | "plan_change"
  | "administrative_adjustment"
  | "new_subscription"
  | "subscription_reactivation"
  | "mentorship_bonus"
  | "essay_refund"
  | "mentorship_expiration"
  | "free_trial_grant"
  | "plan_expiration"
  | "free_credit_expiration";

export interface CreditTransaction {
  id: string;
  user_id: string;
  type: TransactionType;
  amount: number;
  description: string;
  metadata?: {
    price?: number;
    price_in_cents?: number;
    essay_id?: string;
    transaction_id?: string;
    [key: string]: unknown;
  } | null;
  created_at: string;
}

export type SubscriptionHistoryEvent =
  SubscriptionHistoryCreditEvent | SubscriptionHistoryPaymentEvent;

export interface SubscriptionHistoryCreditEvent {
  kind: "credit_transaction";

  id: string;
  user_id: string;

  created_at: string;

  transaction_type: TransactionType;
  amount: number;
  description: string | null;

  student_payment_id: string | null;

  metadata: Record<string, unknown> | null;
}

export interface SubscriptionHistoryPaymentEvent {
  kind: "payment";

  id: string;
  user_id: string;

  created_at: string;
  paid_at: string | null;

  amount_in_cents: number;
  credits_amount: number | null;

  status: string;
  payment_method: string | null;

  plan_id: string | null;
  plan_name: string | null;

  subscription_id: string | null;

  metadata: Record<string, unknown> | null;
}

export type HistoryItemCategory =
  "credit_grant" | "credit_usage" | "credit_expiration" | "payment" | "refund" | "adjustment";

export type HistoryValueTone = "positive" | "negative" | "neutral" | "warning";

export interface HistoryDisplayItem {
  id: string;

  title: string;
  description: string | null;

  createdAt: string;

  primaryValue: string;
  secondaryValue: string | null;

  category: HistoryItemCategory;
  valueTone: HistoryValueTone;

  details?: {
    label: string;
    title: string | null;
    description: string | null;
    reasonLabel: string;
    reason: string;
    occurredAt: string | null;
    startedAt?: string | null;
    completedAt?: string | null;
    summary?: { label: string; value: string }[];
  };
}

export interface CreditsFilters {
  type?: TransactionType;
  from?: string;
  to?: string;
}
export interface CreditPackage {
  id: string;
  name: string;
  description?: string;
  credits: number;
  price: number;
}
export interface SubscriptionHistoryRpcRow {
  kind: "credit_transaction" | "payment";

  id: string;
  user_id: string;
  created_at: string;

  transaction_type: TransactionType | null;
  credit_amount: number | null;
  description: string | null;
  student_payment_id: string | null;

  paid_at: string | null;
  amount_in_cents: number | null;
  credits_amount: number | null;
  payment_status: string | null;
  payment_method: string | null;

  plan_id: string | null;
  plan_name: string | null;
  subscription_id: string | null;

  metadata: Record<string, unknown> | null;

  /*
   * PostgreSQL bigint pode chegar como número
   * ou string, dependendo da configuração.
   */
  total_count: number | string | null;
}
export * from "./subscription-support";
