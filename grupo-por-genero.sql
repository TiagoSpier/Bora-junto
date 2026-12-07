-- BORA JUNTO: grupos só para mulheres / só para homens (rodar UMA vez em Supabase > SQL Editor > Run)
-- Regras garantidas pelo banco (não dá para burlar pelo aplicativo):
--   1. Cada pessoa informa o gênero no perfil (mulher ou homem). Depois de salvo, só o suporte altera.
--   2. Quem cria a atividade escolhe quem pode participar: todos, só mulheres ou só homens.
--   3. Em grupo "só mulheres" só entra quem tem gênero "mulher" no perfil (e vice-versa).
--   4. O criador só pode restringir para o próprio gênero.
--   5. Não dá para mudar a restrição se já houver no grupo alguém que não se encaixa.
-- Pode rodar de novo sem problema.

alter table profiles add column if not exists genero text
  check (genero in ('mulher', 'homem'));
alter table activities add column if not exists publico text not null default 'todos'
  check (publico in ('todos', 'mulheres', 'homens'));

-- Combina o público do grupo com o gênero da pessoa
create or replace function genero_combina(publico text, genero text) returns boolean
language sql immutable as $$
  select coalesce(publico, 'todos') = 'todos'
      or (publico = 'mulheres' and genero = 'mulher')
      or (publico = 'homens'   and genero = 'homem');
$$;

-- 1. Gênero travado depois de salvo (pelo app). No SQL Editor você, como dono, ainda consegue corrigir.
create or replace function genero_travado() returns trigger
language plpgsql as $$
begin
  if old.genero is not null and new.genero is distinct from old.genero
     and current_user in ('authenticated', 'anon') then
    raise exception 'GENERO_TRAVADO';
  end if;
  return new;
end $$;
drop trigger if exists genero_travado on profiles;
create trigger genero_travado before update of genero on profiles
  for each row execute function genero_travado();

-- 2, 4 e 5. Ao criar ou editar a atividade
create or replace function publico_confere() returns trigger
language plpgsql security definer set search_path = public as $$
declare g text;
begin
  if coalesce(new.publico, 'todos') = 'todos' then return new; end if;
  if tg_op = 'UPDATE' and new.publico is not distinct from old.publico then return new; end if;
  select genero into g from profiles where id = new.creator_id;
  if g is null then raise exception 'GENERO_FALTA'; end if;
  if not genero_combina(new.publico, g) then raise exception 'PUBLICO_CRIADOR'; end if;
  if tg_op = 'UPDATE' and exists (
       select 1 from interests i left join profiles p on p.id = i.user_id
       where i.activity_id = new.id and not genero_combina(new.publico, p.genero)) then
    raise exception 'PUBLICO_MEMBROS';
  end if;
  return new;
end $$;
drop trigger if exists publico_confere on activities;
create trigger publico_confere before insert or update of publico on activities
  for each row execute function publico_confere();

-- 3. Ao entrar no grupo ("Bora junto")
create or replace function interesse_genero() returns trigger
language plpgsql security definer set search_path = public as $$
declare pub text; g text;
begin
  select publico into pub from activities where id = new.activity_id;
  if coalesce(pub, 'todos') = 'todos' then return new; end if;
  select genero into g from profiles where id = new.user_id;
  if g is null then raise exception 'GENERO_FALTA'; end if;
  if not genero_combina(pub, g) then
    raise exception '%', case pub when 'mulheres' then 'SO_MULHERES' else 'SO_HOMENS' end;
  end if;
  return new;
end $$;
drop trigger if exists interesse_genero on interests;
create trigger interesse_genero before insert or update on interests
  for each row execute function interesse_genero();

notify pgrst, 'reload schema';
