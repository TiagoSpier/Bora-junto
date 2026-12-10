-- BORA JUNTO: confirmação de presença (Vou / Não vou). Rodar UMA vez em Supabase > SQL Editor > Run.
-- Regras:
--   * Vale para atividades com data marcada que não estão canceladas nem adiadas.
--   * O pedido abre 3 dias antes da data (aviso no sininho e no celular às 10h).
--   * Na véspera, às 12h, quem ainda não respondeu recebe o último aviso.
--   * Prazo: véspera às 20h. Depois disso, quem não respondeu aparece como "não vai" no grupo
--     e o app pede a resposta antes de deixar usar o resto (decisão do produto).
--   * Dá para mudar a resposta até o dia da atividade. Quem organiza não precisa confirmar.

create table if not exists presencas (
  activity_id uuid not null references activities(id) on delete cascade,
  user_id uuid not null references profiles(id) on delete cascade,
  resposta text not null check (resposta in ('vou', 'nao_vou')),
  respondido_em timestamptz not null default now(),
  primary key (activity_id, user_id)
);
alter table presencas enable row level security;
revoke insert, update, delete on presencas from anon, authenticated;
-- Quem está no grupo vê as respostas do grupo
drop policy if exists presencas_ver on presencas;
create policy presencas_ver on presencas for select to authenticated
  using (exists (select 1 from interests i where i.activity_id = presencas.activity_id and i.user_id = auth.uid()));

create or replace function presenca_hoje() returns date
language sql stable as $$ select (now() at time zone 'America/Sao_Paulo')::date $$;

-- Responder (ou mudar a resposta)
create or replace function presenca_responder(atividade uuid, resp text) returns void
language plpgsql security definer set search_path = public as $$
declare eu uuid := auth.uid(); a record;
begin
  if eu is null then raise exception 'Entre na sua conta.'; end if;
  if resp not in ('vou', 'nao_vou') then raise exception 'Resposta inválida.'; end if;
  if not exists (select 1 from interests where activity_id = atividade and user_id = eu) then
    raise exception 'Só quem está no grupo pode responder.'; end if;
  select * into a from activities where id = atividade;
  if a.event_date is null or coalesce(a.status, '') in ('cancelado', 'adiado') then
    raise exception 'Esta atividade não está com data confirmada.'; end if;
  if presenca_hoje() > a.event_date then raise exception 'A atividade já aconteceu.'; end if;
  insert into presencas (activity_id, user_id, resposta) values (atividade, eu, resp)
  on conflict (activity_id, user_id) do update set resposta = excluded.resposta, respondido_em = now();
end $$;
revoke all on function presenca_responder(uuid, text) from public, anon;
grant execute on function presenca_responder(uuid, text) to authenticated;

-- Avisos: abre o pedido (3 dias antes, ou assim que faltar 3 dias ou menos) e último aviso na véspera
create or replace function presenca_avisos(ultimo boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  insert into notifications (user_id, activity_id, type, text)
    select i.user_id, a.id, 'aviso',
      case when ultimo
        then 'Último aviso: você vai em "' || a.title || '" amanhã? Confirme até as 20h de hoje.'
        else 'Confirme sua presença: você vai em "' || a.title || '" (' || to_char(a.event_date, 'DD/MM') || ')? Responda no grupo.' end
    from activities a join interests i on i.activity_id = a.id
    where a.event_date is not null and coalesce(a.status, '') not in ('cancelado', 'adiado')
      and i.user_id <> a.creator_id
      and not exists (select 1 from presencas p where p.activity_id = a.id and p.user_id = i.user_id)
      and case when ultimo then a.event_date = presenca_hoje() + 1
               else a.event_date between presenca_hoje() + 1 and presenca_hoje() + 3
                 and not exists (select 1 from notifications n where n.user_id = i.user_id and n.activity_id = a.id
                                   and n.text like 'Confirme sua presença%') end;
end $$;
revoke all on function presenca_avisos(boolean) from public, anon, authenticated;

select cron.unschedule('bora-junto-presenca') where exists (select 1 from cron.job where jobname = 'bora-junto-presenca');
select cron.unschedule('bora-junto-presenca-ultimo') where exists (select 1 from cron.job where jobname = 'bora-junto-presenca-ultimo');
select cron.schedule('bora-junto-presenca', '0 13 * * *', 'select public.presenca_avisos(false)');        -- 10h de Brasília
select cron.schedule('bora-junto-presenca-ultimo', '0 15 * * *', 'select public.presenca_avisos(true)'); -- 12h de Brasília

notify pgrst, 'reload schema';

-- ========== Confirmação do organizador: "o evento continua de pé?" ==========
-- Véspera 10h: pede a confirmação. 16h: lembra. 20h: avisa o grupo se ainda não confirmou
-- (e o app pede a resposta ao organizador antes de continuar).
alter table activities add column if not exists org_confirmado_em timestamptz;

-- Se a data mudar, as confirmações antigas (do organizador e dos participantes) não valem mais
create or replace function org_confirma_reset() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.event_date is distinct from old.event_date then
    new.org_confirmado_em := null;
    delete from presencas where activity_id = new.id and compareceu is null; -- nova data: todos confirmam de novo
  end if;
  return new;
end $$;
drop trigger if exists activities_org_reset on activities;
create trigger activities_org_reset before update of event_date on activities for each row execute function org_confirma_reset();

create or replace function evento_confirmar(atividade uuid) returns void
language plpgsql security definer set search_path = public as $$
declare a record;
begin
  select * into a from activities where id = atividade;
  if a.creator_id is distinct from auth.uid() then raise exception 'Só quem organiza pode confirmar o evento.'; end if;
  if a.event_date is null or coalesce(a.status, '') in ('cancelado', 'adiado') then raise exception 'Esta atividade não está com data marcada.'; end if;
  if presenca_hoje() > a.event_date then raise exception 'A atividade já aconteceu.'; end if;
  update activities set org_confirmado_em = now() where id = atividade;
  insert into notifications (user_id, activity_id, type, text)
    select i.user_id, a.id, 'aviso', 'Confirmado pelo organizador: "' || a.title || '" está de pé ' ||
      case when a.event_date = presenca_hoje() then 'hoje' when a.event_date = presenca_hoje() + 1 then 'amanhã' else 'em ' || to_char(a.event_date, 'DD/MM') end || '! ✅'
    from interests i where i.activity_id = a.id and i.user_id <> a.creator_id;
end $$;
revoke all on function evento_confirmar(uuid) from public, anon;
grant execute on function evento_confirmar(uuid) to authenticated;

create or replace function org_avisos(fase text) returns void
language plpgsql security definer set search_path = public as $$
begin
  -- organizador (pedido às 10h, lembrete às 16h, último às 20h)
  insert into notifications (user_id, activity_id, type, text)
    select a.creator_id, a.id, 'aviso', case fase
      when 'pedido' then 'Amanhã tem "' || a.title || '". Continua de pé? Confira a previsão do tempo e confirme, adie ou cancele no grupo.'
      when 'lembrete' then 'O grupo está esperando: "' || a.title || '" continua de pé amanhã? Confirme no grupo.'
      else 'Você ainda não confirmou "' || a.title || '". O grupo foi avisado. Confirme, adie ou cancele agora.' end
    from activities a
    where a.event_date = presenca_hoje() + 1 and coalesce(a.status, '') not in ('cancelado', 'adiado') and a.org_confirmado_em is null;
  -- grupo, às 20h, se o organizador não respondeu
  if fase = 'prazo' then
    insert into notifications (user_id, activity_id, type, text)
      select i.user_id, a.id, 'aviso', 'Atenção: o organizador ainda não confirmou se "' || a.title || '" continua amanhã. Fale com ele no grupo antes de sair de casa.'
      from activities a join interests i on i.activity_id = a.id
      where a.event_date = presenca_hoje() + 1 and coalesce(a.status, '') not in ('cancelado', 'adiado') and a.org_confirmado_em is null
        and i.user_id <> a.creator_id;
  end if;
end $$;
revoke all on function org_avisos(text) from public, anon, authenticated;

select cron.unschedule(j) from unnest(array['bora-junto-org-pedido', 'bora-junto-org-lembrete', 'bora-junto-org-prazo']) j
  where exists (select 1 from cron.job where jobname = j);
select cron.schedule('bora-junto-org-pedido', '0 13 * * *', $c$select public.org_avisos('pedido')$c$);     -- 10h de Brasília
select cron.schedule('bora-junto-org-lembrete', '0 19 * * *', $c$select public.org_avisos('lembrete')$c$); -- 16h
select cron.schedule('bora-junto-org-prazo', '0 23 * * *', $c$select public.org_avisos('prazo')$c$);       -- 20h

notify pgrst, 'reload schema';
