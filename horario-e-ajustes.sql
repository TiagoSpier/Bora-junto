-- Horário do rolê (opcional)
alter table public.activities add column if not exists hora time;

create or replace function public.hora_txt(h time) returns text
language sql immutable set search_path to 'public' as $$
  select extract(hour from h)::int || 'h' || case when extract(minute from h) > 0 then to_char(h, 'MI') else '' end $$;

-- Lembrete da véspera com o horário
create or replace function public.lembrete_vespera() returns void
language plpgsql security definer set search_path to 'public' as $$
begin
  insert into notifications (user_id, activity_id, type, text)
    select i.user_id, a.id, 'aviso',
      'Amanhã' || coalesce(', às ' || hora_txt(a.hora) || ',', '') || ' tem "' || a.title || '"! ' ||
      case when s.total is not null and s.total > s.feitos
        then 'Faltam ' || (s.total - s.feitos) || case when s.total - s.feitos = 1 then ' item' else ' itens' end || ' no seu checklist do que levar.'
        when s.total is not null and s.total > 0 then 'Seu checklist está completo. Confira o ponto de encontro e a previsão do tempo.'
        else 'Confira o ponto de encontro, a previsão do tempo e o checklist do que levar.' end
    from activities a join interests i on i.activity_id = a.id
    left join checklist_status s on s.user_id = i.user_id and s.activity_id = a.id
    where a.event_date = (now() at time zone 'America/Sao_Paulo')::date + 1
      and coalesce(a.status, '') <> 'cancelado';
end $$;

-- Na véspera, o organizador também é lembrado do que falta combinar
create or replace function public.org_avisos(fase text) returns void
language plpgsql security definer set search_path to 'public' as $$
begin
  -- organizador (pedido às 10h, lembrete às 16h, último às 20h)
  insert into notifications (user_id, activity_id, type, text)
    select a.creator_id, a.id, 'aviso', case fase
      when 'pedido' then 'Amanhã tem "' || a.title || '". Continua de pé? Confira a previsão do tempo e confirme, adie ou cancele no grupo.' ||
        case when a.hora is null and coalesce(a.meeting_point, '') ~* '^\s*(a combinar.*)?$' then ' Falta definir o horário e o ponto de encontro.'
             when a.hora is null then ' Falta definir o horário.'
             when coalesce(a.meeting_point, '') ~* '^\s*(a combinar.*)?$' then ' Falta definir o ponto de encontro.' else '' end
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

-- Tocar no aviso de mensagem abre direto a aba Chat
create or replace function public.push_apos_aviso() returns trigger
language plpgsql security definer set search_path to 'public' as $$
begin
  perform push_enviar(new.user_id, 'Bora Junto', new.text,
    case when new.activity_id is null then './?aba=conversas'
      else './?g=' || new.activity_id || case when new.type = 'mensagem' then '&aba=chat' else '' end end,
    coalesce(new.type, 'aviso'));
  return new;
end $$;

-- Ajustes preventivos: funções internas não podem ser chamadas por fora, nem as demais por quem não entrou na conta
do $$ declare f record; begin
  for f in select p.oid::regprocedure as fn, p.prorettype = 'trigger'::regtype as gat from pg_proc p
           where p.pronamespace = 'public'::regnamespace and p.prosecdef and p.prokind = 'f' loop
    if f.gat then execute format('revoke all on function %s from public, anon, authenticated', f.fn);
    elsif has_function_privilege('anon', f.fn::oid, 'execute') then
      execute format('revoke all on function %s from public, anon', f.fn);
      execute format('grant execute on function %s to authenticated, service_role', f.fn);
    end if;
  end loop;
end $$;
alter function public.album_atividade_do_caminho(text) set search_path to 'public';
alter function public.evento_volta_confirmado() set search_path to 'public';
alter function public.evento_bloqueia_entrada() set search_path to 'public';
alter function public.genero_combina(text, text) set search_path to 'public';
alter function public.genero_travado() set search_path to 'public';
alter function public.lixo_hoje() set search_path to 'public';
alter function public.presenca_hoje() set search_path to 'public';
alter function public.presenca_prazo(date) set search_path to 'public';
