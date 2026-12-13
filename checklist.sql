-- BORA JUNTO: checklist personalizado do "O que levar".
-- Itens do organizador (todo o grupo vê), itens pessoais, "sempre levar" e marcações salvas na conta.

create table if not exists checklist_itens (
  id uuid primary key default gen_random_uuid(),
  activity_id uuid not null references activities(id) on delete cascade,
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  texto text not null check (char_length(btrim(texto)) between 1 and 80),
  do_grupo boolean not null default false,
  created_at timestamptz not null default now()
);
create index if not exists checklist_itens_ativ on checklist_itens(activity_id);
alter table checklist_itens enable row level security;
drop policy if exists "ver itens" on checklist_itens;
create policy "ver itens" on checklist_itens for select using ((do_grupo and is_member(activity_id)) or user_id = auth.uid());
drop policy if exists "criar itens" on checklist_itens;
create policy "criar itens" on checklist_itens for insert with check (
  user_id = auth.uid() and is_member(activity_id)
  and (not do_grupo or exists (select 1 from activities a where a.id = activity_id and a.creator_id = auth.uid())));
drop policy if exists "apagar itens" on checklist_itens;
create policy "apagar itens" on checklist_itens for delete using (user_id = auth.uid());

create table if not exists checklist_marcas (
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  activity_id uuid not null references activities(id) on delete cascade,
  chave text not null check (char_length(chave) <= 120),
  primary key (user_id, activity_id, chave)
);
alter table checklist_marcas enable row level security;
drop policy if exists "minhas marcas" on checklist_marcas;
create policy "minhas marcas" on checklist_marcas for all using (user_id = auth.uid()) with check (user_id = auth.uid());

create table if not exists checklist_sempre (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  texto text not null check (char_length(btrim(texto)) between 1 and 80),
  created_at timestamptz not null default now()
);
create unique index if not exists checklist_sempre_unico on checklist_sempre(user_id, lower(btrim(texto)));
alter table checklist_sempre enable row level security;
drop policy if exists "meus sempre" on checklist_sempre;
create policy "meus sempre" on checklist_sempre for all using (user_id = auth.uid()) with check (user_id = auth.uid());

-- Resumo para o lembrete da véspera (quantos itens faltam)
create table if not exists checklist_status (
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  activity_id uuid not null references activities(id) on delete cascade,
  total int not null check (total between 0 and 500),
  feitos int not null check (feitos between 0 and 500),
  atualizado timestamptz not null default now(),
  primary key (user_id, activity_id)
);
alter table checklist_status enable row level security;
drop policy if exists "meu status" on checklist_status;
create policy "meu status" on checklist_status for all using (user_id = auth.uid()) with check (user_id = auth.uid());

-- Lembrete da véspera agora fala dos itens que faltam
create or replace function public.lembrete_vespera()
returns void language plpgsql security definer set search_path to 'public' as $function$
begin
  insert into notifications (user_id, activity_id, type, text)
    select i.user_id, a.id, 'aviso',
      'Amanhã tem "' || a.title || '"! ' ||
      case when s.total is not null and s.total > s.feitos
        then 'Faltam ' || (s.total - s.feitos) || case when s.total - s.feitos = 1 then ' item' else ' itens' end || ' no seu checklist do que levar.'
        when s.total is not null and s.total > 0 then 'Seu checklist está completo. Confira o ponto de encontro e a previsão do tempo.'
        else 'Confira o ponto de encontro, a previsão do tempo e o checklist do que levar.' end
    from activities a join interests i on i.activity_id = a.id
    left join checklist_status s on s.user_id = i.user_id and s.activity_id = a.id
    where a.event_date = (now() at time zone 'America/Sao_Paulo')::date + 1
      and coalesce(a.status, '') <> 'cancelado';
end $function$;
