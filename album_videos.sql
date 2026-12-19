-- BORA JUNTO: vídeos no álbum ("Como foi").
-- Cada pessoa continua com até 10 itens por rolê (fotos e vídeos juntos).
-- Vídeos: até 60 s (conferido no app) e até 50 MB; cada vídeo tem uma imagem de capa.

alter table album_fotos add column if not exists tipo text not null default 'foto';
alter table album_fotos drop constraint if exists album_fotos_tipo;
alter table album_fotos add constraint album_fotos_tipo check (tipo in ('foto', 'video'));
alter table album_fotos add column if not exists capa text;

update storage.buckets
   set file_size_limit = 52428800,
       allowed_mime_types = array['image/jpeg', 'video/mp4', 'video/quicktime', 'video/webm']
 where id = 'album';

-- "Como foi" passa a mandar o tipo e a capa
drop function if exists public.album_como_foi();
create function public.album_como_foi()
returns table(foto_id uuid, activity_id uuid, path text, titulo text, cidade text, categoria text, event_date date, curtidas bigint, criado timestamptz, tipo text, capa text)
language sql stable security definer set search_path = public as $$
  select f.id, f.activity_id, f.path, a.title, a.city, a.category, a.event_date,
         (select count(*) from album_curtidas k where k.foto_id = f.id), f.created_at, f.tipo, f.capa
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

-- Quem não está no grupo pode abrir o vídeo e a capa se estiverem em "Como foi"
create or replace function public.album_eh_destaque(nome text)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from album_destaques() d where d.path = nome)
      or exists (select 1 from album_como_foi() c where c.path = nome or c.capa = nome);
$$;
-- Também: album_destaques (Fotos da galera) passou a considerar só fotos (f.tipo = 'foto').
