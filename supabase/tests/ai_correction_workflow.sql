-- Run only against an isolated disposable Supabase instance after all migrations.
-- No API calls, customer data, charges, messages or remote migrations are used.
\set ON_ERROR_STOP on
begin;

-- Simulate legacy DEV policies with different names and no AI mode filter.
-- The new restrictive guards must work regardless of permissive policy names.
drop policy if exists "Teachers can read available or assigned essays" on public.essays;
drop policy if exists "Teachers can claim or update assigned essays" on public.essays;
create policy "Legacy teacher essay visibility" on public.essays for select to authenticated
using (public.get_my_role() = 'TEACHER' and (teacher_id is null or teacher_id = auth.uid()));
create policy "Legacy teacher essay assignment" on public.essays for update to authenticated
using (public.get_my_role() = 'TEACHER' and (teacher_id is null or teacher_id = auth.uid())
  and status in ('pending', 'correcting'))
with check (teacher_id = auth.uid());

-- Follow the repository fixture pattern: suppress unrelated application triggers
-- during synthetic identity/topic creation, then restore them for the workflow.
set local session_replication_role = replica;
insert into auth.users(id) values
 ('17000000-0000-4000-8000-000000000001'),
 ('17000000-0000-4000-8000-000000000002'),
 ('17000000-0000-4000-8000-000000000003');
insert into public.profiles(id,email,full_name,phone,document,role,status,correction_review_required) values
 ('17000000-0000-4000-8000-000000000001','ai-admin@example.test','AI Test Admin','11911111111','17111111111','ADMIN','active',false),
 ('17000000-0000-4000-8000-000000000002','ai-student@example.test','AI Test Student','11922222222','17222222222','STUDENT','active',false),
 ('17000000-0000-4000-8000-000000000003','ai-teacher@example.test','AI Test Teacher','11933333333','17333333333','TEACHER','active',true);
insert into public.essay_topics(id,title,axis,active) values
 ('27000000-0000-4000-8000-000000000001','Tema fictício de educação',(enum_range(null::public.thematic_axis))[1],true);
set local session_replication_role = origin;

create temporary table ai_test_state(key text primary key, value jsonb);
insert into ai_test_state values ('payload', '{
 "scores":{"c1":160,"c2":160,"c3":120,"c4":160,"c5":120},
 "comments":{"c1":"Linguagem.","c2":"Tema.","c3":"Argumentação.","c4":"Coesão.","c5":"Intervenção."},
 "general_comment":"Desenvolva seus argumentos.","main_bottleneck":"Argumentação pouco desenvolvida.",
 "next_essay_priorities":["Desenvolver os argumentos."],"rewrite_tasks":["Detalhar a conclusão."],
 "highlights":[{"id":"quote-1","text":"educação","compId":"c3","comment":"Explique como.","startIndex":5,"endIndex":13}]
}');

-- JavaScript counts the leading emoji as two UTF-16 code units.
do $$
begin
  if public.correction_utf16_position('🙂 A educação transforma.', 5) <> 5 then raise exception 'UTF-16 start mismatch'; end if;
  if public.correction_utf16_position('🙂 A educação transforma.', 1) is not null then raise exception 'Split surrogate was accepted'; end if;
  perform public.validate_review_correction((select value from ai_test_state where key='payload'),'🙂 A educação transforma.');
end;
$$;

-- The database rejects malformed proposals independently of application validation.
do $$
declare p jsonb := (select value from ai_test_state where key='payload'); invalid jsonb; rejected boolean;
begin
 for invalid in select value from jsonb_array_elements(jsonb_build_array(
   jsonb_set(p,'{scores,c1}','150'),
   jsonb_set(p,'{comments,c1}',to_jsonb(E'\n\t'::text)),
   jsonb_set(p,'{highlights,0,text}','"Trecho inexistente"'),
   jsonb_set(p,'{highlights,0,startIndex}','1'),
   jsonb_set(p,'{highlights}',(p->'highlights')||(p->'highlights'))
 )) loop
   rejected := false;
   begin perform public.validate_review_correction(invalid,'🙂 A educação transforma.');
   exception when others then rejected := true; end;
   if not rejected then raise exception 'Malformed correction passed database validation'; end if;
 end loop;
end;
$$;

update public.ai_correction_settings set enabled=false;
insert into public.essays(id,student_id,topic_id,title,thematic_axis,content,status)
 values('37000000-0000-4000-8000-000000000001','17000000-0000-4000-8000-000000000002',
 '27000000-0000-4000-8000-000000000001','Manual histórico','Teste','🙂 A educação transforma.','pending');
do $$
begin
 if exists(select 1 from public.ai_correction_jobs where essay_id='37000000-0000-4000-8000-000000000001') then
   raise exception 'Disabled generation queued an essay'; end if;
end;
$$;
update public.ai_correction_settings set methodology='Metodologia sintética de teste.',methodology_version='fixture-v1',enabled=true;
insert into public.essays(id,student_id,topic_id,title,thematic_axis,content,status)
 values('37000000-0000-4000-8000-000000000002','17000000-0000-4000-8000-000000000002',
 '27000000-0000-4000-8000-000000000001','Teste IA','Teste','🙂 A educação transforma.','pending');

do $$
declare j public.ai_correction_jobs; p jsonb := (select value from ai_test_state where key='payload'); rejected boolean := false;
begin
  perform set_config('request.jwt.claims','{"role":"service_role"}',true);
  select * into strict j from public.claim_ai_correction_job();
  if j.essay_id <> '37000000-0000-4000-8000-000000000002' or j.attempt_count <> 1 then raise exception 'Wrong job was claimed'; end if;
  if public.finish_ai_correction_job(j.id,gen_random_uuid(),p,'resp-stale',10,20) then raise exception 'Stale lease published'; end if;
  if not public.finish_ai_correction_job(j.id,j.lock_token,p,'resp-fixture',100,200) then raise exception 'Valid lease did not save'; end if;
  if (select status from public.essays where id=j.essay_id) <> 'correcting' then raise exception 'AI output published without approval'; end if;
  if (select general_comment from public.essays where id=j.essay_id) is not null then raise exception 'Proposal leaked into student fields'; end if;
  insert into ai_test_state select 'submission',to_jsonb(id) from public.correction_review_submissions where ai_job_id=j.id;
  insert into ai_test_state values('job',to_jsonb(j.id));
  -- Even service-role processing may not act as a human reviewer.
  begin perform public.approve_correction_review((select (value#>>'{}')::uuid from ai_test_state where key='submission'),null);
  exception when others then rejected := true; end;
  if not rejected then raise exception 'Processor approved its own correction'; end if;
end;
$$;

set local role authenticated;
set local "request.jwt.claims" = '{"role":"authenticated","sub":"17000000-0000-4000-8000-000000000002"}';
do $$
begin
  if exists(select 1 from public.ai_correction_jobs) or exists(select 1 from public.ai_correction_attempts)
    or exists(select 1 from public.correction_review_submissions) or exists(select 1 from public.correction_review_workspaces) then
    raise exception 'Student can read unpublished correction data';
  end if;
  if has_function_privilege('authenticated','public.claim_ai_correction_job()','execute') then raise exception 'Authenticated users can run the processor'; end if;
end;
$$;
set local "request.jwt.claims" = '{"role":"authenticated","sub":"17000000-0000-4000-8000-000000000003"}';
do $$
begin
 if not exists(select 1 from public.essays where id='37000000-0000-4000-8000-000000000001') then
   raise exception 'Teacher lost access to available manual work';
 end if;
 update public.essays set teacher_id=auth.uid(),status='correcting'
 where id='37000000-0000-4000-8000-000000000001';
 if not found then raise exception 'Teacher cannot claim available manual work'; end if;
 if exists(select 1 from public.essays where id='37000000-0000-4000-8000-000000000002') then raise exception 'Teacher can read unassigned AI work'; end if;
 update public.essays set teacher_id=auth.uid(),status='correcting' where id='37000000-0000-4000-8000-000000000002';
 if found then raise exception 'Teacher claimed AI work'; end if;
end;
$$;
reset role;

-- Human approval, draft conflict protection, immutable original and audit.
do $$
declare sid uuid := (select (value#>>'{}')::uuid from ai_test_state where key='submission');
 p jsonb := (select value from ai_test_state where key='payload'); rejected boolean; revision integer;
begin
 perform set_config('request.jwt.claims','{"role":"authenticated","sub":"17000000-0000-4000-8000-000000000001"}',true);
 rejected := false;
 begin update public.essays set status='corrected' where id='37000000-0000-4000-8000-000000000002';
 exception when others then rejected := true; end;
 if not rejected then raise exception 'Direct publication bypassed review'; end if;
 rejected := false;
 begin perform public.return_supervised_correction_to_teacher(sid,'Não existe professor autor.');
 exception when others then rejected := true; end;
 if not rejected then raise exception 'AI review was returned to a nonexistent teacher'; end if;
 p := jsonb_set(p,'{scores,c3}','160');
 revision := public.save_correction_review_workspace('37000000-0000-4000-8000-000000000002',sid,p,0);
 rejected := false;
 begin perform public.save_correction_review_workspace('37000000-0000-4000-8000-000000000002',sid,p,0);
 exception when others then rejected := true; end;
 if not rejected then raise exception 'Stale draft overwrote newer changes'; end if;
 rejected := false;
 begin perform public.approve_correction_review(sid,p,0);
 exception when others then rejected := true; end;
 if not rejected then raise exception 'Stale draft was published'; end if;
 perform public.approve_correction_review(sid,p,revision);
 if (select status from public.essays where id='37000000-0000-4000-8000-000000000002') <> 'corrected' then raise exception 'Approval did not publish'; end if;
 if (select teacher_id from public.essays where id='37000000-0000-4000-8000-000000000002') is not null then raise exception 'Admin was recorded as teacher'; end if;
 if (select payload#>>'{scores,c3}' from public.correction_review_submissions where id=sid) <> '120' then raise exception 'Original AI output was overwritten'; end if;
 if (select published_payload#>>'{scores,c3}' from public.correction_review_submissions where id=sid) <> '160' then raise exception 'Reviewed payload was not stored'; end if;
 if not exists(select 1 from public.admin_audit_events where resource_id=sid::text and action='correction_review.approved_with_changes') then raise exception 'Approval audit missing'; end if;
 rejected := false;
 begin perform public.approve_correction_review(sid,p,revision);
 exception when others then rejected := true; end;
 if not rejected then raise exception 'Duplicate approval succeeded'; end if;
end;
$$;

-- Exhausted retries, manual takeover, late completion fencing and recovery history.
insert into public.essays(id,student_id,topic_id,title,thematic_axis,content,status)
 values('37000000-0000-4000-8000-000000000003','17000000-0000-4000-8000-000000000002',
 '27000000-0000-4000-8000-000000000001','Teste recuperação','Teste','🙂 A educação transforma.','pending');
do $$
declare j public.ai_correction_jobs; p jsonb := (select value from ai_test_state where key='payload'); n integer; r integer; sid uuid;
begin
 perform set_config('request.jwt.claims','{"role":"service_role"}',true);
 for n in 1..3 loop
   select * into strict j from public.claim_ai_correction_job();
   perform public.fail_ai_correction_job(j.id,j.lock_token,'provider_unavailable',true);
   update public.ai_correction_jobs set next_attempt_at=now()-interval '1 second' where id=j.id;
 end loop;
 if (select status from public.ai_correction_jobs where id=j.id) <> 'failed' then raise exception 'Automatic retries did not stop'; end if;
 perform set_config('request.jwt.claims','{"role":"authenticated","sub":"17000000-0000-4000-8000-000000000001"}',true);
 perform public.manage_failed_ai_correction(j.id,'manual');
 perform set_config('request.jwt.claims','{"role":"service_role"}',true);
 if public.finish_ai_correction_job(j.id,j.lock_token,p,'resp-late',10,20) then raise exception 'Late AI response replaced manual takeover'; end if;
 perform set_config('request.jwt.claims','{"role":"authenticated","sub":"17000000-0000-4000-8000-000000000001"}',true);
 r := public.save_correction_review_workspace(j.essay_id,null,p,0);
 select submission_id into sid from public.approve_manual_ai_correction(j.id,p,r);
 if (select source from public.correction_review_submissions where id=sid) <> 'admin' then raise exception 'Manual authorship missing'; end if;
 if (select count(*) from public.ai_correction_attempts where job_id=j.id) <> 3 then raise exception 'Attempt history was lost'; end if;
 if (select status from public.ai_correction_jobs where id=j.id) <> 'completed' then raise exception 'Manual correction did not complete'; end if;
 if (select credit_cost from public.essays where id=j.essay_id) <> 1 then raise exception 'Recovery changed credit cost'; end if;
end;
$$;

-- Retry resets only the automatic retry cycle, not its historical attempt count.
insert into public.essays(id,student_id,topic_id,title,thematic_axis,content,status)
 values('37000000-0000-4000-8000-000000000004','17000000-0000-4000-8000-000000000002',
 '27000000-0000-4000-8000-000000000001','Teste nova tentativa','Teste','🙂 A educação transforma.','pending');
do $$
declare j public.ai_correction_jobs; old_token uuid; p jsonb := (select value from ai_test_state where key='payload');
begin
 perform set_config('request.jwt.claims','{"role":"service_role"}',true);
 select * into strict j from public.claim_ai_correction_job();
 perform public.fail_ai_correction_job(j.id,j.lock_token,'provider_auth_error',false);
 perform set_config('request.jwt.claims','{"role":"authenticated","sub":"17000000-0000-4000-8000-000000000001"}',true);
 perform public.manage_failed_ai_correction(j.id,'retry');
 perform set_config('request.jwt.claims','{"role":"service_role"}',true);
 select * into strict j from public.claim_ai_correction_job();
 if j.attempt_count <> 2 or j.cycle_attempt_count <> 1 then raise exception 'Retry erased attempts'; end if;
 old_token := j.lock_token;
 update public.ai_correction_jobs set locked_until=now()-interval '1 second' where id=j.id;
 select * into strict j from public.claim_ai_correction_job();
 if public.finish_ai_correction_job(j.id,old_token,p,'resp-expired',10,20) then raise exception 'Expired worker published'; end if;
 if not public.finish_ai_correction_job(j.id,j.lock_token,p,'resp-current',10,20) then raise exception 'Recovery did not finish'; end if;
end;
$$;

-- Claims are globally bounded; two workers cannot own the same task.
insert into public.essays(id,student_id,topic_id,title,thematic_axis,content,status)
select id,'17000000-0000-4000-8000-000000000002','27000000-0000-4000-8000-000000000001',
  'Teste concorrência','Teste','🙂 A educação transforma.','pending'
from unnest(array['37000000-0000-4000-8000-000000000005'::uuid,
 '37000000-0000-4000-8000-000000000006'::uuid,'37000000-0000-4000-8000-000000000007'::uuid]) ids(id);
do $$
declare first_job public.ai_correction_jobs; second_job public.ai_correction_jobs; third_job public.ai_correction_jobs;
 p jsonb := (select value from ai_test_state where key='payload');
begin
 perform set_config('request.jwt.claims','{"role":"service_role"}',true);
 select * into strict first_job from public.claim_ai_correction_job();
 select * into strict second_job from public.claim_ai_correction_job();
 if first_job.id = second_job.id then raise exception 'Duplicate job claim'; end if;
 if exists(select 1 from public.claim_ai_correction_job()) then raise exception 'Concurrency limit exceeded'; end if;
 perform public.finish_ai_correction_job(first_job.id,first_job.lock_token,p,'resp-first',10,20);
 select * into strict third_job from public.claim_ai_correction_job();
 if third_job.id in (first_job.id,second_job.id) then raise exception 'Claim reused an active or completed lease'; end if;
 perform public.finish_ai_correction_job(second_job.id,second_job.lock_token,p,'resp-second',10,20);
 perform public.finish_ai_correction_job(third_job.id,third_job.lock_token,p,'resp-third',10,20);
end;
$$;

-- Existing supervised teacher corrections retain their assignment and workflow.
update public.ai_correction_settings set enabled=false;
update public.essays set teacher_id='17000000-0000-4000-8000-000000000003',status='correcting'
 where id='37000000-0000-4000-8000-000000000001';
do $$
declare sid uuid; p jsonb := (select value from ai_test_state where key='payload');
begin
 perform set_config('request.jwt.claims','{"role":"authenticated","sub":"17000000-0000-4000-8000-000000000003"}',true);
 select submission_id into sid from public.submit_supervised_correction('37000000-0000-4000-8000-000000000001',p);
 perform set_config('request.jwt.claims','{"role":"authenticated","sub":"17000000-0000-4000-8000-000000000001"}',true);
 perform public.approve_supervised_correction(sid);
 if (select teacher_id from public.essays where id='37000000-0000-4000-8000-000000000001') <> '17000000-0000-4000-8000-000000000003' then
   raise exception 'Teacher assignment was changed'; end if;
 if (select source from public.correction_review_submissions where id=sid) <> 'teacher' then raise exception 'Teacher review source was changed'; end if;
end;
$$;

rollback;
