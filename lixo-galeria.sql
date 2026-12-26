-- Prazo do Lixo zero: 7 dias depois do rolê. Rolês criados até 25/12/2026 aceitam foto até 01/01/2027.
create or replace function public.lixo_enviar(atividade uuid, foto text) returns void
language plpgsql security definer set search_path to 'public' as $$
declare eu uuid := auth.uid(); a record; fim date;
begin
  if eu is null then raise exception 'Entre na sua conta.'; end if;
  if not exists (select 1 from interests where activity_id = atividade and user_id = eu) then
    raise exception 'Só quem está no grupo pode enviar.'; end if;
  select * into a from activities where id = atividade;
  if a.status = 'cancelado' then raise exception 'Esta atividade foi cancelada.'; end if;
  if a.event_date is null or lixo_hoje() < a.event_date then
    raise exception 'O envio abre no dia da atividade.'; end if;
  fim := a.event_date + 7;
  if a.created_at < '2026-12-26 00:00-03' then fim := greatest(fim, date '2027-01-01'); end if;
  if lixo_hoje() > fim then raise exception 'O prazo de envio já terminou.'; end if;
  if foto is null or foto not like atividade::text || '/' || eu::text || '/%' then
    raise exception 'Foto inválida.'; end if;
  insert into lixo_coletas (activity_id, user_id, path) values (atividade, eu, foto)
  on conflict (activity_id, user_id) do update set path = excluded.path, created_at = now();
end $$;
