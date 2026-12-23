-- Rolê aberto ou privado: no privado, só entra quem o organizador aceitar.
-- Os pedidos ficam em lista_espera (a mesma tabela da fila de vagas).
alter table public.activities add column if not exists privado boolean not null default false;

-- Trava no banco: ninguém entra direto num rolê privado, nem por fora do app
create or replace function public.privado_confere() returns trigger
language plpgsql security definer set search_path to 'public' as $$
declare a activities;
begin
  select * into a from activities where id = new.activity_id;
  if a.privado and new.user_id <> a.creator_id and auth.uid() is distinct from a.creator_id then
    raise exception 'PRIVADO';
  end if;
  return new;
end $$;
drop trigger if exists interests_privado on public.interests;
create trigger interests_privado before insert on public.interests for each row execute function privado_confere();

-- A fila automática não vale no privado. Sem limite de vagas (rolê que voltou a ser aberto), entra todo mundo que esperava
create or replace function public.espera_promove(atividade uuid) returns void
language plpgsql security definer set search_path to 'public' as $$
declare a activities; prox record;
begin
  loop
    select * into a from activities where id = atividade;
    exit when a.id is null or a.privado or coalesce(a.status, '') = 'cancelado'
      or (a.event_date is not null and (now() at time zone 'America/Sao_Paulo')::date > a.event_date)
      or (a.max_people is not null and vagas_ocupadas(a) >= a.max_people);
    select * into prox from lista_espera where activity_id = atividade order by created_at limit 1;
    exit when prox.user_id is null;
    delete from lista_espera where activity_id = atividade and user_id = prox.user_id;
    begin
      insert into interests (activity_id, user_id) values (atividade, prox.user_id) on conflict do nothing;
      -- entrou perto do evento: já conta como "vou" (pode mudar no grupo)
      if a.event_date is not null and a.event_date - (now() at time zone 'America/Sao_Paulo')::date <= 3 then
        insert into presencas (activity_id, user_id, resposta) values (atividade, prox.user_id, 'vou') on conflict do nothing;
      end if;
      insert into notifications (user_id, activity_id, type, text)
        values (prox.user_id, atividade, 'aviso', 'Abriu uma vaga em "' || a.title || '" e você saiu da lista de espera: já está no grupo! 🎉');
    exception when others then null; -- se não der para essa pessoa, segue para a próxima
    end;
  end loop;
exception when others then null; -- a fila nunca pode travar quem está saindo do grupo
end $$;

-- Pedir para entrar (privado) ou entrar na lista de espera (aberto e lotado)
create or replace function public.espera_entrar(atividade uuid) returns integer
language plpgsql security definer set search_path to 'public' as $$
declare eu uuid := auth.uid(); a activities; g text; novo boolean;
begin
  select * into a from activities where id = atividade;
  if a.id is null or coalesce(a.status, '') = 'cancelado' then raise exception 'Esta atividade não está disponível.'; end if;
  if exists (select 1 from interests where activity_id = atividade and user_id = eu) then raise exception 'Você já está no grupo.'; end if;
  select genero into g from profiles where id = eu;
  if not genero_combina(a.publico, g) then raise exception 'Este grupo é para outro público.'; end if;
  if exists (select 1 from blocks b where (b.blocker_id = eu and b.blocked_id = a.creator_id) or (b.blocker_id = a.creator_id and b.blocked_id = eu)) then
    raise exception 'Não é possível entrar nesta lista.'; end if;
  insert into lista_espera (activity_id, user_id) values (atividade, eu) on conflict do nothing;
  novo := found;
  perform espera_promove(atividade); -- se por acaso já houver vaga, entra na hora (só no aberto)
  if novo and exists (select 1 from lista_espera where activity_id = atividade and user_id = eu) then
    insert into notifications (user_id, activity_id, type, text)
      select a.creator_id, atividade, 'aviso', coalesce((select nullif(name, '') from profiles where id = eu), 'Alguém') ||
        case when a.privado then ' pediu para entrar em "' || a.title || '". Aceite ou recuse no grupo.'
        else ' entrou na lista de espera de "' || a.title || '" (' ||
          (select count(*) from lista_espera where activity_id = atividade) || ' na fila). Quer abrir mais vagas? Veja no grupo.' end;
  end if;
  return (select count(*) from lista_espera l where l.activity_id = atividade
            and l.created_at <= (select created_at from lista_espera where activity_id = atividade and user_id = eu));
end $$;

-- O organizador aceita ou recusa um pedido
create or replace function public.pedido_responder(atividade uuid, pessoa uuid, aceitar boolean) returns void
language plpgsql security definer set search_path to 'public' as $$
declare a activities;
begin
  select * into a from activities where id = atividade for update;
  if a.id is null or auth.uid() is null or a.creator_id is distinct from auth.uid() then raise exception 'Só quem organiza pode responder aos pedidos.'; end if;
  if not exists (select 1 from lista_espera where activity_id = atividade and user_id = pessoa) then raise exception 'Este pedido não existe mais.'; end if;
  if aceitar then
    insert into interests (activity_id, user_id) values (atividade, pessoa) on conflict do nothing; -- respeita vagas, público e cancelamento
    if a.event_date is not null and a.event_date - (now() at time zone 'America/Sao_Paulo')::date between 0 and 3 then
      insert into presencas (activity_id, user_id, resposta) values (atividade, pessoa, 'vou') on conflict do nothing;
    end if;
  end if;
  delete from lista_espera where activity_id = atividade and user_id = pessoa;
  insert into notifications (user_id, activity_id, type, text) values (pessoa, atividade, 'aviso',
    case when aceitar then 'Seu pedido foi aceito: você está no grupo de "' || a.title || '"! 🎉'
    else 'Desta vez seu pedido para entrar em "' || a.title || '" não foi aceito. Veja outros rolês no Início.' end);
end $$;
revoke all on function public.pedido_responder(uuid, uuid, boolean) from public, anon;
grant execute on function public.pedido_responder(uuid, uuid, boolean) to authenticated;
revoke all on function public.privado_confere() from public, anon, authenticated;

-- Voltou a ser aberto: quem tinha pedido entra, até o limite de vagas
create or replace function public.privado_mudou() returns trigger
language plpgsql security definer set search_path to 'public' as $$
begin if old.privado and not new.privado then perform espera_promove(new.id); end if; return null; end $$;
revoke all on function public.privado_mudou() from public, anon, authenticated;
drop trigger if exists activities_privado on public.activities;
create trigger activities_privado after update of privado on public.activities for each row execute function privado_mudou();

-- Quem organiza não precisa do aviso "quer ir" de quem ele mesmo aceitou
create or replace function public.notify_interest() returns trigger
language plpgsql security definer set search_path to 'public' as $$
declare t text; c uuid; n text;
begin
  select title, creator_id into t, c from activities where id = new.activity_id;
  select name into n from profiles where id = new.user_id;
  if c is not null and c <> new.user_id and auth.uid() is distinct from c and not exists (
    select 1 from blocks b where (b.blocker_id = c and b.blocked_id = new.user_id) or (b.blocker_id = new.user_id and b.blocked_id = c)
  ) then
    insert into notifications (user_id, activity_id, type, text)
    values (c, new.activity_id, 'interesse', coalesce(nullif(n, ''), 'Alguém') || ' quer ir em "' || t || '"');
  end if;
  return new;
end $$;
