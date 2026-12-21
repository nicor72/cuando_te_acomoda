-- Pruebas de la tabla del agente. Correr después de schema_test.sql y 0002_agent.sql.
\set ON_ERROR_STOP on
grant select, insert, update, delete on agent_suggestions to anon, authenticated;

-- El servidor (dueño de la tabla, como la service_role) guarda una sugerencia
insert into agent_suggestions (meeting_id, kind, summary, recommended_option_id, model, created_by)
values ('10000000-0000-0000-0000-000000000001', 'recommendation', 'Gana el sábado 11:00.',
        '20000000-0000-0000-0000-000000000002', 'claude-opus-5-5', '00000000-0000-0000-0000-000000000001');

-- 1. La opción recomendada tiene que ser de la misma reunión
do $$ begin
  insert into agent_suggestions (meeting_id, kind, summary, recommended_option_id, model, created_by)
  values ('10000000-0000-0000-0000-000000000002', 'recommendation', 'x',
          '20000000-0000-0000-0000-000000000001', 'claude-opus-5-5', '00000000-0000-0000-0000-000000000002');
  raise exception 'debió fallar';
exception when foreign_key_violation then null; end $$;

-- 2. El organizador ve sus sugerencias; otro usuario no; nadie escribe desde el navegador
set role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000001', false);
do $$ begin
  assert (select count(*) from agent_suggestions) = 1, 'organizador ve su sugerencia';
end $$;
do $$ begin
  insert into agent_suggestions (meeting_id, kind, summary, model, created_by)
  values ('10000000-0000-0000-0000-000000000001', 'new_dates', 'x', 'm', '00000000-0000-0000-0000-000000000001');
  raise exception 'debió fallar';
exception when insufficient_privilege then null; end $$;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000002', false);
do $$ begin
  assert (select count(*) from agent_suggestions) = 0, 'otro usuario no ve sugerencias';
end $$;
reset role;

-- 3. anon no ve sugerencias, pero sí la nota final publicada
update meetings set final_note = 'Gana el sábado 11:00: 1 quizás y ningún no.'
where slug = 'asamblea-dic-2026';
set role anon;
do $$ begin
  assert (select count(*) from agent_suggestions) = 0, 'anon no ve sugerencias';
  assert get_public_meeting('asamblea-dic-2026')->>'final_note' like 'Gana el sábado%', 'nota final pública';
end $$;
reset role;

\echo 'OK: pruebas del agente pasaron'
