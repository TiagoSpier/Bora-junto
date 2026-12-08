-- BORA JUNTO: Lixo zero com pontos (rodar UMA vez em Supabase > SQL Editor > Run)
-- Como funciona:
--   1. No dia da atividade (8h), o sininho lembra o grupo de trazer o lixo de volta.
--   2. No dia seguinte (8h), lembra de enviar a foto do lixo recolhido.
--   3. Do dia da atividade até 7 dias depois, cada participante envia UMA foto do lixo que trouxe.
--      A foto é a comprovação: cada envio vale 10 pontos.
--   4. A foto fica no armazenamento privado "album" e só o grupo vê.

create table if not exists lixo_coletas (
  id uuid primary key default gen_random_uuid(),
  activity_id uuid not null references activities(id) on delete cascade,
  user_id uuid not null references profiles(id) on delete cascade,
  path text not null,
  created_at timestamptz not null default now(),
  unique (activity_id, user_id)
);

alter table lixo_coletas enable row level security;
-- Ninguém lê ou altera a tabela direto: tudo passa pelas funções abaixo, que conferem as regras.
revoke all on lixo_coletas from anon, authenticated;

create or replace function lixo_hoje() returns date
language sql stable as $$ select (now() at time zone 'America/Sao_Paulo')::date $$;

-- Enviar a foto (ou trocar a foto já enviada)
create or replace function lixo_enviar(atividade uuid, foto text) returns void
language plpgsql security definer set search_path = public as $$
declare eu uuid := auth.uid(); a record;
begin
  if eu is null then raise exception 'Entre na sua conta.'; end if;
  if not exists (select 1 from interests where activity_id = atividade and user_id = eu) then
    raise exception 'Só quem está no grupo pode enviar.'; end if;
  select * into a from activities where id = atividade;
  if a.status = 'cancelado' then raise exception 'Esta atividade foi cancelada.'; end if;
  if a.event_date is null or lixo_hoje() < a.event_date then
    raise exception 'O envio abre no dia da atividade.'; end if;
  if lixo_hoje() > a.event_date + 7 then raise exception 'O prazo de envio já terminou.'; end if;
  if foto is null or foto not like atividade::text || '/' || eu::text || '/%' then
    raise exception 'Foto inválida.'; end if;
  insert into lixo_coletas (activity_id, user_id, path) values (atividade, eu, foto)
  on conflict (activity_id, user_id) do update set path = excluded.path, created_at = now();
end $$;

-- Quem do grupo já recolheu (só membros do grupo enxergam)
create or replace function lixo_grupo(atividade uuid)
returns table (user_id uuid, nome text, path text, created_at timestamptz)
language sql stable security definer set search_path = public as $$
  select l.user_id, p.name, l.path, l.created_at
  from lixo_coletas l left join profiles p on p.id = l.user_id
  where l.activity_id = atividade
    and exists (select 1 from interests where activity_id = atividade and user_id = auth.uid())
  order by l.created_at;
$$;

-- Pontos de uma pessoa (10 por foto enviada)
create or replace function lixo_pontos(quem uuid default null) returns integer
language sql stable security definer set search_path = public as $$
  select (count(*) * 10)::int from lixo_coletas where user_id = coalesce(quem, auth.uid());
$$;

-- Lembretes diários no sininho
create or replace function lixo_lembretes() returns void
language plpgsql security definer set search_path = public as $$
begin
  -- dia da atividade
  insert into notifications (user_id, activity_id, text)
    select i.user_id, a.id, 'Hoje é dia de "' || a.title || '"! Leve um saco e traga seu lixo de volta. Depois, envie a foto no grupo e ganhe 10 pontos 🌱'
    from activities a join interests i on i.activity_id = a.id
    where a.event_date = lixo_hoje() and coalesce(a.status, '') <> 'cancelado';
  -- dia seguinte: só para quem ainda não enviou
  insert into notifications (user_id, activity_id, text)
    select i.user_id, a.id, 'Recolheu seu lixo em "' || a.title || '"? Envie a foto no grupo e ganhe 10 pontos 🌱'
    from activities a join interests i on i.activity_id = a.id
    where a.event_date = lixo_hoje() - 1 and coalesce(a.status, '') <> 'cancelado'
      and not exists (select 1 from lixo_coletas l where l.activity_id = a.id and l.user_id = i.user_id);
end $$;

revoke all on function lixo_lembretes() from public, anon, authenticated;
revoke all on function lixo_enviar(uuid, text) from public, anon;
revoke all on function lixo_grupo(uuid) from public, anon;
revoke all on function lixo_pontos(uuid) from public, anon;
grant execute on function lixo_enviar(uuid, text) to authenticated;
grant execute on function lixo_grupo(uuid) to authenticated;
grant execute on function lixo_pontos(uuid) to authenticated;

-- Roda todo dia às 8h de Brasília (11h UTC): lembrete do dia e lembrete do dia seguinte
select cron.unschedule('bora-junto-lixo') where exists (select 1 from cron.job where jobname = 'bora-junto-lixo');
select cron.schedule('bora-junto-lixo', '0 11 * * *', 'select public.lixo_lembretes()');

notify pgrst, 'reload schema';
