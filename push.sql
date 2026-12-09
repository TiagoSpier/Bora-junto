-- BORA JUNTO: notificações no celular (push). Rodar UMA vez em Supabase > SQL Editor > Run.
-- Como funciona:
--   * Cada celular que ativa as notificações fica salvo em push_subs.
--   * Todo aviso novo do sininho (notifications) e toda mensagem privada chamam a função "push"
--     (Edge Function do Supabase), que entrega a notificação no celular.
--   * Lembrete na véspera do evento, às 19h de Brasília.
-- As chaves (VAPID e segredo) ficam na tabela push_config, que o app não consegue ler.
-- Elas NÃO ficam neste arquivo: são gravadas à parte, direto no banco.

create extension if not exists pg_net;

-- Celulares com notificação ativada
create table if not exists push_subs (
  endpoint text primary key,
  user_id uuid not null references profiles(id) on delete cascade,
  p256dh text not null,
  auth text not null,
  created_at timestamptz not null default now()
);
alter table push_subs enable row level security;
drop policy if exists push_subs_meus on push_subs;
create policy push_subs_meus on push_subs for all to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());

-- Preferência: receber ou não mensagens (grupo e privadas) no celular
alter table profiles add column if not exists push_msgs boolean not null default true;

-- Configuração privada (só o banco e a Edge Function leem)
create table if not exists push_config (k text primary key, v text not null);
alter table push_config enable row level security;
revoke all on push_config from anon, authenticated;

-- Envia um push para uma pessoa (se ela tiver algum celular cadastrado)
create or replace function push_enviar(uid uuid, titulo text, corpo text, link text, tipo text)
returns void language plpgsql security definer set search_path = public as $$
declare u text; seg text; chave text;
begin
  if not exists (select 1 from push_subs where user_id = uid) then return; end if;
  if tipo in ('mensagem', 'dm') and not coalesce((select push_msgs from profiles where id = uid), true) then return; end if;
  select v into u from push_config where k = 'url';
  select v into seg from push_config where k = 'hook_secret';
  select v into chave from push_config where k = 'anon_key';
  if u is null then return; end if;
  perform net.http_post(
    url := u,
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-hook', seg, 'Authorization', 'Bearer ' || chave),
    body := jsonb_build_object('uid', uid, 'titulo', titulo, 'corpo', corpo, 'url', link, 'tag', tipo)
  );
exception when others then null; -- notificação nunca pode travar o app
end $$;
revoke all on function push_enviar(uuid, text, text, text, text) from public, anon, authenticated;

-- Todo aviso novo do sininho vira push
create or replace function push_apos_aviso() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform push_enviar(new.user_id, 'Bora Junto', new.text,
    case when new.activity_id is null then './?aba=conversas' else './?g=' || new.activity_id end,
    coalesce(new.type, 'aviso'));
  return new;
end $$;
drop trigger if exists notifications_push on notifications;
create trigger notifications_push after insert on notifications for each row execute function push_apos_aviso();

-- Mensagem privada vira push para a outra pessoa
create or replace function push_apos_dm() returns trigger
language plpgsql security definer set search_path = public as $$
declare t record; outro uuid; nome text;
begin
  select * into t from dm_threads where id = new.thread_id;
  outro := case when t.user_a = new.user_id then t.user_b else t.user_a end;
  select name into nome from profiles where id = new.user_id;
  perform push_enviar(outro, coalesce(nome, 'Alguém') || ' (mensagem privada)', left(new.content, 140), './?dm=' || new.thread_id, 'dm');
  return new;
end $$;
drop trigger if exists dm_messages_push on dm_messages;
create trigger dm_messages_push after insert on dm_messages for each row execute function push_apos_dm();

-- Lembrete na véspera (19h de Brasília = 22h UTC)
create or replace function lembrete_vespera() returns void
language plpgsql security definer set search_path = public as $$
begin
  insert into notifications (user_id, activity_id, type, text)
    select i.user_id, a.id, 'aviso',
      'Amanhã tem "' || a.title || '"! Confira o ponto de encontro, a previsão do tempo e o que levar.'
    from activities a join interests i on i.activity_id = a.id
    where a.event_date = (now() at time zone 'America/Sao_Paulo')::date + 1
      and coalesce(a.status, '') <> 'cancelado';
end $$;
revoke all on function lembrete_vespera() from public, anon, authenticated;
select cron.unschedule('bora-junto-vespera') where exists (select 1 from cron.job where jobname = 'bora-junto-vespera');
select cron.schedule('bora-junto-vespera', '0 22 * * *', 'select public.lembrete_vespera()');

notify pgrst, 'reload schema';
