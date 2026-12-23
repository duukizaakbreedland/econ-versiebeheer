-- ═══════════════════════════════════════════════════════════════════════════════
-- 016 — een model in TST en/of ACC terugzetten naar een versie die al bestaat
--
-- Gaat een update niet door, dan moet TST/ACC terug naar bijvoorbeeld de versie
-- van PROD. Registreren kan dat niet (de versie bestaat al), promoveren gaat
-- alleen vooruit, en terugdraaien vraagt een release die er niet altijd is.
--
-- Terugzetten komt als regel in deployment_logs te staan (soort TERUGGEZET), met
-- alle oude waarden. rollback_release kan het daardoor weer ongedaan maken.
-- PROD doet niet mee: daar gaat terug via het terugdraaien van de release.
-- ═══════════════════════════════════════════════════════════════════════════════

alter table deployment_logs add column if not exists soort text not null default 'RELEASE';
alter table deployment_logs drop constraint if exists deployment_logs_soort_check;
alter table deployment_logs add constraint deployment_logs_soort_check check (soort in ('RELEASE', 'TERUGGEZET'));

comment on column deployment_logs.soort is
  'RELEASE = promotie naar een omgeving; TERUGGEZET = een model teruggezet naar een bestaande versie (reden in notes).';

-- p_omgevingen: [{env_id, van, koppelingen: [{parent_version_id, interface_version_id,
--                 child_version_id, child_missing_in_export?}]}]
--   van = de versie die daar nu draait; koppelingen = de aanroepen zoals ze moeten worden
create or replace function public.revert_version(
  p_version_id uuid,
  p_omgevingen jsonb,
  p_reason     text,
  p_ticket     text
)
returns void
language plpgsql
security invoker
set search_path = public
as $$
declare
  v_mv     model_versions%rowtype;
  v_model  models%rowtype;
  v_env    environments%rowtype;
  v_ev     environment_versions%rowtype;
  v_old    dependencies%rowtype;
  v_o      record;
  v_k      record;
  v_log    uuid;
  v_oud    text;
  v_n      int;
begin
  if trim(coalesce(p_reason, '')) = '' then raise exception 'Geef een reden voor het terugzetten'; end if;
  if jsonb_array_length(coalesce(p_omgevingen, '[]'::jsonb)) = 0 then raise exception 'Kies minstens één omgeving'; end if;

  select * into v_mv from model_versions where id = p_version_id;
  if v_mv.id is null then raise exception 'Versie niet gevonden'; end if;
  select * into v_model from models where id = v_mv.model_id;
  if v_model.type <> 'MODEL' then raise exception 'Alleen een model is terug te zetten, geen interface'; end if;

  for v_o in
    select (x ->> 'env_id')::uuid as env_id, (x ->> 'van')::uuid as van,
           coalesce(x -> 'koppelingen', '[]'::jsonb) as koppelingen
      from jsonb_array_elements(p_omgevingen) x
  loop
    select * into v_env from environments where id = v_o.env_id;
    if v_env.id is null then raise exception 'Omgeving niet gevonden'; end if;
    if v_env.name not in ('TST', 'ACC') then
      raise exception 'Terugzetten kan alleen in TST en ACC. Draai voor % de release terug.', v_env.name;
    end if;
    select version into v_oud from model_versions where id = v_o.van and model_id = v_model.id;
    if v_oud is null then raise exception '% draait niet in %', v_model.name, v_env.name; end if;
    if v_o.van = p_version_id then raise exception '% staat in % al op %', v_model.name, v_env.name, v_mv.version; end if;

    insert into deployment_logs (environment_id, ticket, notes, deployed_by, soort)
    values (v_env.id, nullif(trim(coalesce(p_ticket, '')), ''), trim(p_reason), public.current_user_email(), 'TERUGGEZET')
    returning id into v_log;

    -- De versie zelf
    select * into v_ev from environment_versions
     where environment_id = v_env.id and model_version_id = p_version_id;
    insert into deployment_log_versions (deployment_log_id, model_version_id, role, was_present, previous_activated_at)
    values (v_log, p_version_id, 'DEPLOYED', v_ev.id is not null, v_ev.activated_at),
           (v_log, v_o.van,      'REPLACED', true,                 null);
    insert into environment_versions (environment_id, model_version_id, activated_at)
    values (v_env.id, p_version_id, now())
    on conflict (environment_id, model_version_id) do update set activated_at = now();

    -- De aanroepen: van de ouders, en wat de versie zelf aanroept
    v_n := 0;
    for v_k in
      select (x ->> 'parent_version_id')::uuid    as parent_version_id,
             (x ->> 'interface_version_id')::uuid as interface_version_id,
             cv.id                                as child_version_id,
             cv.model_id                          as child_model_id,
             coalesce((x ->> 'child_missing_in_export')::boolean, false) as missing
        from jsonb_array_elements(v_o.koppelingen) x
        join model_versions cv on cv.id = (x ->> 'child_version_id')::uuid
    loop
      if v_k.child_version_id <> p_version_id and v_k.parent_version_id <> p_version_id then
        raise exception 'Deze aanroep hoort niet bij %', v_model.name;
      end if;
      select * into v_old from dependencies
       where environment_id = v_env.id
         and parent_version_id = v_k.parent_version_id
         and child_model_id = v_k.child_model_id
       for update;
      if v_old.id is not null
         and v_old.child_version_id = v_k.child_version_id
         and v_old.interface_version_id = v_k.interface_version_id then
        continue;
      end if;

      insert into deployment_log_dependencies
        (deployment_log_id, parent_version_id, interface_version_id, child_model_id,
         old_child_version_id, old_interface_version_id, old_child_missing, new_child_version_id)
      values
        (v_log, v_k.parent_version_id, v_k.interface_version_id, v_k.child_model_id,
         v_old.child_version_id, v_old.interface_version_id, coalesce(v_old.child_missing_in_export, false), v_k.child_version_id);

      insert into dependencies (environment_id, parent_version_id, interface_version_id, child_version_id, child_missing_in_export)
      values (v_env.id, v_k.parent_version_id, v_k.interface_version_id, v_k.child_version_id, v_k.missing)
      on conflict (environment_id, parent_version_id, child_model_id) do update
        set previous_child_version_id = case when dependencies.child_version_id <> excluded.child_version_id
                                             then dependencies.child_version_id
                                             else dependencies.previous_child_version_id end,
            child_version_id          = excluded.child_version_id,
            interface_version_id      = excluded.interface_version_id,
            child_missing_in_export   = excluded.child_missing_in_export;
      v_n := v_n + 1;
    end loop;

    perform public.log_activity(
      'revert_version',
      format('%s in %s teruggezet van %s naar %s: %s', v_model.name, v_env.name, v_oud, v_mv.version, trim(p_reason)),
      jsonb_build_object('van', v_oud, 'naar', v_mv.version, 'reden', trim(p_reason),
                         'ticket', nullif(trim(coalesce(p_ticket, '')), ''), 'aanroepen', v_n),
      v_model.id, p_version_id, v_env.id, v_log);
  end loop;
end $$;

revoke execute on function public.revert_version(uuid, jsonb, text, text) from public, anon;
grant  execute on function public.revert_version(uuid, jsonb, text, text) to authenticated;
