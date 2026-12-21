-- cuando_te_acomoda: esquema inicial (borrador para revisión, V1)
-- Pensado para Supabase (Postgres 15+). Usa auth.users y auth.uid() de Supabase.

-- En Supabase pgcrypto ya viene en el esquema "extensions"; por eso las funciones
-- usan search_path = public, extensions.
create extension if not exists pgcrypto;

create type meeting_status as enum ('open', 'closed', 'cancelled');
create type availability as enum ('yes', 'maybe', 'no');

-- updated_at automático
create function set_updated_at() returns trigger
language plpgsql as $$
begin
  new.updated_at := now();
  return new;
end $$;

-- ---------------------------------------------------------------------------
-- Reuniones: las crea un organizador con cuenta. Se comparten por slug.
-- ---------------------------------------------------------------------------
create table meetings (
  id              uuid primary key default gen_random_uuid(),
  organizer_id    uuid not null references auth.users (id) on delete cascade,
  slug            text not null unique check (slug ~ '^[a-z0-9-]{8,64}$'),
  title           text not null check (char_length(btrim(title)) between 1 and 120),
  description     text check (char_length(description) <= 2000),
  location        text check (char_length(location) <= 200),
  timezone        text not null default 'America/Santiago',
  ask_unit        boolean not null default false,   -- pedir "depto" o unidad a quien responde
  status          meeting_status not null default 'open',
  final_option_id uuid,                              -- opción elegida al cerrar
  closes_at       timestamptz,                       -- opcional: deja de aceptar respuestas
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  deleted_at      timestamptz
);
create index meetings_organizer_idx on meetings (organizer_id) where deleted_at is null;
create trigger meetings_updated_at before update on meetings
  for each row execute function set_updated_at();

-- ---------------------------------------------------------------------------
-- Opciones de fecha y hora de cada reunión
-- ---------------------------------------------------------------------------
create table meeting_options (
  id          uuid primary key default gen_random_uuid(),
  meeting_id  uuid not null references meetings (id) on delete cascade,
  starts_at   timestamptz not null,
  ends_at     timestamptz,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  deleted_at  timestamptz,
  check (ends_at is null or ends_at > starts_at),
  unique (id, meeting_id)                            -- para las FK compuestas
);
create unique index meeting_options_unique_start
  on meeting_options (meeting_id, starts_at) where deleted_at is null;
create trigger meeting_options_updated_at before update on meeting_options
  for each row execute function set_updated_at();

-- La opción final tiene que ser de la misma reunión
alter table meetings
  add constraint meetings_final_option_fk
  foreign key (final_option_id, id) references meeting_options (id, meeting_id);

-- ---------------------------------------------------------------------------
-- Respuestas: una por persona y reunión, sin cuenta. Se editan con un token
-- secreto que vuelve una sola vez al responder; aquí solo se guarda su hash.
-- ---------------------------------------------------------------------------
create table responses (
  id              uuid primary key default gen_random_uuid(),
  meeting_id      uuid not null references meetings (id) on delete cascade,
  display_name    text not null check (char_length(btrim(display_name)) between 1 and 80),
  unit            text check (char_length(unit) <= 20),
  comment         text check (char_length(comment) <= 500),
  edit_token_hash bytea not null unique,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  unique (id, meeting_id)
);
create index responses_meeting_idx on responses (meeting_id);
create trigger responses_updated_at before update on responses
  for each row execute function set_updated_at();

-- Disponibilidad de una respuesta para cada opción
create table response_choices (
  response_id  uuid not null,
  option_id    uuid not null,
  meeting_id   uuid not null,
  availability availability not null,
  primary key (response_id, option_id),
  foreign key (response_id, meeting_id) references responses (id, meeting_id) on delete cascade,
  foreign key (option_id, meeting_id) references meeting_options (id, meeting_id) on delete cascade
);
create index response_choices_option_idx on response_choices (option_id);

-- Conteo por opción (respeta los permisos de quien consulta)
create view option_tallies with (security_invoker = true) as
select o.id as option_id,
       o.meeting_id,
       o.starts_at,
       count(*) filter (where c.availability = 'yes')   as yes_count,
       count(*) filter (where c.availability = 'maybe') as maybe_count,
       count(*) filter (where c.availability = 'no')    as no_count
from meeting_options o
left join response_choices c on c.option_id = o.id
where o.deleted_at is null
group by o.id;

-- ---------------------------------------------------------------------------
-- Permisos (Row Level Security)
-- El organizador ve y edita lo suyo. Quien responde no lee tablas directo:
-- usa las funciones de abajo.
-- ---------------------------------------------------------------------------
alter table meetings         enable row level security;
alter table meeting_options  enable row level security;
alter table responses        enable row level security;
alter table response_choices enable row level security;

create policy organizer_all on meetings
  for all to authenticated
  using (organizer_id = auth.uid())
  with check (organizer_id = auth.uid());

create policy organizer_all on meeting_options
  for all to authenticated
  using (exists (select 1 from meetings m where m.id = meeting_id and m.organizer_id = auth.uid()))
  with check (exists (select 1 from meetings m where m.id = meeting_id and m.organizer_id = auth.uid()));

create policy organizer_read on responses
  for select to authenticated
  using (exists (select 1 from meetings m where m.id = meeting_id and m.organizer_id = auth.uid()));

create policy organizer_delete on responses
  for delete to authenticated
  using (exists (select 1 from meetings m where m.id = meeting_id and m.organizer_id = auth.uid()));

create policy organizer_read on response_choices
  for select to authenticated
  using (exists (select 1 from meetings m where m.id = meeting_id and m.organizer_id = auth.uid()));

-- ---------------------------------------------------------------------------
-- Funciones públicas (para quien responde, sin cuenta)
-- ---------------------------------------------------------------------------

-- Reunión abierta por slug, con sus opciones y conteos (sin nombres).
create function get_public_meeting(p_slug text) returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  select jsonb_build_object(
    'id', m.id, 'slug', m.slug, 'title', m.title, 'description', m.description,
    'location', m.location, 'timezone', m.timezone, 'ask_unit', m.ask_unit,
    'status', m.status, 'closes_at', m.closes_at, 'final_option_id', m.final_option_id,
    'options', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', t.option_id, 'starts_at', t.starts_at,
               'ends_at', o.ends_at,
               'yes', t.yes_count, 'maybe', t.maybe_count, 'no', t.no_count)
             order by t.starts_at)
      from option_tallies t join meeting_options o on o.id = t.option_id
      where t.meeting_id = m.id), '[]'::jsonb))
  from meetings m
  where m.slug = p_slug and m.deleted_at is null and m.status <> 'cancelled';
$$;

-- Guarda las elecciones de una respuesta. p_choices: {"<option_id>": "yes|maybe|no", ...}
create function _write_choices(p_response_id uuid, p_meeting_id uuid, p_choices jsonb)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare
  k text; v text;
begin
  if jsonb_typeof(p_choices) is distinct from 'object' then
    raise exception 'choices must be an object' using errcode = '22023';
  end if;
  delete from response_choices where response_id = p_response_id;
  for k, v in select key, value from jsonb_each_text(p_choices) loop
    if not exists (select 1 from meeting_options
                   where id = k::uuid and meeting_id = p_meeting_id and deleted_at is null) then
      raise exception 'option % does not belong to this meeting', k using errcode = '22023';
    end if;
    insert into response_choices (response_id, option_id, meeting_id, availability)
    values (p_response_id, k::uuid, p_meeting_id, v::availability);
  end loop;
end $$;

create function _open_meeting_id(p_slug text) returns uuid
language sql stable security definer set search_path = public, extensions as $$
  select id from meetings
  where slug = p_slug and deleted_at is null and status = 'open'
    and (closes_at is null or closes_at > now());
$$;

-- Nueva respuesta. Devuelve el token para editarla (no se puede recuperar después).
create function submit_response(
  p_slug text, p_display_name text, p_unit text, p_comment text, p_choices jsonb
) returns table (response_id uuid, edit_token text)
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_meeting uuid := _open_meeting_id(p_slug);
  v_token text := encode(gen_random_bytes(24), 'hex');
  v_id uuid;
begin
  if v_meeting is null then
    raise exception 'meeting not found or closed' using errcode = 'P0002';
  end if;
  insert into responses (meeting_id, display_name, unit, comment, edit_token_hash)
  values (v_meeting, btrim(p_display_name), nullif(btrim(p_unit), ''), nullif(btrim(p_comment), ''),
          digest(v_token, 'sha256'))
  returning id into v_id;
  perform _write_choices(v_id, v_meeting, p_choices);
  return query select v_id, v_token;
end $$;

-- Editar una respuesta propia con su token, mientras la reunión siga abierta.
create function update_response(
  p_edit_token text, p_display_name text, p_unit text, p_comment text, p_choices jsonb
) returns uuid
language plpgsql security definer set search_path = public, extensions as $$
declare
  v_id uuid; v_meeting uuid;
begin
  select r.id, r.meeting_id into v_id, v_meeting
  from responses r join meetings m on m.id = r.meeting_id
  where r.edit_token_hash = digest(p_edit_token, 'sha256')
    and m.deleted_at is null and m.status = 'open'
    and (m.closes_at is null or m.closes_at > now());
  if v_id is null then
    raise exception 'response not found or meeting closed' using errcode = 'P0002';
  end if;
  update responses
     set display_name = btrim(p_display_name),
         unit = nullif(btrim(p_unit), ''),
         comment = nullif(btrim(p_comment), '')
   where id = v_id;
  perform _write_choices(v_id, v_meeting, p_choices);
  return v_id;
end $$;

-- Leer la respuesta propia (para precargar el formulario al volver).
create function get_my_response(p_edit_token text) returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  select jsonb_build_object(
    'id', r.id, 'display_name', r.display_name, 'unit', r.unit, 'comment', r.comment,
    'choices', coalesce((select jsonb_object_agg(c.option_id, c.availability)
                         from response_choices c where c.response_id = r.id), '{}'::jsonb))
  from responses r
  where r.edit_token_hash = digest(p_edit_token, 'sha256');
$$;

-- Solo las funciones públicas quedan abiertas a anon
revoke all on function _write_choices(uuid, uuid, jsonb) from public;
revoke all on function _open_meeting_id(text) from public;
revoke all on function get_public_meeting(text) from public;
revoke all on function submit_response(text, text, text, text, jsonb) from public;
revoke all on function update_response(text, text, text, text, jsonb) from public;
revoke all on function get_my_response(text) from public;
grant execute on function get_public_meeting(text) to anon, authenticated;
grant execute on function submit_response(text, text, text, text, jsonb) to anon, authenticated;
grant execute on function update_response(text, text, text, text, jsonb) to anon, authenticated;
grant execute on function get_my_response(text) to anon, authenticated;
