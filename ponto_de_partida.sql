-- BORA JUNTO: ponto de partida das atividades (mapa geral do Início).
-- Já aplicado no Supabase em 12/12/2026. Guardado aqui como registro.
alter table activities add column if not exists lat double precision;
alter table activities add column if not exists lng double precision;
alter table activities drop constraint if exists ponto_valido;
alter table activities add constraint ponto_valido check (
  (lat is null and lng is null) or (lat between -90 and 90 and lng between -180 and 180));
