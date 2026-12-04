-- BORA JUNTO: alerta de segurança (rodar UMA vez em Supabase > SQL Editor > Run)
-- Como funciona:
--   1. Antes de sair, a pessoa marca "Estou saindo" no grupo e informa o horário previsto de volta.
--   2. A última posição só é guardada quando a própria pessoa toca no botão (nunca em segundo plano).
--   3. Ao voltar, toca em "Voltei bem".
--   4. A cada 5 minutos o banco confere quem passou do horário sem confirmar a volta
--      e manda aviso no sininho para a própria pessoa e para os outros membros do grupo.
--   5. A posição é apagada 7 dias depois.
-- O contato de confiança (nome e WhatsApp) fica salvo só no celular da pessoa, nunca no banco.

create table if not exists safety_checkins (
  id uuid primary key default gen_random_uuid(),
  activity_id uuid not null references activities(id) on delete cascade,
  user_id uuid not null references profiles(id) on delete cascade,
  status text not null default 'em_atividade' check (status in ('em_atividade','atrasado','voltou')),
  started_at timestamptz not null default now(),
  return_at timestamptz not null,
  last_lat double precision,
  last_lng double precision,
  last_pos_at timestamptz,
  finished_at timestamptz,
  alerted_at timestamptz,
  unique (activity_id, user_id)
);

-- Os avisos do sininho precisam de um tipo; este padrão também conserta os avisos de conversa privada.
alter table notifications alter column type set default 'aviso';

alter table safety_checkins enable row level security;
-- Ninguém lê ou altera a tabela direto: tudo passa pelas funções abaixo, que conferem as regras.
revoke all on safety_checkins from anon, authenticated;

-- A pessoa participa do grupo?
create or replace function seg_no_grupo(atividade uuid, quem uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from interests where activity_id = atividade and user_id = quem);
$$;

-- "Estou saindo"
create or replace function seg_sair(atividade uuid, volta timestamptz, lat double precision default null, lng double precision default null)
returns void language plpgsql security definer set search_path = public as $$
declare eu uuid := auth.uid();
begin
  if eu is null then raise exception 'Entre na sua conta.'; end if;
  if not seg_no_grupo(atividade, eu) then raise exception 'SEM_GRUPO'; end if;
  if volta is null or volta <= now() then raise exception 'VOLTA_PASSADA'; end if;
  if volta > now() + interval '7 days' then raise exception 'VOLTA_LONGE'; end if;
  insert into safety_checkins (activity_id, user_id, status, started_at, return_at, last_lat, last_lng, last_pos_at, finished_at, alerted_at)
  values (atividade, eu, 'em_atividade', now(), volta, lat, lng, case when lat is null then null else now() end, null, null)
  on conflict (activity_id, user_id) do update set
    status = 'em_atividade', started_at = now(), return_at = excluded.return_at,
    last_lat = excluded.last_lat, last_lng = excluded.last_lng, last_pos_at = excluded.last_pos_at,
    finished_at = null, alerted_at = null;
end $$;

-- Mudar o horário previsto de volta
create or replace function seg_nova_volta(atividade uuid, volta timestamptz)
returns void language plpgsql security definer set search_path = public as $$
begin
  if volta is null or volta <= now() then raise exception 'VOLTA_PASSADA'; end if;
  if volta > now() + interval '7 days' then raise exception 'VOLTA_LONGE'; end if;
  update safety_checkins set return_at = volta, status = 'em_atividade', alerted_at = null
    where activity_id = atividade and user_id = auth.uid() and status <> 'voltou';
end $$;

-- "Atualizar minha posição" (quando = hora em que o celular pegou a posição, útil se estava sem sinal)
create or replace function seg_posicao(atividade uuid, lat double precision, lng double precision, quando timestamptz default now())
returns void language sql security definer set search_path = public as $$
  update safety_checkins set last_lat = lat, last_lng = lng, last_pos_at = least(coalesce(quando, now()), now())
    where activity_id = atividade and user_id = auth.uid() and status <> 'voltou'
      and (last_pos_at is null or last_pos_at <= least(coalesce(quando, now()), now()));
$$;

-- "Voltei bem"
create or replace function seg_voltei(atividade uuid) returns void
language plpgsql security definer set search_path = public as $$
declare eu uuid := auth.uid(); estava text; nome text; t text;
begin
  select status into estava from safety_checkins where activity_id = atividade and user_id = eu;
  update safety_checkins set status = 'voltou', finished_at = now()
    where activity_id = atividade and user_id = eu and status <> 'voltou';
  if estava = 'atrasado' then  -- avisa o grupo que está tudo bem
    select name into nome from profiles where id = eu;
    select title into t from activities where id = atividade;
    insert into notifications (user_id, activity_id, text)
      select i.user_id, atividade, coalesce(nome, 'Alguém') || ' confirmou que voltou bem de "' || coalesce(t, 'atividade') || '".'
      from interests i where i.activity_id = atividade and i.user_id <> eu;
  end if;
end $$;

-- O que o grupo vê (sem o contato de confiança, que nem fica no banco)
create or replace function seg_grupo(atividade uuid)
returns table (user_id uuid, nome text, status text, started_at timestamptz, return_at timestamptz,
               last_lat double precision, last_lng double precision, last_pos_at timestamptz, finished_at timestamptz)
language sql stable security definer set search_path = public as $$
  select s.user_id, p.name, s.status, s.started_at, s.return_at, s.last_lat, s.last_lng, s.last_pos_at, s.finished_at
  from safety_checkins s left join profiles p on p.id = s.user_id
  where s.activity_id = atividade and seg_no_grupo(atividade, auth.uid())
    and (s.status <> 'voltou' or s.finished_at > now() - interval '1 day')
  order by s.started_at;
$$;

-- Conferência automática de atrasos (roda a cada 5 minutos)
create or replace function seg_verifica_atrasos() returns void
language plpgsql security definer set search_path = public as $$
declare r record; hora text;
begin
  for r in
    select s.*, p.name as nome, a.title as titulo from safety_checkins s
    left join profiles p on p.id = s.user_id left join activities a on a.id = s.activity_id
    where s.status = 'em_atividade' and s.return_at < now() and s.alerted_at is null
  loop
    hora := to_char(r.return_at at time zone 'America/Sao_Paulo', 'HH24:MI');
    update safety_checkins set status = 'atrasado', alerted_at = now() where id = r.id;
    insert into notifications (user_id, activity_id, text) values (r.user_id, r.activity_id,
      'Passou das ' || hora || ' e você ainda não confirmou a volta de "' || coalesce(r.titulo, 'atividade') || '". Se está tudo bem, toque em "Voltei bem".');
    insert into notifications (user_id, activity_id, text)
      select i.user_id, r.activity_id, coalesce(r.nome, 'Alguém') || ' previu voltar de "' || coalesce(r.titulo, 'atividade') ||
             '" às ' || hora || ' e ainda não confirmou. Tente falar com a pessoa. Se não conseguir, ligue 193 (Bombeiros).'
      from interests i where i.activity_id = r.activity_id and i.user_id <> r.user_id;
  end loop;
  -- privacidade: apaga posições com mais de 7 dias
  update safety_checkins set last_lat = null, last_lng = null
    where last_lat is not null and coalesce(finished_at, return_at) < now() - interval '7 days';
end $$;

revoke all on function seg_verifica_atrasos() from public, anon, authenticated;
revoke all on function seg_no_grupo(uuid, uuid) from public, anon;
grant execute on function seg_sair(uuid, timestamptz, double precision, double precision) to authenticated;
grant execute on function seg_nova_volta(uuid, timestamptz) to authenticated;
grant execute on function seg_posicao(uuid, double precision, double precision, timestamptz) to authenticated;
grant execute on function seg_voltei(uuid) to authenticated;
grant execute on function seg_grupo(uuid) to authenticated;
revoke all on function seg_sair(uuid, timestamptz, double precision, double precision) from anon;
revoke all on function seg_nova_volta(uuid, timestamptz) from anon;
revoke all on function seg_posicao(uuid, double precision, double precision, timestamptz) from anon;
revoke all on function seg_voltei(uuid) from anon;
revoke all on function seg_grupo(uuid) from anon;

-- Agenda a conferência a cada 5 minutos
create extension if not exists pg_cron with schema pg_catalog;
select cron.schedule('bora-junto-alerta-seguranca', '*/5 * * * *', 'select public.seg_verifica_atrasos()');

notify pgrst, 'reload schema';
