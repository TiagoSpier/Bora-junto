-- BORA JUNTO: vagas liberadas, lista de espera e histórico de presença.
-- Rodar DEPOIS do presenca.sql, em Supabase > SQL Editor > Run. Pode rodar de novo sem problema.
--   1. Vaga liberada: quem respondeu "Não vou", ou não respondeu até a véspera às 20h, deixa de ocupar vaga.
--   2. Lista de espera: com a atividade lotada, a pessoa entra na fila. Abriu vaga, o primeiro entra no grupo
--      sozinho e recebe o aviso (no sininho e no celular).
--   3. Histórico: depois do evento, o organizador marca quem compareceu. O perfil mostra
--      "Compareceu a X de Y atividades confirmadas".

-- ---------- 1. Vagas ----------
create or replace function presenca_prazo(d date) returns timestamptz
language sql immutable as $$ select ((d - 1)::timestamp + time '20:00') at time zone 'America/Sao_Paulo' $$;

-- Quantas vagas estão ocupadas de fato (quem organiza sempre conta)
create or replace function vagas_ocupadas(a activities) returns integer
language sql stable security definer set search_path = public as $$
  select count(*)::int from interests i
  where i.activity_id = a.id
    and (i.user_id = a.creator_id or not (
      exists (select 1 from presencas p where p.activity_id = a.id and p.user_id = i.user_id and p.resposta = 'nao_vou')
      or (a.event_date is not null and now() > presenca_prazo(a.event_date)
          and not exists (select 1 from presencas p where p.activity_id = a.id and p.user_id = i.user_id))));
$$;
grant execute on function vagas_ocupadas(activities) to anon, authenticated;

-- Trava de lotação na entrada do grupo (substitui a anterior)
create or replace function check_vagas() returns trigger
language plpgsql security definer set search_path = public as $$
declare a activities;
begin
  select * into a from activities where id = new.activity_id;
  if a.max_people is not null and new.user_id <> a.creator_id and vagas_ocupadas(a) >= a.max_people then
    raise exception 'LOTADO';
  end if;
  return new;
end $$;
drop trigger if exists trg_vagas on interests;
create trigger trg_vagas before insert on interests for each row execute function check_vagas();

-- ---------- 2. Lista de espera ----------
create table if not exists lista_espera (
  activity_id uuid not null references activities(id) on delete cascade,
  user_id uuid not null references profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (activity_id, user_id)
);
alter table lista_espera enable row level security;
revoke insert, update, delete on lista_espera from anon, authenticated;
drop policy if exists espera_minha on lista_espera;
create policy espera_minha on lista_espera for select to authenticated using (user_id = auth.uid());

create or replace function espera_entrar(atividade uuid) returns integer -- devolve a posição na fila
language plpgsql security definer set search_path = public as $$
declare eu uuid := auth.uid(); a activities; g text;
begin
  select * into a from activities where id = atividade;
  if a.id is null or coalesce(a.status, '') = 'cancelado' then raise exception 'Esta atividade não está disponível.'; end if;
  if exists (select 1 from interests where activity_id = atividade and user_id = eu) then raise exception 'Você já está no grupo.'; end if;
  select genero into g from profiles where id = eu;
  if not genero_combina(a.publico, g) then raise exception 'Este grupo é para outro público.'; end if;
  if exists (select 1 from blocks b where (b.blocker_id = eu and b.blocked_id = a.creator_id) or (b.blocker_id = a.creator_id and b.blocked_id = eu)) then
    raise exception 'Não é possível entrar nesta lista.'; end if;
  insert into lista_espera (activity_id, user_id) values (atividade, eu) on conflict do nothing;
  perform espera_promove(atividade); -- se por acaso já houver vaga, entra na hora
  -- avisa quem organiza, para decidir se abre mais vagas
  if exists (select 1 from lista_espera where activity_id = atividade and user_id = eu) then
    insert into notifications (user_id, activity_id, type, text)
      select a.creator_id, atividade, 'aviso', coalesce((select name from profiles where id = eu), 'Alguém') || ' entrou na lista de espera de "' || a.title || '" (' ||
        (select count(*) from lista_espera where activity_id = atividade) || ' na fila). Quer abrir mais vagas? Veja no grupo.';
  end if;
  return (select count(*) from lista_espera l where l.activity_id = atividade
            and l.created_at <= (select created_at from lista_espera where activity_id = atividade and user_id = eu));
end $$;

create or replace function espera_sair(atividade uuid) returns void
language sql security definer set search_path = public as $$
  delete from lista_espera where activity_id = atividade and user_id = auth.uid();
$$;

-- Promove o primeiro da fila enquanto houver vaga
create or replace function espera_promove(atividade uuid) returns void
language plpgsql security definer set search_path = public as $$
declare a activities; prox record;
begin
  loop
    select * into a from activities where id = atividade;
    exit when a.id is null or coalesce(a.status, '') = 'cancelado' or a.max_people is null
      or (a.event_date is not null and (now() at time zone 'America/Sao_Paulo')::date > a.event_date)
      or vagas_ocupadas(a) >= a.max_people;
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

-- Quem organiza vê a fila em ordem e pode abrir mais vagas
create or replace function espera_lista(atividade uuid)
returns table (user_id uuid, nome text, created_at timestamptz)
language plpgsql stable security definer set search_path = public as $$
begin
  if not exists (select 1 from activities where id = atividade and creator_id = auth.uid()) then
    raise exception 'Só quem organiza vê a lista de espera.'; end if;
  return query select l.user_id, p.name, l.created_at from lista_espera l left join profiles p on p.id = l.user_id
    where l.activity_id = atividade order by l.created_at;
end $$;

create or replace function vagas_abrir(atividade uuid, qtd integer) returns integer -- devolve o novo limite
language plpgsql security definer set search_path = public as $$
declare a activities;
begin
  select * into a from activities where id = atividade;
  if a.creator_id is distinct from auth.uid() then raise exception 'Só quem organiza pode abrir vagas.'; end if;
  if a.max_people is null then raise exception 'Esta atividade não tem limite de vagas.'; end if;
  if qtd is null or qtd < 1 or qtd > 50 then raise exception 'Quantidade inválida.'; end if;
  update activities set max_people = least(max_people + qtd, 200) where id = atividade; -- a fila anda sozinha (gatilho)
  return (select max_people from activities where id = atividade);
end $$;

revoke all on function espera_lista(uuid), vagas_abrir(uuid, integer) from public, anon;
grant execute on function espera_lista(uuid), vagas_abrir(uuid, integer) to authenticated;
revoke all on function espera_entrar(uuid), espera_sair(uuid), espera_promove(uuid) from public, anon;
grant execute on function espera_entrar(uuid), espera_sair(uuid) to authenticated;
revoke all on function espera_promove(uuid) from authenticated;

-- Quando abre vaga: alguém saiu do grupo, respondeu "Não vou", o limite aumentou, ou passou o prazo (rotina às 20h05)
create or replace function espera_apos_saida() returns trigger
language plpgsql security definer set search_path = public as $$
begin perform espera_promove(old.activity_id); return null; end $$;
drop trigger if exists interests_espera on interests;
create trigger interests_espera after delete on interests for each row execute function espera_apos_saida();

create or replace function espera_apos_presenca() returns trigger
language plpgsql security definer set search_path = public as $$
begin if new.resposta = 'nao_vou' then perform espera_promove(new.activity_id); end if; return null; end $$;
drop trigger if exists presencas_espera on presencas;
create trigger presencas_espera after insert or update of resposta on presencas for each row execute function espera_apos_presenca();

create or replace function espera_apos_limite() returns trigger
language plpgsql security definer set search_path = public as $$
begin perform espera_promove(new.id); return null; end $$;
drop trigger if exists activities_espera on activities;
create trigger activities_espera after update of max_people on activities for each row execute function espera_apos_limite();

create or replace function espera_rotina() returns void
language plpgsql security definer set search_path = public as $$
declare r record;
begin for r in select distinct activity_id from lista_espera loop perform espera_promove(r.activity_id); end loop; end $$;
revoke all on function espera_rotina() from public, anon, authenticated;
select cron.unschedule('bora-junto-espera') where exists (select 1 from cron.job where jobname = 'bora-junto-espera');
select cron.schedule('bora-junto-espera', '5 23 * * *', 'select public.espera_rotina()'); -- 20h05 de Brasília

-- ---------- 3. Histórico de presença ----------
alter table presencas add column if not exists compareceu boolean;

create or replace function presenca_marcar(atividade uuid, pessoa uuid, veio boolean) returns void
language plpgsql security definer set search_path = public as $$
declare a activities;
begin
  select * into a from activities where id = atividade;
  if a.creator_id is distinct from auth.uid() then raise exception 'Só quem organiza pode marcar a presença.'; end if;
  if a.event_date is null or (now() at time zone 'America/Sao_Paulo')::date < a.event_date then raise exception 'Dá para marcar a partir do dia da atividade.'; end if;
  if (now() at time zone 'America/Sao_Paulo')::date > a.event_date + 7 then raise exception 'O prazo para marcar terminou (7 dias).'; end if;
  if pessoa = a.creator_id or not exists (select 1 from interests where activity_id = atividade and user_id = pessoa) then
    raise exception 'Esta pessoa não está no grupo.'; end if;
  insert into presencas (activity_id, user_id, resposta, compareceu)
    values (atividade, pessoa, case when veio then 'vou' else 'nao_vou' end, veio)
  on conflict (activity_id, user_id) do update set compareceu = excluded.compareceu;
end $$;
revoke all on function presenca_marcar(uuid, uuid, boolean) from public, anon;
grant execute on function presenca_marcar(uuid, uuid, boolean) to authenticated;

-- Resumo para o perfil: confirmou "Vou" e o organizador marcou se veio
create or replace function historico_presenca(pessoa uuid)
returns table (confirmadas integer, compareceu integer)
language sql stable security definer set search_path = public as $$
  select count(*) filter (where p.resposta = 'vou' or p.compareceu)::int,
         count(*) filter (where p.compareceu)::int
  from presencas p where p.user_id = pessoa and p.compareceu is not null;
$$;
revoke all on function historico_presenca(uuid) from public, anon;
grant execute on function historico_presenca(uuid) to authenticated;

-- Dia seguinte ao evento, 10h: lembra o organizador de marcar quem compareceu
create or replace function presenca_pos_evento() returns void
language plpgsql security definer set search_path = public as $$
begin
  insert into notifications (user_id, activity_id, type, text)
    select a.creator_id, a.id, 'aviso', 'Como foi "' || a.title || '"? Marque no grupo quem compareceu: isso ajuda a criar confiança entre o pessoal.'
    from activities a
    where a.event_date = (now() at time zone 'America/Sao_Paulo')::date - 1 and coalesce(a.status, '') not in ('cancelado', 'adiado')
      and exists (select 1 from interests i where i.activity_id = a.id and i.user_id <> a.creator_id);
end $$;
revoke all on function presenca_pos_evento() from public, anon, authenticated;
select cron.unschedule('bora-junto-pos-evento') where exists (select 1 from cron.job where jobname = 'bora-junto-pos-evento');
select cron.schedule('bora-junto-pos-evento', '0 13 * * *', 'select public.presenca_pos_evento()');

notify pgrst, 'reload schema';

-- ---------- 4. Organizador remove alguém do grupo ----------
-- Remover libera a vaga (a fila anda). "Não deixar entrar de novo" impede voltar ao grupo e à fila desta atividade.
create table if not exists grupo_removidos (
  activity_id uuid not null references activities(id) on delete cascade,
  user_id uuid not null references profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (activity_id, user_id)
);
alter table grupo_removidos enable row level security;
revoke all on grupo_removidos from anon, authenticated;

create or replace function grupo_remover(atividade uuid, pessoa uuid, motivo text, impedir boolean) returns void
language plpgsql security definer set search_path = public as $$
declare a activities;
begin
  select * into a from activities where id = atividade;
  if a.creator_id is distinct from auth.uid() then raise exception 'Só quem organiza pode remover alguém.'; end if;
  if pessoa = a.creator_id then raise exception 'Você não pode remover a si mesmo.'; end if;
  if not exists (select 1 from interests where activity_id = atividade and user_id = pessoa) then raise exception 'Esta pessoa não está no grupo.'; end if;
  if impedir then insert into grupo_removidos (activity_id, user_id) values (atividade, pessoa) on conflict do nothing; end if;
  delete from lista_espera where activity_id = atividade and user_id = pessoa;
  delete from presencas where activity_id = atividade and user_id = pessoa and compareceu is null;
  delete from interests where activity_id = atividade and user_id = pessoa; -- dispara a fila
  insert into notifications (user_id, activity_id, type, text)
    values (pessoa, null, 'aviso', 'O organizador removeu você do grupo "' || a.title || '"' ||
      coalesce('. Motivo: ' || nullif(trim(motivo), ''), '') || '.');
end $$;
revoke all on function grupo_remover(uuid, uuid, text, boolean) from public, anon;
grant execute on function grupo_remover(uuid, uuid, text, boolean) to authenticated;

-- Quem foi impedido não volta (nem pelo botão, nem pela fila)
create or replace function grupo_confere_removido() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from grupo_removidos where activity_id = new.activity_id and user_id = new.user_id) then
    raise exception 'REMOVIDO'; end if;
  return new;
end $$;
drop trigger if exists interests_removido on interests;
create trigger interests_removido before insert on interests for each row execute function grupo_confere_removido();
drop trigger if exists espera_removido on lista_espera;
create trigger espera_removido before insert on lista_espera for each row execute function grupo_confere_removido();

notify pgrst, 'reload schema';
