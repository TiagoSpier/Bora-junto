-- BORA JUNTO: avisa o grupo quando alguém posta foto ou vídeo no álbum.
-- Um aviso por pessoa a cada hora (10 fotos seguidas = 1 aviso). O push sai pelo gatilho de notifications.
create or replace function public.avisa_album() returns trigger
language plpgsql security definer set search_path = public as $$
declare nome text; titulo text;
begin
  if exists (select 1 from album_fotos f where f.activity_id = new.activity_id and f.user_id = new.user_id
             and f.id <> new.id and f.created_at > now() - interval '1 hour') then return new; end if;
  select split_part(coalesce(nullif(trim(p.name), ''), 'Alguém'), ' ', 1) into nome from profiles p where p.id = new.user_id;
  select a.title into titulo from activities a where a.id = new.activity_id;
  insert into notifications (user_id, activity_id, type, text)
    select i.user_id, new.activity_id, 'aviso', coalesce(nome, 'Alguém') || ' postou no álbum de "' || titulo || '". Toque para ver.'
    from (select user_id from interests where activity_id = new.activity_id
          union select creator_id from activities where id = new.activity_id) i
    where i.user_id <> new.user_id
      and not exists (select 1 from blocks b where (b.blocker_id = i.user_id and b.blocked_id = new.user_id)
                                                 or (b.blocker_id = new.user_id and b.blocked_id = i.user_id));
  return new;
exception when others then return new; -- aviso nunca pode impedir o envio da foto
end $$;
revoke all on function public.avisa_album() from public, anon, authenticated;
drop trigger if exists album_fotos_avisa on album_fotos;
create trigger album_fotos_avisa after insert on album_fotos for each row execute function public.avisa_album();
