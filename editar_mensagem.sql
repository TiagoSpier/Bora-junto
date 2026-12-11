-- BORA JUNTO: editar mensagem do chat do grupo.
-- Cada pessoa só consegue editar as PRÓPRIAS mensagens, em grupos de que participa.
-- A mensagem editada mostra "editada" ao lado da hora. Editar não dispara notificação.

alter table messages add column if not exists edited_at timestamptz;

create or replace function editar_mensagem(msg uuid, novo text)
returns void language plpgsql security definer set search_path = public as $$
declare v text := btrim(coalesce(novo, ''));
begin
  if v = '' then raise exception 'A mensagem não pode ficar vazia.'; end if;
  if length(v) > 1000 then raise exception 'A mensagem passou de 1000 caracteres.'; end if;
  update messages set content = v, edited_at = now()
   where id = msg and user_id = auth.uid() and is_member(activity_id);
  if not found then raise exception 'Você só pode editar as suas mensagens.'; end if;
end $$;

revoke all on function editar_mensagem(uuid, text) from public, anon;
grant execute on function editar_mensagem(uuid, text) to authenticated;
