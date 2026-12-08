-- BORA JUNTO: percurso das atividades (km, altimetria e traçado)
-- Rodar UMA vez em Supabase > SQL Editor > Run. Pode rodar de novo sem problema.
-- Todos os campos são opcionais. "rota" guarda o traçado simplificado: [[lat, lng, altitude], ...] (até 600 pontos).

alter table activities
  add column if not exists distancia_km numeric(5,1)
    check (distancia_km is null or (distancia_km > 0 and distancia_km <= 500)),
  add column if not exists subida_m integer
    check (subida_m is null or (subida_m >= 0 and subida_m <= 10000)),
  add column if not exists altitude_max integer
    check (altitude_max is null or (altitude_max between -100 and 9000)),
  add column if not exists duracao_h numeric(4,1)
    check (duracao_h is null or (duracao_h > 0 and duracao_h <= 240)),
  add column if not exists percurso_tipo text
    check (percurso_tipo is null or percurso_tipo in ('ida_volta', 'circular', 'so_ida')),
  add column if not exists rota jsonb
    check (rota is null or (jsonb_typeof(rota) = 'array' and jsonb_array_length(rota) <= 600));

notify pgrst, 'reload schema';
