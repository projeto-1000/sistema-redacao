begin;

-- Additive rollout: no historical essays are queued and generation starts disabled.
-- Rollback: disable ai_correction_settings.enabled and the external scheduler first.
-- Drain/finish queued reviews before rolling back application code. Retain these
-- tables and columns to preserve submissions, attempts and review history.
create table public.ai_correction_settings (
  singleton boolean primary key default true check (singleton),
  enabled boolean not null default false,
  model text not null default 'gpt-6.2-sol' check (length(model) between 1 and 100),
  methodology text not null default '' check (length(methodology) <= 100000),
  methodology_version text not null default '' check (length(methodology_version) <= 100),
  check (not enabled or (length(btrim(methodology)) > 0 and length(btrim(methodology_version)) > 0))
);
insert into public.ai_correction_settings(singleton) values (true);
alter table public.ai_correction_settings enable row level security;
revoke all on public.ai_correction_settings from public, anon, authenticated;
grant select, update on public.ai_correction_settings to authenticated;
grant all on public.ai_correction_settings to service_role;
create policy "Admins configure AI corrections" on public.ai_correction_settings
  for all to authenticated using (public.get_my_role() = 'ADMIN')
  with check (public.get_my_role() = 'ADMIN');

alter table public.essays add column correction_mode text not null default 'manual'
  check (correction_mode in ('manual', 'ai'));

-- Preserve the view contract and append the workflow origin for corrected lists.
create or replace view public.vw_admin_essays with (security_invoker = true) as
select e.id,e.title,e.thematic_axis,e.created_at,e.due_date,e.status,e.submission_date,
  e.total_score,e.correction_date,s.full_name as student_name,s.avatar_url,s.email,
  t.full_name as teacher_name,e.correction_mode
from public.essays e
left join public.profiles s on s.id=e.student_id
left join public.profiles t on t.id=e.teacher_id;

create table public.ai_correction_jobs (
  id uuid primary key default gen_random_uuid(),
  essay_id uuid not null unique references public.essays(id) on delete cascade,
  status text not null default 'queued' check (status in
    ('queued', 'processing', 'retry_wait', 'failed', 'awaiting_review', 'manual', 'completed', 'cancelled')),
  model text not null,
  prompt_version text not null default 'essay-correction-v1',
  methodology text not null,
  methodology_version text not null,
  source_content text not null,
  topic_snapshot jsonb not null,
  attempt_count integer not null default 0 check (attempt_count >= 0),
  cycle_attempt_count integer not null default 0 check (cycle_attempt_count between 0 and 3),
  next_attempt_at timestamptz not null default now(),
  lock_token uuid,
  locked_until timestamptz,
  last_error_code text check (last_error_code is null or last_error_code ~ '^[a-z_]{1,64}$'),
  manual_reviewer_id uuid references public.profiles(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check ((status = 'processing') = (lock_token is not null and locked_until is not null)),
  check (status <> 'manual' or manual_reviewer_id is not null)
);
create index ai_correction_jobs_due_idx on public.ai_correction_jobs(next_attempt_at)
  where status in ('queued', 'processing', 'retry_wait');
create table public.ai_correction_attempts (
  id uuid primary key,
  job_id uuid not null references public.ai_correction_jobs(id) on delete cascade,
  attempt_number integer not null,
  status text not null default 'processing' check (status in ('processing', 'succeeded', 'failed', 'expired')),
  provider_response_id text,
  input_tokens integer check (input_tokens >= 0),
  output_tokens integer check (output_tokens >= 0),
  error_code text,
  started_at timestamptz not null default now(),
  finished_at timestamptz,
  unique(job_id, attempt_number)
);
alter table public.ai_correction_jobs enable row level security;
alter table public.ai_correction_attempts enable row level security;
revoke all on public.ai_correction_jobs, public.ai_correction_attempts from public, anon, authenticated;
grant select on public.ai_correction_jobs, public.ai_correction_attempts to authenticated;
grant all on public.ai_correction_jobs, public.ai_correction_attempts to service_role;
create policy "Admins read AI correction jobs" on public.ai_correction_jobs
  for select to authenticated using (public.get_my_role() = 'ADMIN');
create policy "Admins read AI correction attempts" on public.ai_correction_attempts
  for select to authenticated using (public.get_my_role() = 'ADMIN');

alter table public.correction_review_submissions
  alter column teacher_id drop not null,
  add column source text not null default 'teacher' check (source in ('teacher', 'ai', 'admin')),
  add column ai_job_id uuid unique references public.ai_correction_jobs(id),
  add column published_payload jsonb,
  add constraint correction_review_source_check check (
    (source = 'teacher' and teacher_id is not null and ai_job_id is null)
    or (source in ('ai', 'admin') and teacher_id is null and ai_job_id is not null)
  );

-- A review draft is mutable; the original submission payload remains immutable.
create table public.correction_review_workspaces (
  essay_id uuid not null references public.essays(id) on delete cascade,
  submission_id uuid references public.correction_review_submissions(id) on delete cascade,
  reviewer_id uuid not null references public.profiles(id),
  payload jsonb not null,
  revision integer not null default 1 check (revision > 0),
  updated_at timestamptz not null default now(),
  primary key (essay_id, reviewer_id)
);
alter table public.correction_review_workspaces enable row level security;
revoke all on public.correction_review_workspaces from public, anon, authenticated;
grant select on public.correction_review_workspaces to authenticated;
grant all on public.correction_review_workspaces to service_role;
create policy "Admins read their review drafts" on public.correction_review_workspaces
  for select to authenticated using (public.get_my_role() = 'ADMIN' and reviewer_id = auth.uid());

create function public.set_new_essay_correction_mode()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  -- Client-provided values must never select/bypass the correction route.
  if new.status = 'pending' then
    new.correction_mode := case when exists (
      select 1 from public.ai_correction_settings where enabled
    ) then 'ai' else 'manual' end;
    if new.correction_mode = 'ai' then new.teacher_id := null; end if;
  else
    new.correction_mode := 'manual';
  end if;
  return new;
end;
$$;
create trigger set_new_essay_correction_mode before insert on public.essays
  for each row execute function public.set_new_essay_correction_mode();

create function public.enqueue_essay_ai_correction()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.correction_mode = 'ai' and new.status = 'pending' then
    insert into public.ai_correction_jobs (
      essay_id, model, methodology, methodology_version, source_content, topic_snapshot
    ) select new.id, settings.model, settings.methodology, settings.methodology_version,
      new.content, jsonb_build_object(
        'title', topic.title,
        'motivational_texts', coalesce((select jsonb_agg(jsonb_build_object(
          'text', mt.body_text, 'reference', mt.source_reference
        ) order by mt.text_number) from public.motivational_texts mt where mt.topic_id = topic.id), '[]'::jsonb)
      )
    from public.ai_correction_settings settings
    join public.essay_topics topic on topic.id = new.topic_id
    where settings.enabled;
    if not found then raise exception 'AI correction configuration or topic is unavailable.'; end if;
  end if;
  return new;
end;
$$;
create trigger enqueue_essay_ai_correction after insert on public.essays
  for each row execute function public.enqueue_essay_ai_correction();

-- Protect AI ownership and the publication boundary even through older actions.
create function public.guard_ai_essay_changes()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.correction_mode is distinct from old.correction_mode then
    raise exception 'The correction route cannot be changed after submission.';
  end if;
  if old.correction_mode = 'ai' then
    if new.teacher_id is not null then raise exception 'AI essays cannot be claimed as teacher corrections.'; end if;
    if new.content is distinct from old.content or new.topic_id is distinct from old.topic_id then
      raise exception 'The submitted AI correction input is immutable.';
    end if;
    if (new.score_c1, new.score_c2, new.score_c3, new.score_c4, new.score_c5,
        new.comment_c1, new.comment_c2, new.comment_c3, new.comment_c4, new.comment_c5,
        new.general_comment, new.main_bottleneck, new.next_essay_priorities, new.rewrite_tasks, new.highlights)
       is distinct from
       (old.score_c1, old.score_c2, old.score_c3, old.score_c4, old.score_c5,
        old.comment_c1, old.comment_c2, old.comment_c3, old.comment_c4, old.comment_c5,
        old.general_comment, old.main_bottleneck, old.next_essay_priorities, old.rewrite_tasks, old.highlights)
       or (new.status = 'corrected' and old.status <> 'corrected') then
      if not exists (
        select 1 from public.correction_review_submissions s
        join public.correction_review_actions a on a.submission_id = s.id
        where s.essay_id = old.id and s.source in ('ai', 'admin')
          and s.status in ('approved', 'approved_with_changes')
          and a.action in ('approved', 'approved_with_changes')
          and s.published_payload = jsonb_build_object(
            'scores', jsonb_build_object('c1', new.score_c1, 'c2', new.score_c2, 'c3', new.score_c3, 'c4', new.score_c4, 'c5', new.score_c5),
            'comments', jsonb_build_object('c1', new.comment_c1, 'c2', new.comment_c2, 'c3', new.comment_c3, 'c4', new.comment_c4, 'c5', new.comment_c5),
            'general_comment', new.general_comment, 'main_bottleneck', new.main_bottleneck,
            'next_essay_priorities', to_jsonb(new.next_essay_priorities), 'rewrite_tasks', to_jsonb(new.rewrite_tasks), 'highlights', new.highlights)
      ) then raise exception 'AI correction publication requires a completed human review.'; end if;
    end if;
  end if;
  return new;
end;
$$;
create trigger guard_ai_essay_changes before update on public.essays
  for each row execute function public.guard_ai_essay_changes();

drop policy "Teachers can read available or assigned essays" on public.essays;
create policy "Teachers can read available or assigned essays" on public.essays for select to authenticated
using (public.get_my_role() = 'TEACHER' and correction_mode = 'manual'
  and (teacher_id is null or teacher_id = auth.uid()));
drop policy "Teachers can claim or update assigned essays" on public.essays;
create policy "Teachers can claim or update assigned essays" on public.essays for update to authenticated
using (public.get_my_role() = 'TEACHER' and correction_mode = 'manual'
  and (teacher_id is null or teacher_id = auth.uid()) and status in ('pending', 'correcting'))
with check (teacher_id = auth.uid() and correction_mode = 'manual');

-- UTF-16 positions match JavaScript offsets, including characters outside the BMP.
create function public.correction_utf16_position(p_text text, p_offset integer)
returns integer language sql immutable set search_path = '' as $$
  select case when p_offset = 0 then 1 else (
    select position::integer + 1 from (
      select ordinality as position,
        sum(case when ascii(character) > 65535 then 2 else 1 end) over(order by ordinality) as utf16_end
      from unnest(string_to_array(p_text, null)) with ordinality chars(character, ordinality)
    ) positions where utf16_end = p_offset
  ) end;
$$;

-- Match JavaScript trim/length semantics at the database publication boundary.
create function public.correction_trim(p_text text)
returns text language sql immutable set search_path = '' as $$
  select btrim(p_text, U&'\0009\000A\000B\000C\000D\0020\00A0\1680\2000\2001\2002\2003\2004\2005\2006\2007\2008\2009\200A\2028\2029\202F\205F\3000\FEFF');
$$;
create function public.correction_utf16_length(p_text text)
returns integer language sql immutable set search_path = '' as $$
  select coalesce(sum(case when ascii(character) > 65535 then 2 else 1 end),0)::integer
  from unnest(string_to_array(p_text,null)) chars(character);
$$;

create function public.validate_review_correction(p_payload jsonb, p_content text)
returns void language plpgsql immutable set search_path = '' as $$
declare
  v_key text; v_value jsonb; v_highlight jsonb; v_start integer; v_end integer;
begin
  if jsonb_typeof(p_payload) is distinct from 'object'
    or jsonb_typeof(p_payload->'scores') is distinct from 'object'
    or jsonb_typeof(p_payload->'comments') is distinct from 'object' then
    raise exception 'Invalid correction payload.';
  end if;
  foreach v_key in array array['c1','c2','c3','c4','c5'] loop
    if jsonb_typeof(p_payload->'scores'->v_key) is distinct from 'number'
      or (p_payload->'scores'->>v_key)::numeric not in (0,40,80,120,160,200) then
      raise exception 'Invalid competency score.';
    end if;
    if jsonb_typeof(p_payload->'comments'->v_key) is distinct from 'string'
      or public.correction_utf16_length(p_payload->'comments'->>v_key) > 1000
      or public.correction_utf16_length(public.correction_trim(p_payload->'comments'->>v_key)) < 1 then
      raise exception 'Invalid competency comment.';
    end if;
  end loop;
  if jsonb_typeof(p_payload->'general_comment') is distinct from 'string'
    or public.correction_utf16_length(public.correction_trim(p_payload->>'general_comment')) not between 1 and 3000
    or jsonb_typeof(p_payload->'main_bottleneck') is distinct from 'string'
    or public.correction_utf16_length(public.correction_trim(p_payload->>'main_bottleneck')) not between 1 and 500 then
    raise exception 'Invalid correction summary.';
  end if;
  foreach v_key in array array['next_essay_priorities', 'rewrite_tasks'] loop
    if jsonb_typeof(p_payload->v_key) is distinct from 'array' then raise exception 'Invalid correction list.'; end if;
    if jsonb_array_length(p_payload->v_key) not between 1 and 3 then raise exception 'Invalid correction list length.'; end if;
    for v_value in select value from jsonb_array_elements(p_payload->v_key) loop
      if jsonb_typeof(v_value) <> 'string' or public.correction_utf16_length(public.correction_trim(v_value#>>'{}')) not between 1 and 250 then
        raise exception 'Invalid correction list item.';
      end if;
    end loop;
  end loop;
  if jsonb_typeof(p_payload->'highlights') is distinct from 'array' then raise exception 'Invalid correction highlights.'; end if;
  if exists (select 1 from jsonb_array_elements(p_payload->'highlights') h
    group by h->>'id' having count(*) > 1) then raise exception 'Duplicate correction highlights.'; end if;
  for v_highlight in select value from jsonb_array_elements(p_payload->'highlights') loop
    if jsonb_typeof(v_highlight) <> 'object'
      or jsonb_typeof(v_highlight->'id') is distinct from 'string' or length(v_highlight->>'id') = 0
      or jsonb_typeof(v_highlight->'text') is distinct from 'string' or length(v_highlight->>'text') = 0
      or coalesce(v_highlight->>'compId', '') not in ('c1','c2','c3','c4','c5')
      or jsonb_typeof(v_highlight->'comment') is distinct from 'string'
      or public.correction_utf16_length(public.correction_trim(v_highlight->>'comment')) not between 1 and 2000
      or jsonb_typeof(v_highlight->'startIndex') is distinct from 'number'
      or jsonb_typeof(v_highlight->'endIndex') is distinct from 'number'
      or (v_highlight->>'startIndex')::numeric < 0
      or (v_highlight->>'startIndex')::numeric <> trunc((v_highlight->>'startIndex')::numeric)
      or (v_highlight->>'endIndex')::numeric <> trunc((v_highlight->>'endIndex')::numeric) then
      raise exception 'Invalid correction highlight.';
    end if;
    v_start := public.correction_utf16_position(p_content, (v_highlight->>'startIndex')::integer);
    v_end := public.correction_utf16_position(p_content, (v_highlight->>'endIndex')::integer);
    if v_start is null or v_end is null or v_end <= v_start
      or substring(p_content from v_start for v_end-v_start) <> v_highlight->>'text' then
      raise exception 'Correction highlight does not match the essay.';
    end if;
  end loop;
end;
$$;

-- All mutators acquire the essay before its job/review, keeping a single lock order.
create function public.claim_ai_correction_job()
returns setof public.ai_correction_jobs
language plpgsql security definer set search_path = '' as $$
declare v_essay_id uuid; v_job public.ai_correction_jobs; v_token uuid := gen_random_uuid();
begin
  if auth.role() is distinct from 'service_role' then raise exception 'Only the processor may claim jobs.'; end if;
  if not exists(select 1 from public.ai_correction_settings where enabled) then return; end if;
  perform pg_advisory_xact_lock(hashtext('claim_ai_correction_job'));
  if (select count(*) from public.ai_correction_jobs where status = 'processing' and locked_until > now()) >= 2 then return; end if;
  select e.id into v_essay_id from public.essays e
    join public.ai_correction_jobs j on j.essay_id = e.id
    where e.correction_mode = 'ai' and e.status in ('pending','correcting')
      and ((j.status in ('queued','retry_wait') and j.next_attempt_at <= now())
        or (j.status = 'processing' and j.locked_until <= now()))
    order by j.next_attempt_at, j.created_at limit 1 for update of e skip locked;
  if not found then return; end if;
  select * into v_job from public.ai_correction_jobs where essay_id = v_essay_id for update;
  if v_job.status = 'processing' then
    update public.ai_correction_attempts set status = 'expired', error_code = 'lease_expired', finished_at = now()
      where id = v_job.lock_token and status = 'processing';
  end if;
  if v_job.cycle_attempt_count >= 3 then
    update public.ai_correction_jobs set status = 'failed', lock_token = null, locked_until = null,
      last_error_code = 'lease_expired', updated_at = now() where id = v_job.id;
    return;
  end if;
  update public.ai_correction_jobs set status = 'processing', lock_token = v_token,
    locked_until = now() + interval '6 minutes', attempt_count = attempt_count + 1,
    cycle_attempt_count = cycle_attempt_count + 1, updated_at = now()
    where id = v_job.id returning * into v_job;
  insert into public.ai_correction_attempts(id, job_id, attempt_number)
    values (v_token, v_job.id, v_job.attempt_count);
  update public.essays set status = 'correcting',
    started_correction_at = coalesce(started_correction_at, now()), updated_at = now()
    where id = v_essay_id;
  return next v_job;
end;
$$;

create function public.finish_ai_correction_job(
  p_job_id uuid, p_lock_token uuid, p_payload jsonb,
  p_response_id text, p_input_tokens integer, p_output_tokens integer
)
returns boolean language plpgsql security definer set search_path = '' as $$
declare v_job public.ai_correction_jobs; v_essay public.essays;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'Only the processor may finish jobs.'; end if;
  select e.* into v_essay from public.essays e join public.ai_correction_jobs j on j.essay_id = e.id
    where j.id = p_job_id for update of e;
  select * into v_job from public.ai_correction_jobs where id = p_job_id for update;
  if not found or v_job.status <> 'processing' or v_job.lock_token is distinct from p_lock_token
    or v_job.locked_until <= now() then return false; end if;
  if v_essay.status not in ('pending','correcting') or v_essay.correction_mode <> 'ai'
    or v_essay.content is distinct from v_job.source_content then
    raise exception 'The AI correction input is no longer current.';
  end if;
  perform public.validate_review_correction(p_payload, v_job.source_content);
  insert into public.correction_review_submissions(essay_id, teacher_id, source, ai_job_id, round_number, payload, status)
    values (v_job.essay_id, null, 'ai', v_job.id, 1, p_payload, 'pending_review');
  update public.ai_correction_attempts set status = 'succeeded', provider_response_id = left(p_response_id, 255),
    input_tokens = p_input_tokens, output_tokens = p_output_tokens, finished_at = now() where id = p_lock_token;
  update public.ai_correction_jobs set status = 'awaiting_review', lock_token = null, locked_until = null,
    last_error_code = null, updated_at = now() where id = v_job.id;
  return true;
end;
$$;

create function public.fail_ai_correction_job(
  p_job_id uuid, p_lock_token uuid, p_error_code text, p_retryable boolean,
  p_response_id text default null, p_input_tokens integer default null, p_output_tokens integer default null
)
returns boolean language plpgsql security definer set search_path = '' as $$
declare v_job public.ai_correction_jobs;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'Only the processor may fail jobs.'; end if;
  perform 1 from public.essays e join public.ai_correction_jobs j on j.essay_id = e.id
    where j.id = p_job_id for update of e;
  select * into v_job from public.ai_correction_jobs where id = p_job_id for update;
  if not found or v_job.status <> 'processing' or v_job.lock_token is distinct from p_lock_token then return false; end if;
  if p_error_code is null or p_error_code !~ '^[a-z_]{1,64}$' then raise exception 'Invalid error code.'; end if;
  update public.ai_correction_attempts set status = 'failed', error_code = p_error_code,
    provider_response_id = left(p_response_id, 255), input_tokens = p_input_tokens,
    output_tokens = p_output_tokens, finished_at = now() where id = p_lock_token;
  update public.ai_correction_jobs set
    status = case when p_retryable and cycle_attempt_count < 3 then 'retry_wait' else 'failed' end,
    next_attempt_at = now() + case when cycle_attempt_count = 1 then interval '30 seconds' else interval '2 minutes' end,
    lock_token = null, locked_until = null, last_error_code = p_error_code, updated_at = now()
    where id = v_job.id;
  return true;
end;
$$;

create function public.manage_failed_ai_correction(p_job_id uuid, p_action text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_job public.ai_correction_jobs; v_status text;
begin
  if auth.uid() is null or public.get_my_role() is distinct from 'ADMIN' then raise exception 'Only admins manage failed AI corrections.'; end if;
  if p_action is null or p_action not in ('retry', 'manual') then raise exception 'Invalid recovery action.'; end if;
  select e.status into v_status from public.essays e join public.ai_correction_jobs j on j.essay_id = e.id
    where j.id = p_job_id for update of e;
  select * into v_job from public.ai_correction_jobs where id = p_job_id for update;
  if not found or v_job.status <> 'failed' or v_status not in ('pending','correcting') then
    raise exception 'This correction is not available for recovery.';
  end if;
  if p_action = 'retry' then
    if not exists(select 1 from public.ai_correction_settings where enabled) then raise exception 'AI processing is disabled.'; end if;
    update public.ai_correction_jobs set status = 'queued', cycle_attempt_count = 0,
      next_attempt_at = now(), lock_token = null, locked_until = null, updated_at = now()
      where id = p_job_id;
  else
    update public.ai_correction_jobs set status = 'manual', manual_reviewer_id = auth.uid(),
      lock_token = null, locked_until = null, updated_at = now() where id = p_job_id;
    update public.essays set status = 'correcting', started_correction_at = coalesce(started_correction_at, now())
      where id = v_job.essay_id;
  end if;
  insert into public.admin_audit_events(operation_id, actor_id, subject_id, action,
    resource_type, resource_id, status, summary, changes, metadata)
    select gen_random_uuid(), auth.uid(), e.student_id, 'ai_correction.' || p_action,
      'ai_correction', p_job_id::text, 'success',
      case when p_action = 'retry' then 'Nova tentativa de correção por IA solicitada' else 'Correção assumida manualmente pelo administrador' end,
      '{}'::jsonb, jsonb_build_object('essay_id', v_job.essay_id)
    from public.essays e where e.id = v_job.essay_id;
  return v_job.essay_id;
end;
$$;

create function public.save_correction_review_workspace(
  p_essay_id uuid, p_submission_id uuid, p_payload jsonb, p_expected_revision integer
)
returns integer language plpgsql security definer set search_path = '' as $$
declare v_workspace public.correction_review_workspaces; v_revision integer;
begin
  if auth.uid() is null or public.get_my_role() is distinct from 'ADMIN' then raise exception 'Only admins edit review drafts.'; end if;
  if p_expected_revision is null or p_expected_revision < 0 then raise exception 'A valid draft revision is required.'; end if;
  perform 1 from public.essays where id = p_essay_id and status in ('pending','correcting') for update;
  if not found then raise exception 'This correction is no longer editable.'; end if;
  if p_submission_id is not null then
    if not exists(select 1 from public.correction_review_submissions
      where id = p_submission_id and essay_id = p_essay_id and status = 'pending_review') then
      raise exception 'This review is no longer editable.';
    end if;
  elsif not exists(select 1 from public.ai_correction_jobs
    where essay_id = p_essay_id and status = 'manual' and manual_reviewer_id = auth.uid()) then
    raise exception 'This manual correction is not assigned to you.';
  end if;
  if jsonb_typeof(p_payload) is distinct from 'object' or octet_length(p_payload::text) > 262144 then
    raise exception 'Invalid correction draft.';
  end if;
  select * into v_workspace from public.correction_review_workspaces where essay_id = p_essay_id and reviewer_id = auth.uid() for update;
  if found then
    if v_workspace.reviewer_id <> auth.uid() or v_workspace.revision <> p_expected_revision
      or v_workspace.submission_id is distinct from p_submission_id then
      raise exception 'The review draft has changed. Reload before editing.';
    end if;
    update public.correction_review_workspaces set payload = p_payload, revision = revision + 1, updated_at = now()
      where essay_id = p_essay_id and reviewer_id = auth.uid() returning revision into v_revision;
  else
    if p_expected_revision <> 0 then raise exception 'The review draft has changed. Reload before editing.'; end if;
    insert into public.correction_review_workspaces(essay_id, submission_id, reviewer_id, payload)
      values (p_essay_id, p_submission_id, auth.uid(), p_payload) returning revision into v_revision;
  end if;
  return v_revision;
end;
$$;

-- One publication implementation for teacher submissions, AI proposals and manual recovery.
create function public.approve_correction_review(p_submission_id uuid, p_payload jsonb default null, p_expected_revision integer default null)
returns table(essay_id uuid, submission_id uuid, status text)
language plpgsql security definer set search_path = '' as $$
declare
  v_review public.correction_review_submissions; v_essay public.essays; v_payload jsonb;
  v_fields jsonb := '{}'::jsonb; v_scores jsonb := '{}'::jsonb; v_comments jsonb := '{}'::jsonb;
  v_key text; v_status text; v_changes jsonb;
begin
  if auth.uid() is null or public.get_my_role() is distinct from 'ADMIN' then raise exception 'Only admins can approve corrections.'; end if;
  select e.* into v_essay from public.essays e join public.correction_review_submissions s on s.essay_id = e.id
    where s.id = p_submission_id for update of e;
  select * into v_review from public.correction_review_submissions where id = p_submission_id for update;
  if not found or v_review.status <> 'pending_review' or v_essay.status <> 'correcting' then
    raise exception 'This correction is no longer pending review.';
  end if;
  if v_review.source = 'teacher' then
    if v_essay.correction_mode <> 'manual' or v_essay.teacher_id is distinct from v_review.teacher_id then
      raise exception 'The correction author does not match the essay.';
    end if;
  else
    perform 1 from public.ai_correction_jobs j where j.id = v_review.ai_job_id and j.essay_id = v_essay.id
      and ((v_review.source = 'ai' and j.status = 'awaiting_review')
        or (v_review.source = 'admin' and j.status = 'manual' and j.manual_reviewer_id = auth.uid())) for update;
    if not found or v_essay.correction_mode <> 'ai' then raise exception 'The correction job is no longer reviewable.'; end if;
  end if;
  -- A stale tab must not publish over a newer draft from the same reviewer.
  if exists(select 1 from public.correction_review_workspaces w
    where w.essay_id = v_essay.id and w.reviewer_id = auth.uid() and (p_expected_revision is null or w.revision <> p_expected_revision)) then
    raise exception 'The review draft has changed. Reload before approving.';
  end if;
  v_payload := coalesce(p_payload, v_review.payload);
  perform public.validate_review_correction(v_payload, v_essay.content);
  if p_payload is not null then
    foreach v_key in array array['c1','c2','c3','c4','c5'] loop
      if v_review.payload->'scores'->v_key is distinct from v_payload->'scores'->v_key then
        v_scores := v_scores || jsonb_build_object(v_key, jsonb_build_object('before',v_review.payload->'scores'->v_key,'after',v_payload->'scores'->v_key));
      end if;
      if v_review.payload->'comments'->v_key is distinct from v_payload->'comments'->v_key then
        v_comments := v_comments || jsonb_build_object(v_key, jsonb_build_object('before',v_review.payload->'comments'->v_key,'after',v_payload->'comments'->v_key));
      end if;
    end loop;
    if v_scores <> '{}'::jsonb then v_fields := v_fields || jsonb_build_object('scores',v_scores); end if;
    if v_comments <> '{}'::jsonb then v_fields := v_fields || jsonb_build_object('comments',v_comments); end if;
    foreach v_key in array array['general_comment','main_bottleneck','next_essay_priorities','rewrite_tasks','highlights'] loop
      if v_review.payload->v_key is distinct from v_payload->v_key then
        v_fields := v_fields || jsonb_build_object(v_key, jsonb_build_object('before',v_review.payload->v_key,'after',v_payload->v_key));
      end if;
    end loop;
    if v_fields = '{}'::jsonb then raise exception 'The final correction payload does not contain any review changes.'; end if;
  end if;
  v_status := case when p_payload is null then 'approved' else 'approved_with_changes' end;
  v_changes := case when p_payload is null then '{}'::jsonb else jsonb_build_object('schema_version',1,'fields',v_fields) end;
  update public.correction_review_submissions set status = v_status, published_payload = v_payload, updated_at = now()
    where id = p_submission_id;
  insert into public.correction_review_actions(submission_id, admin_id, action, changes)
    values (p_submission_id, auth.uid(), v_status, v_changes);
  update public.essays set
    score_c1 = (v_payload#>>'{scores,c1}')::integer, score_c2 = (v_payload#>>'{scores,c2}')::integer,
    score_c3 = (v_payload#>>'{scores,c3}')::integer, score_c4 = (v_payload#>>'{scores,c4}')::integer,
    score_c5 = (v_payload#>>'{scores,c5}')::integer,
    comment_c1 = v_payload#>>'{comments,c1}', comment_c2 = v_payload#>>'{comments,c2}',
    comment_c3 = v_payload#>>'{comments,c3}', comment_c4 = v_payload#>>'{comments,c4}', comment_c5 = v_payload#>>'{comments,c5}',
    general_comment = v_payload->>'general_comment', main_bottleneck = v_payload->>'main_bottleneck',
    next_essay_priorities = array(select jsonb_array_elements_text(v_payload->'next_essay_priorities')),
    rewrite_tasks = array(select jsonb_array_elements_text(v_payload->'rewrite_tasks')),
    highlights = v_payload->'highlights', status = 'corrected', correction_date = now(), updated_at = now()
    where id = v_essay.id;
  if v_review.ai_job_id is not null then
    update public.ai_correction_jobs set status = 'completed', lock_token = null, locked_until = null, updated_at = now()
      where id = v_review.ai_job_id;
  end if;
  delete from public.correction_review_workspaces w where w.essay_id = v_essay.id;
  return query select v_essay.id, p_submission_id, v_status;
end;
$$;

create or replace function public.approve_supervised_correction(p_submission_id uuid)
returns table(essay_id uuid, submission_id uuid, status text)
language sql security definer set search_path = '' as $$
  select * from public.approve_correction_review(p_submission_id, null);
$$;
create or replace function public.approve_supervised_correction_with_changes(p_submission_id uuid, p_payload jsonb)
returns table(essay_id uuid, submission_id uuid, status text)
language plpgsql security definer set search_path = '' as $$
begin
  if p_payload is null then raise exception 'A correction payload is required.'; end if;
  return query select * from public.approve_correction_review(p_submission_id, p_payload);
end;
$$;

create function public.approve_manual_ai_correction(p_job_id uuid, p_payload jsonb, p_expected_revision integer default null)
returns table(essay_id uuid, submission_id uuid, status text)
language plpgsql security definer set search_path = '' as $$
declare v_job public.ai_correction_jobs; v_content text; v_submission_id uuid;
begin
  if auth.uid() is null or public.get_my_role() is distinct from 'ADMIN' then raise exception 'Only admins may complete manual recovery.'; end if;
  select e.content into v_content from public.essays e join public.ai_correction_jobs j on j.essay_id = e.id
    where j.id = p_job_id and e.status = 'correcting' and e.correction_mode = 'ai' for update of e;
  if not found then raise exception 'This manual correction is no longer available.'; end if;
  select * into v_job from public.ai_correction_jobs where id = p_job_id for update;
  if v_job.status <> 'manual' or v_job.manual_reviewer_id is distinct from auth.uid() then
    raise exception 'This manual correction is not assigned to you.';
  end if;
  perform public.validate_review_correction(p_payload, v_content);
  insert into public.correction_review_submissions(essay_id, teacher_id, source, ai_job_id, round_number, payload, status)
    values (v_job.essay_id, null, 'admin', v_job.id, 1, p_payload, 'pending_review') returning id into v_submission_id;
  return query select * from public.approve_correction_review(v_submission_id, null, p_expected_revision);
end;
$$;

create or replace function public.audit_correction_review_action()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_subject_id uuid; v_student_id uuid; v_essay_id uuid; v_source text;
begin
  select coalesce(s.teacher_id,e.student_id), e.student_id, e.id, s.source
    into v_subject_id,v_student_id,v_essay_id,v_source
    from public.correction_review_submissions s join public.essays e on e.id = s.essay_id where s.id = new.submission_id;
  insert into public.admin_audit_events(operation_id,actor_id,subject_id,action,resource_type,resource_id,status,summary,changes,metadata,created_at)
    values(new.id,new.admin_id,v_subject_id,'correction_review.'||new.action,'correction_review',new.submission_id::text,'success',
      case new.action when 'approved' then 'Correção aprovada pelo administrador'
        when 'approved_with_changes' then 'Correção aprovada com alterações pelo administrador'
        else 'Correção devolvida ao professor pelo administrador' end,
      '{}'::jsonb,jsonb_build_object('essay_id',v_essay_id,'student_id',v_student_id,'source',v_source),new.created_at)
    on conflict(operation_id) do nothing;
  return new;
end;
$$;


-- A returned teacher review must not leave a draft attached to the next round.
create or replace function public.return_supervised_correction_to_teacher(p_submission_id uuid, p_feedback text)
returns table(essay_id uuid, submission_id uuid, status text)
language plpgsql security definer set search_path = '' as $$
declare v_review public.correction_review_submissions; v_essay public.essays;
begin
  if auth.uid() is null or public.get_my_role() is distinct from 'ADMIN' then raise exception 'Only admins return teacher corrections.'; end if;
  if p_feedback is null or length(btrim(p_feedback)) = 0 then raise exception 'Review feedback is required.'; end if;
  select e.* into v_essay from public.essays e join public.correction_review_submissions s on s.essay_id = e.id
    where s.id = p_submission_id for update of e;
  select * into v_review from public.correction_review_submissions where id = p_submission_id for update;
  if not found or v_review.source <> 'teacher' or v_review.status <> 'pending_review'
    or v_essay.status <> 'correcting' or v_essay.correction_mode <> 'manual'
    or v_essay.teacher_id is distinct from v_review.teacher_id then
    raise exception 'This teacher correction cannot be returned.';
  end if;
  update public.correction_review_submissions set status = 'returned_to_teacher', updated_at = now() where id = p_submission_id;
  insert into public.correction_review_actions(submission_id,admin_id,action,changes,feedback)
    values(p_submission_id,auth.uid(),'returned_to_teacher','{}'::jsonb,btrim(p_feedback));
  delete from public.correction_review_workspaces w where w.submission_id = p_submission_id;
  return query select v_essay.id,p_submission_id,'returned_to_teacher'::text;
end;
$$;

-- Returning an AI essay cancels processing; stale leases may never publish it.
create function public.cancel_inactive_ai_correction()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.correction_mode = 'ai' and new.status = 'returned' and old.status <> 'returned' then
    update public.ai_correction_attempts a set status = 'expired', error_code = 'essay_returned', finished_at = now()
      from public.ai_correction_jobs j where j.essay_id = new.id and a.id = j.lock_token and a.status = 'processing';
    update public.ai_correction_jobs set status = 'cancelled', lock_token = null, locked_until = null, updated_at = now()
      where essay_id = new.id and status <> 'completed';
  end if;
  return new;
end;
$$;
create trigger cancel_inactive_ai_correction after update of status on public.essays
  for each row execute function public.cancel_inactive_ai_correction();

revoke all on function public.set_new_essay_correction_mode(), public.enqueue_essay_ai_correction(),
  public.guard_ai_essay_changes(), public.cancel_inactive_ai_correction(),
  public.correction_utf16_position(text,integer), public.correction_utf16_length(text),
  public.correction_trim(text), public.validate_review_correction(jsonb,text),
  public.audit_correction_review_action()
  from public, anon, authenticated;
revoke all on function public.claim_ai_correction_job(),
  public.finish_ai_correction_job(uuid,uuid,jsonb,text,integer,integer),
  public.fail_ai_correction_job(uuid,uuid,text,boolean,text,integer,integer)
  from public, anon, authenticated;
grant execute on function public.claim_ai_correction_job(),
  public.finish_ai_correction_job(uuid,uuid,jsonb,text,integer,integer),
  public.fail_ai_correction_job(uuid,uuid,text,boolean,text,integer,integer) to service_role;
revoke all on function public.manage_failed_ai_correction(uuid,text),
  public.save_correction_review_workspace(uuid,uuid,jsonb,integer),
  public.approve_manual_ai_correction(uuid,jsonb,integer) from public, anon, authenticated;
grant execute on function public.manage_failed_ai_correction(uuid,text),
  public.save_correction_review_workspace(uuid,uuid,jsonb,integer),
  public.approve_manual_ai_correction(uuid,jsonb,integer) to authenticated;


-- The generalized approval RPC checks ADMIN identity and optimistic draft revision.
revoke all on function public.approve_correction_review(uuid,jsonb,integer) from public, anon, authenticated;
grant execute on function public.approve_correction_review(uuid,jsonb,integer) to authenticated;

notify pgrst, 'reload schema';
commit;
