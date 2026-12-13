-- BORA JUNTO: "Como foi" no Início (fotos dos rolês que já aconteceram).
-- FASE DE TESTE: libera para TODOS os usuários logados as fotos dos rolês dos últimos 90 dias,
-- menos as que o dono marcou como "só no grupo". Para voltar ao normal (só as mais curtidas
-- aparecem para quem não participou), rode o bloco "DESFAZER" no fim deste arquivo.

create or replace function public.album_como_foi()
returns table(foto_id uuid, activity_id uuid, path text, titulo text, cidade text, categoria text, event_date date, curtidas bigint, criado timestamptz)
language sql stable security definer set search_path = public as $$
  select f.id, f.activity_id, f.path, a.title, a.city, a.category, a.event_date,
         (select count(*) from album_curtidas k where k.foto_id = f.id), f.created_at
  from album_fotos f join activities a on a.id = f.activity_id
  where auth.uid() is not null and not f.so_grupo and a.date_mode = 'definida'
    and a.event_date <= (now() at time zone 'America/Sao_Paulo')::date
    and a.event_date >= (now() at time zone 'America/Sao_Paulo')::date - 90
    and coalesce(a.status, '') <> 'cancelado'
    and not exists (select 1 from blocks b
                    where (b.blocker_id = auth.uid() and b.blocked_id = f.user_id)
                       or (b.blocker_id = f.user_id and b.blocked_id = auth.uid()))
  order by a.event_date desc, f.created_at
  limit 200;
$$;
revoke all on function public.album_como_foi() from public, anon;
grant execute on function public.album_como_foi() to authenticated;

-- Quem não está no grupo pode abrir o arquivo da foto se ela estiver em "Como foi"
create or replace function public.album_eh_destaque(nome text)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from album_destaques() d where d.path = nome)
      or exists (select 1 from album_como_foi() c where c.path = nome);
$$;

-- DESFAZER (quando acabar a fase de teste):
-- create or replace function public.album_eh_destaque(nome text)
-- returns boolean language sql stable security definer set search_path = public as $$
--   select exists (select 1 from album_destaques() d where d.path = nome);
-- $$;
-- drop function if exists public.album_como_foi();
