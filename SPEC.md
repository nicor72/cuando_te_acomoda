# Spec: ¿Cuándo te acomoda? — V1

Estado: borrador para revisión (18 de diciembre de 2026; el 21 de diciembre el agente pasó a la V1 y se resolvieron las preguntas abiertas). Escrito con el método de la skill
`spec-driven-development` de addyosmani/agent-skills: primero el spec, tu revisión, y recién
después el plan y las tareas.

## De dónde partimos

El repo `nicor72/cuando_te_acomoda` (último commit el 4 de enero de 2020) es una app en
Create React App 3 con Apollo, Bulma (rbx) y gráficos de Victory. El backend era
**Graphcool**, un servicio GraphQL alojado que cerró el 1 de julio de 2020. Por eso la app
carga pero no muestra reuniones: la API `api.graph.cool` ya no existe, y los datos se fueron
con ella (no fue Heroku).

Lo que hacía:

- Mostraba **una sola** reunión (la primera de la lista), con nombre, descripción y lugar.
- Quien respondía marcaba las fechas que le acomodaban y ponía su nombre y número de depto.
  No había cuenta ni forma de editar; se guardaba en el navegador que ya respondió.
- Un panel en `/imanadmin` con email y contraseña dejaba editar la reunión, sus opciones y
  ver resultados (gráfico y tabla con nombre y depto).

Modelo de datos antiguo: `Reunion (name, description, where)`, `Option (date, hour)` como
texto, `Answer (author, depto)` por cada opción marcada, y `User (email, password)`.

Problemas que el nuevo diseño corrige: fechas guardadas como texto, una fila por opción en
vez de una respuesta por persona, una sola reunión a la vez, sin enlace propio por reunión,
y una contraseña de ejemplo en texto plano dentro del repo público.

## Decisiones (confirmadas el 21 de diciembre de 2026)

1. Sigue siendo una app web, pensada primero para celular.
2. Sirve para cualquier grupo, no solo un edificio. Pedir "depto" o unidad queda como opción
   de cada reunión (`ask_unit`), porque el uso original era una asamblea de edificio.
3. Puede haber **varias reuniones**, cada una con su enlace (`/r/<slug>`).
4. Cualquier persona puede crear una cuenta y organizar reuniones (entra con un enlace por
   correo, sin contraseña), para que quien vea la demo la pueda probar. Quien responde no
   necesita cuenta.
5. Cada persona responde una vez por reunión y marca cada opción como **sí, quizás o no**.
   Puede volver y editar su respuesta mientras la reunión siga abierta.
6. Quien responde ve cuántos dijeron sí o quizás en cada opción, pero **no los nombres**.
   Los nombres y deptos los ve solo quien organiza (como antes).
7. Horarios guardados con zona horaria; por defecto `America/Santiago`.
8. La base parte en el plan gratis de Supabase, con la pausa por inactividad asumida.
9. Se reescribe sobre el repo `cuando_te_acomoda`, para conservar la historia del proyecto.
10. El agente se arma con el SDK oficial de Anthropic (`@anthropic-ai/sdk`), no con VoltAgent.

## Objetivo

Que alguien que organiza una reunión pueda proponer varias fechas, mandar un enlace y saber
en pocos minutos cuál le acomoda a más gente, sin que nadie tenga que crear una cuenta para
responder.

Historias de usuario:

- Como organizador, creo una reunión con título, descripción, lugar y de 2 a 20 opciones de
  fecha y hora, y obtengo un enlace para compartir.
- Como organizador, veo quién respondió, qué marcó cada persona y qué opción gana, y puedo
  cerrar la reunión eligiendo la fecha final.
- Como invitado, abro el enlace, marco sí, quizás o no en cada opción, pongo mi nombre (y depto
  si se pide) y envío.
- Como invitado, vuelvo al mismo enlace desde el mismo navegador y edito mi respuesta.
- Como invitado, cuando la reunión se cierra, veo la fecha elegida.
- Como organizador, al cerrar le pido al agente una recomendación y recibo qué opción gana y
  por qué en una o dos frases (por ejemplo, "el martes 19:00: 8 sí y 2 quizás, y nadie dijo
  no"). Puedo publicar esa explicación junto a la fecha final.
- Como organizador, si ninguna opción junta suficiente gente, le pido al agente fechas nuevas
  y recibo de 2 a 4 propuestas con su razón, basadas en los sí y quizás. Yo decido cuáles se
  agregan como opciones.

## Stack

| Parte | Elección | Por qué |
|---|---|---|
| Frontend | React + TypeScript con Vite | Mismo React que ya conoces, sin Create React App, que está abandonado |
| Datos en el cliente | supabase-js y TanStack Query | Caché y estados de carga sin Apollo |
| Estilos | CSS propio, sin framework | La app es chica; menos dependencias que mantener |
| Base de datos | Supabase (Postgres) | Postgres estándar, que se puede exportar y mover; incluye login y permisos por fila |
| Login organizador | Supabase Auth, enlace mágico por correo | No hay contraseñas que guardar |
| Esquema | Migraciones SQL en el repo (`supabase/migrations`) | El esquema vive en git; si el proveedor cae, se recrea en cualquier Postgres |
| Hosting | Netlify para el frontend | Ya lo usas para nicolasroman.com |
| Respaldo | `supabase db dump` semanal a un lugar privado | Lección de Graphcool: los datos no pueden depender de un solo servicio |
| Agente | SDK oficial `@anthropic-ai/sdk` con Claude Opus 5.5 (`claude-opus-5-5`) | Soporte directo de Anthropic; VoltAgent tenía 7 vulnerabilidades altas el 18 de diciembre |
| Servidor del agente | Función de Netlify (Node) | La API key de Anthropic queda en el servidor, nunca en el navegador |
| Servidor MCP | `@modelcontextprotocol/sdk`, como en `voltagent-proto` | Las mismas herramientas del agente, para usar la app desde Claude Desktop o Claude Code |

Ojo con el plan gratis de Supabase: pausa el proyecto después de 7 días con poca actividad.
Los datos no se pierden y se puede restaurar hasta un año después, pero la app queda caída
hasta reactivarla a mano. Para una app de uso esporádico eso pasa seguido. Se decidió partir
así y pasar a un plan pagado si la app se usa en serio.

## Agente de horarios

Corre solo cuando el organizador lo pide desde su panel, nunca solo ni para los invitados.

**Cómo funciona.** El navegador llama a la función `agent` con el id de la reunión y el token
de sesión del organizador. La función revisa que la reunión sea suya, arma los datos y llama al
agente. El agente usa el tool runner del SDK (`client.beta.messages.toolRunner` con
herramientas `betaZodTool`), y sus herramientas son las mismas que expone el servidor MCP:

| Herramienta | Qué hace |
|---|---|
| `get_availability(meeting_id)` | Opciones con sus conteos y un patrón anónimo por persona ("Persona 3: sí, quizás, no") |
| `rank_options(meeting_id)` | Ranking calculado en código: más sí, luego más quizás, luego menos no, luego la fecha más próxima |
| `propose_slots(meeting_id, window)` | Revisa que las fechas propuestas sean futuras, estén dentro del rango que dio el organizador, no repitan una opción y respeten la zona horaria |

**Recomendación.** La opción ganadora la decide `rank_options`, no el modelo. El modelo
responde en un formato fijo (salida estructurada con `output_config.format`): el id de la
opción y la explicación. Si el id no es el del ranking, la función lo rechaza y reintenta una
vez.

**Configuración del modelo.** `claude-opus-5-5` con pensamiento adaptativo y esfuerzo
`medium`. Se revisa siempre `stop_reason`, y se activa el respaldo del servidor
(`fallbacks: "default"`, beta `server-side-fallback-2026-07-01`) para cuando el modelo rechace una solicitud.

**Fechas nuevas.** Se ofrecen cuando la mejor opción tiene sí o quizás de menos del 60% de
quienes respondieron. El agente mira qué días y horas juntan más sí y quizás y propone de 2 a 4
horarios parecidos dentro del rango que da el organizador. Todo pasa por `propose_slots`, y las
fechas solo se agregan como opciones cuando el organizador las acepta.

**Privacidad.** Al modelo no se le mandan nombres, deptos ni comentarios, solo conteos y patrones
anónimos.

**Costos y límites.** Máximo 10 llamadas por reunión al día, contadas en `agent_suggestions`.
Cada llamada guarda el modelo y los tokens usados. La API de Anthropic se cobra aparte de tu
plan de Claude, con una API key propia. Para desarrollar en tu computador basta
`ant auth login` (o la variable `ANTHROPIC_API_KEY`); en Netlify va como variable de entorno.

## Modelo de datos

El SQL completo está en `supabase/migrations/0001_init.sql` y `0002_agent.sql`. Se probó en un
Postgres 16 local con `supabase/tests/schema_test.sql` y `agent_test.sql`, y todas las pruebas
pasan.

```mermaid
erDiagram
  auth_users ||--o{ meetings : organiza
  meetings ||--o{ meeting_options : tiene
  meetings ||--o{ responses : recibe
  responses ||--o{ response_choices : marca
  meeting_options ||--o{ response_choices : en
  meetings |o--o| meeting_options : "opción final"
  meetings ||--o{ agent_suggestions : recibe
```

| Tabla | Campos clave | Notas |
|---|---|---|
| `meetings` | `organizer_id`, `slug` único, `title`, `description`, `location`, `timezone`, `ask_unit`, `status` (open, closed, cancelled), `final_option_id`, `closes_at`, `deleted_at` | El slug es el enlace público, difícil de adivinar |
| `meeting_options` | `meeting_id`, `starts_at` y `ends_at` (timestamptz), `deleted_at` | No se repite la misma hora en una reunión |
| `responses` | `meeting_id`, `display_name`, `unit` (el antiguo depto), `comment`, `edit_token_hash` | Una por persona; el token para editar se guarda solo como hash |
| `response_choices` | `response_id`, `option_id`, `availability` (yes, maybe, no) | Llaves foráneas compuestas impiden marcar una opción de otra reunión |
| vista `option_tallies` | conteo de sí, quizás y no por opción | |
| `agent_suggestions` | `meeting_id`, `kind` (recommendation, new_dates), `summary`, `recommended_option_id`, `proposed_slots`, `model`, tokens, `created_by` | Solo la función del servidor escribe; el organizador lee las suyas |
| `meetings.final_note` | texto público al cerrar | Donde va la explicación del agente si el organizador la publica |

Permisos (Row Level Security):

- El organizador lee y edita solo sus reuniones, opciones y respuestas.
- Quien responde no lee tablas directo. Usa cuatro funciones: `get_public_meeting(slug)`
  (reunión, opciones y conteos, sin nombres), `submit_response(...)` (devuelve el token una
  sola vez), `update_response(token, ...)` y `get_my_response(token)`.
- Al cerrar la reunión o pasar `closes_at`, ya no se aceptan respuestas ni ediciones.

## Comandos

```
Instalar:      npm install
Dev:           npm run dev                  # Vite en http://localhost:5173
Base local:    npx supabase start            # Postgres y Auth locales en Docker
Migraciones:   npx supabase db reset         # recrea la base local con supabase/migrations
Tipos:         npx supabase gen types typescript --local > src/lib/database.types.ts
Tests:         npm test                     # Vitest
Tests e2e:     npm run test:e2e             # Playwright contra la base local
Tests SQL:     psql -f supabase/tests/schema_test.sql -f supabase/tests/agent_test.sql
Funciones:     npx netlify dev               # Vite y la función del agente juntos
MCP:           npm run mcp                  # servidor MCP por stdio, para Claude Desktop o Code
Eval agente:   npm run eval:agent           # casos fijos contra el modelo real (cuesta API)
Lint:          npm run lint
Build:         npm run build
```

## Estructura del proyecto

```
src/
  pages/          → Rutas: Home, Login, Dashboard, MeetingEditor, PublicMeeting
  components/     → Piezas de UI (OptionGrid, AvailabilityToggle, ResultsTable)
  lib/            → supabase client, tipos generados, formato de fechas
  hooks/          → useMeeting, useMyResponse, etc. sobre TanStack Query
agent/
  tools.ts        → get_availability, rank_options, propose_slots (lógica pura y probada)
  agent.ts        → agente con el SDK de Anthropic y sus herramientas
  prompts.ts      → instrucciones del agente
mcp/
  server.ts       → las mismas herramientas por MCP
netlify/functions/
  agent.ts        → revisa la sesión del organizador, aplica el límite y llama al agente
evals/            → casos de reuniones con la opción ganadora esperada
supabase/
  migrations/     → SQL versionado
  tests/          → Pruebas del esquema y de permisos
e2e/              → Pruebas Playwright de los flujos completos
SPEC.md           → Este documento
.claude/skills/    → Skills de SDD (spec-driven-development y planning-and-task-breakdown,
                    de addyosmani/agent-skills, MIT; origen en SOURCE.md), para que
                    Claude Code siga el mismo método al trabajar en el repo
tasks/            → plan.md y todo.md (después de aprobar el spec)
```

## Estilo de código

TypeScript estricto, componentes de función, nombres en inglés y textos de la UI en español.

```tsx
export function AvailabilityToggle({ value, onChange, label }: {
  value: Availability | undefined
  onChange: (next: Availability) => void
  label: string
}) {
  return (
    <fieldset className="availability">
      <legend>{label}</legend>
      {(['yes', 'maybe', 'no'] as const).map((option) => (
        <label key={option}>
          <input type="radio" name={label} checked={value === option}
                 onChange={() => onChange(option)} />
          {AVAILABILITY_LABEL[option]}
        </label>
      ))}
    </fieldset>
  )
}
```

## Estrategia de pruebas

- **SQL:** pruebas del esquema y los permisos (ya existe `schema_test.sql`). Corren en CI
  contra un Postgres limpio.
- **Unitarias (Vitest y Testing Library):** formato de fechas y zonas horarias, conteo y
  orden de resultados, componentes del formulario.
- **E2E (Playwright):** crear reunión, responder desde otro navegador, editar, cerrar.
- **Agente sin costo (Vitest):** herramientas como funciones puras (ranking, empates, fechas
  pasadas o repetidas, zona horaria) y el agente completo con un cliente de Anthropic falso que
  devuelve respuestas grabadas, para probar el flujo en CI sin API key.
- **Función del agente:** rechaza sin sesión, rechaza reuniones de otro organizador, aplica el
  límite diario y nunca manda nombres al modelo (la prueba revisa lo que se envía).
- **Eval con el modelo real:** unas 10 reuniones de ejemplo con la opción ganadora esperada y
  casos que piden fechas nuevas. Se corre a mano antes de cambiar el prompt o el modelo, no en CI.
- Cada tarea entra con sus pruebas; no se baja ni se salta una prueba para que pase CI.

## Límites

- **Siempre:** correr las pruebas antes de cada commit; validar en la base (checks y RLS),
  no solo en el formulario; formularios accesibles (labels, foco, contraste).
- **Preguntar primero:** cambios al esquema después de aprobarlo, dependencias nuevas,
  cambios de proveedor, cualquier push o PR al repo.
- **Nunca:** claves o contraseñas en el repo; la `service_role` key o la API key de Anthropic
  en el frontend; respaldos con datos de personas en el repo público; nombres, deptos o
  comentarios en lo que se manda al modelo; agregar opciones o cerrar una reunión sin que el
  organizador lo confirme.

## Criterios de éxito

1. Un organizador crea una reunión con 3 opciones y obtiene un enlace en menos de 1 minuto.
2. Un invitado responde desde el celular sin crear cuenta, en menos de 30 segundos.
3. El invitado edita su respuesta volviendo al enlace desde el mismo navegador.
4. Un invitado no puede ver nombres ni deptos de otros, ni listar reuniones, ni marcar
   opciones de otra reunión (cubierto por pruebas SQL).
5. Con la reunión cerrada, nadie puede responder ni editar, y se muestra la fecha final.
6. `npx supabase db reset` recrea la base completa desde el repo.
7. Existe al menos un respaldo probado (restaurado en una base local).
8. Lighthouse de accesibilidad sobre 95 en la página pública.
9. La recomendación del agente nombra siempre la misma opción que `rank_options`, en los 10
   casos del eval, y llega en menos de 20 segundos.
10. Cuando ninguna opción llega al 60%, el agente propone de 2 a 4 fechas válidas (futuras,
    dentro del rango, sin repetir) y ninguna se agrega sin la confirmación del organizador.

## Fuera de alcance (para después)

- Que el agente mire calendarios reales para proponer fechas (V2).
- Sincronizar con Google Calendar o enviar invitaciones (V2).
- Recordatorios por correo a quienes no han respondido (V2).
- Que el invitado edite desde otro dispositivo (necesitaría enlace por correo) (V2).
- Varias personas organizando la misma reunión (V2).
- Migrar datos antiguos: no hay de dónde, Graphcool cerró.

## Preguntas abiertas

Ninguna por ahora. Las seis preguntas del borrador quedaron resueltas en Decisiones.

## Notas para la reescritura

- El trabajo va en una rama nueva de `cuando_te_acomoda`, que reemplaza el código antiguo.
- Los PRs abiertos de dependencias pierden sentido con la reescritura; cerrarlos es decisión tuya.
- La contraseña de ejemplo en `server/types.graphql` queda en la historia de git aunque se borre
  el archivo; si la usas en otro lado, conviene cambiarla.
