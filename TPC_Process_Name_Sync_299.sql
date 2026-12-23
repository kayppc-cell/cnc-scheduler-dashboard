-- TPC299: complete the existing Process-edit transaction with single-Step name synchronization.
-- Installation changes no production rows and does not replace existing functions or calendar rules.
begin;
set local lock_timeout='5s';
do $check$
begin
 if to_regprocedure('public.tpc_edit_pending_processes(jsonb)') is null then
  raise exception 'Install the existing TPC_Process_Edit_Setup.sql before TPC_Process_Name_Sync_299.sql';
 end if;
end $check$;
create or replace function public.tpc_edit_pending_processes_v2(p_data jsonb)
returns jsonb language plpgsql security definer set search_path='' set timezone='UTC' as $$
declare result jsonb; stage jsonb; old_step jsonb; old_job jsonb;
 route public.tpc_flow_steps; job public.cnc_jobs; synced integer:=0;
begin
 if p_data->>'process_name_sync_version' is distinct from '1' then
  raise exception 'Process-name synchronization version required; refresh the editor';
 end if;
 -- All original role grants, snapshots, calendar checks, locks, history and rollback behavior
 -- remain in the existing function. Any subsequent exception rolls that entire call back too.
 result:=public.tpc_edit_pending_processes(p_data);
 if result->>'ok' is distinct from 'true' then raise exception 'Original Process edit was not confirmed'; end if;
 for stage in select value from jsonb_array_elements(p_data->'steps') loop
  if stage->'sync_single_step_name' is distinct from 'true'::jsonb then continue; end if;
  select value into old_step from jsonb_array_elements(p_data->'expected_steps')
   where value->>'id'=stage->>'id';
  select value into old_job from jsonb_array_elements(p_data->'expected_jobs')
   where value->>'id'=stage->>'job_id';
  if old_step is null or old_job is null or
     (jsonb_typeof(old_step->'substeps')='array' and jsonb_array_length(old_step->'substeps')>1) or
     (jsonb_typeof(old_job->'step_progress'->'steps')='array' and jsonb_array_length(old_job->'step_progress'->'steps')>1) then
   raise exception 'Cannot replace a multi-Step description with a single Process name';
  end if;
  if jsonb_typeof(stage->'substeps') is distinct from 'array' or jsonb_array_length(stage->'substeps')<>1
     or stage->'substeps'->>0 is distinct from stage->>'name' then
   raise exception 'Single-Step name differs from Process';
  end if;
  select * into route from public.tpc_flow_steps where id=(stage->>'id')::uuid;
  select * into job from public.cnc_jobs where id=route.job_id;
  if route.case_id::text is distinct from p_data->>'case_id' or route.cycle is distinct from (p_data->>'expected_cycle')::integer
     or route.job_id is distinct from (stage->>'job_id')::bigint or route.name is distinct from stage->>'name'
     or public.tpc_process_edit_lock_reason(to_jsonb(job))<>''
     or job.step_name is distinct from route.name
     or jsonb_typeof(job.step_progress->'steps') is distinct from 'array'
     or jsonb_array_length(job.step_progress->'steps')<>1
     or job.step_progress->'steps'->0->>'name' is distinct from route.name then
   raise exception 'Route, job and current Step names must agree; entire edit cancelled';
  end if;
  update public.tpc_flow_steps set substeps=stage->'substeps'
   where id=route.id and substeps is distinct from stage->'substeps';
  synced:=synced+1;
 end loop;
 return result||jsonb_build_object('process_name_sync_version',1,'synchronized_single_steps',synced);
end $$;
revoke all on function public.tpc_edit_pending_processes_v2(jsonb) from public,anon,authenticated;
grant execute on function public.tpc_edit_pending_processes_v2(jsonb) to service_role;
notify pgrst,'reload schema';
commit;
select to_regprocedure('public.tpc_edit_pending_processes_v2(jsonb)') is not null as process_name_sync_299_installed;
