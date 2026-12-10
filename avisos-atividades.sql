-- BORA JUNTO: avisos de atividade nova, cancelada, adiada e reativada (sininho + celular)
-- Rodar UMA vez em Supabase > SQL Editor > Run. Pode rodar de novo sem problema.
-- Os avisos entram em "notifications"; o push.sql já transforma cada aviso em notificação no celular.

-- Preferência de cada pessoa para atividades novas: 'todas', 'cidade' (só da cidade do perfil) ou 'nenhuma'
alter table profiles add column if not exists avisa_novas text not null default 'todas'
  check (avisa_novas in ('todas', 'cidade', 'nenhuma'));

-- Atividade nova: avisa quem pode participar (respeita "Só mulheres/Só homens", bloqueios e a preferência)
create or replace function avisa_atividade_nova() returns trigger
language plpgsql security definer set search_path = public as $$
declare quando text;
begin
  if coalesce(new.status, '') = 'cancelado' then return new; end if;
  quando := case when new.event_date is not null then ' · ' || to_char(new.event_date, 'DD/MM') else ' · data a combinar' end;
  insert into notifications (user_id, activity_id, type, text)
    select p.id, new.id, 'aviso',
      'Nova atividade em ' || new.city || ': "' || new.title || '"' || quando || '. Bora junto?'
    from profiles p
    where p.id <> new.creator_id
      and p.avisa_novas <> 'nenhuma'
      and (p.avisa_novas = 'todas' or lower(trim(coalesce(p.city, ''))) = lower(trim(new.city)))
      and genero_combina(new.publico, p.genero)
      and not exists (select 1 from blocks b where (b.blocker_id = p.id and b.blocked_id = new.creator_id)
                                               or (b.blocker_id = new.creator_id and b.blocked_id = p.id));
  return new;
exception when others then return new; -- aviso nunca pode impedir a criação da atividade
end $$;
drop trigger if exists activities_avisa_nova on activities;
create trigger activities_avisa_nova after insert on activities for each row execute function avisa_atividade_nova();

-- Cancelada, adiada ou reativada: avisa todo o grupo (menos quem organiza).
-- Roda no fim da transação e não repete se o app já tiver avisado sobre a mesma mudança.
create or replace function avisa_status_atividade() returns trigger
language plpgsql security definer set search_path = public as $$
declare msg text;
begin
  if new.status is not distinct from old.status then return null; end if;
  msg := case
    when new.status = 'cancelado' then 'Atividade cancelada: "' || new.title || '"' || coalesce('. Motivo: ' || nullif(trim(new.status_motivo), ''), '') || '.'
    when new.status = 'adiado' then 'Atividade adiada: "' || new.title || '". A data voltou para "a combinar": entre no grupo e vote numa nova data.'
    when old.status in ('cancelado', 'adiado') then 'Boa notícia: "' || new.title || '" está de volta!'
  end;
  if msg is null then return null; end if;
  insert into notifications (user_id, activity_id, type, text)
    select i.user_id, new.id, 'aviso', msg
    from interests i
    where i.activity_id = new.id and i.user_id <> new.creator_id
      and not exists (select 1 from notifications n where n.user_id = i.user_id and n.activity_id = new.id
                        and n.created_at >= now() - interval '2 minutes'
                        and n.text ilike case when new.status = 'cancelado' then '%cancel%' when new.status = 'adiado' then '%adiad%' else '%volta%' end);
  return null;
exception when others then return null;
end $$;
drop trigger if exists activities_avisa_status on activities;
create constraint trigger activities_avisa_status after update of status on activities
  deferrable initially deferred for each row execute function avisa_status_atividade();

notify pgrst, 'reload schema';
