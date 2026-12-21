-- cuando_te_acomoda: agente de horarios (V1). Borrador para revisión.
-- El agente corre en el servidor (función de Netlify) con la service_role key,
-- que se salta RLS para escribir aquí. El navegador nunca escribe en esta tabla.

create type agent_suggestion_kind as enum ('recommendation', 'new_dates');

-- Texto que el organizador publica al cerrar (por ejemplo, la explicación del agente)
alter table meetings add column final_note text check (char_length(final_note) <= 1000);

create table agent_suggestions (
  id                  uuid primary key default gen_random_uuid(),
  meeting_id          uuid not null references meetings (id) on delete cascade,
  kind                agent_suggestion_kind not null,
  summary             text not null check (char_length(summary) <= 2000),
  -- recommendation: la opción que gana según el ranking calculado en código
  recommended_option_id uuid,
  -- new_dates: [{"starts_at": "...", "ends_at": "...", "reason": "..."}], ya validadas en código
  proposed_slots      jsonb not null default '[]'::jsonb check (jsonb_typeof(proposed_slots) = 'array'),
  model               text not null,
  input_tokens        integer,
  output_tokens       integer,
  created_by          uuid not null references auth.users (id),
  created_at          timestamptz not null default now(),
  foreign key (recommended_option_id, meeting_id) references meeting_options (id, meeting_id)
);
create index agent_suggestions_meeting_idx on agent_suggestions (meeting_id, created_at desc);

alter table agent_suggestions enable row level security;

create policy organizer_read on agent_suggestions
  for select to authenticated
  using (exists (select 1 from meetings m where m.id = meeting_id and m.organizer_id = auth.uid()));

-- La vista pública ahora incluye final_note
create or replace function get_public_meeting(p_slug text) returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  select jsonb_build_object(
    'id', m.id, 'slug', m.slug, 'title', m.title, 'description', m.description,
    'location', m.location, 'timezone', m.timezone, 'ask_unit', m.ask_unit,
    'status', m.status, 'closes_at', m.closes_at, 'final_option_id', m.final_option_id,
    'final_note', m.final_note,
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
