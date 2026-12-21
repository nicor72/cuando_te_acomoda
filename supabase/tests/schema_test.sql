-- Pruebas del esquema. Correr después de la migración. Falla con error si algo no se cumple.
\set ON_ERROR_STOP on
grant usage on schema public to anon, authenticated;
grant select, insert, update, delete on all tables in schema public to anon, authenticated;

insert into auth.users values ('00000000-0000-0000-0000-000000000001', 'org@example.com'),
                              ('00000000-0000-0000-0000-000000000002', 'otro@example.com');
insert into meetings (id, organizer_id, slug, title, ask_unit)
values ('10000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001',
        'asamblea-dic-2026', 'Asamblea de copropietarios', true);
insert into meeting_options (id, meeting_id, starts_at) values
  ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', '2027-01-08 20:00-03'),
  ('20000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000001', '2027-01-09 11:00-03');

-- 1. Alguien sin cuenta responde y recibe un token
set role anon;
select set_config('test.token', edit_token, false)
from submit_response('asamblea-dic-2026', ' Ana ', '304', null,
  '{"20000000-0000-0000-0000-000000000001":"yes","20000000-0000-0000-0000-000000000002":"maybe"}');

-- 2. anon no puede leer tablas directo
do $$ begin
  assert (select count(*) from responses) = 0, 'anon no debería ver respuestas';
  assert (select count(*) from meetings) = 0, 'anon no debería listar reuniones';
end $$;

-- 3. La vista pública muestra conteos
do $$ declare j jsonb := get_public_meeting('asamblea-dic-2026'); begin
  assert j->>'title' = 'Asamblea de copropietarios', 'título';
  assert (j->'options'->0->>'yes')::int = 1, 'conteo yes';
  assert (j->'options'->1->>'maybe')::int = 1, 'conteo maybe';
  assert j::text not like '%Ana%', 'la vista pública no muestra nombres';
end $$;

-- 4. Editar con el token
select update_response(current_setting('test.token'), 'Ana', '304', 'Llego tarde',
  '{"20000000-0000-0000-0000-000000000001":"no"}');
do $$ declare j jsonb := get_my_response(current_setting('test.token')); begin
  assert j->'choices'->>'20000000-0000-0000-0000-000000000001' = 'no', 'edición';
  assert not (j->'choices' ? '20000000-0000-0000-0000-000000000002'), 'opción quitada';
end $$;

-- 5. Una opción de otra reunión se rechaza
do $$ begin
  perform submit_response('asamblea-dic-2026', 'Beto', null, null,
    '{"99999999-0000-0000-0000-000000000000":"yes"}');
  raise exception 'debió fallar';
exception when sqlstate '22023' then null; end $$;

-- 6. anon no puede llamar la función interna
do $$ begin
  perform _write_choices(gen_random_uuid(), gen_random_uuid(), '{}');
  raise exception 'debió fallar';
exception when insufficient_privilege then null; end $$;
reset role;

-- 7. El organizador ve los nombres; otro usuario no
set role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000001', false);
do $$ begin
  assert (select count(*) from responses) = 1, 'organizador ve su respuesta';
  assert (select display_name from responses) = 'Ana', 'nombre recortado';
end $$;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000002', false);
do $$ begin
  assert (select count(*) from responses) = 0, 'otro usuario no ve respuestas';
  assert (select count(*) from meetings) = 0, 'otro usuario no ve la reunión';
end $$;
do $$ begin
  insert into meetings (organizer_id, slug, title)
  values ('00000000-0000-0000-0000-000000000001', 'robada-123', 'x');
  raise exception 'debió fallar';
exception when insufficient_privilege then null; end $$;
reset role;

-- 8. Al cerrar, ya no se aceptan respuestas ni ediciones
update meetings set status = 'closed', final_option_id = '20000000-0000-0000-0000-000000000002'
where slug = 'asamblea-dic-2026';
set role anon;
do $$ begin
  perform update_response(current_setting('test.token'), 'Ana', null, null, '{}');
  raise exception 'debió fallar';
exception when sqlstate 'P0002' then null; end $$;
reset role;

-- 9. La opción final debe ser de la misma reunión
insert into meetings (id, organizer_id, slug, title)
values ('10000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000002', 'otra-reunion', 'Otra');
do $$ begin
  update meetings set final_option_id = '20000000-0000-0000-0000-000000000001' where slug = 'otra-reunion';
  raise exception 'debió fallar';
exception when foreign_key_violation then null; end $$;

\echo 'OK: todas las pruebas del esquema pasaron'
