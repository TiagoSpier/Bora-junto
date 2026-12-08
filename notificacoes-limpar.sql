-- BORA JUNTO: permitir limpar as notificações do sininho
-- Rodar UMA vez em Supabase > SQL Editor > Run.
-- Regra: cada pessoa só consegue apagar as próprias notificações.

drop policy if exists "apagar minhas notificacoes" on notifications;
create policy "apagar minhas notificacoes" on notifications
  for delete to authenticated
  using (user_id = auth.uid());

grant delete on notifications to authenticated;

notify pgrst, 'reload schema';
