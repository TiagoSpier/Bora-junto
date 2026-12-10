-- BORA JUNTO: destaque de eventos próximos na tela Início.
-- Rodar UMA vez em Supabase > SQL Editor > Run.
-- O organizador escolhe, ao criar ou editar a atividade, se ela aparece em destaque
-- quando o evento estiver perto (até 14 dias antes) e pode enviar até 5 fotos,
-- que ficam passando no destaque. As fotos vão para o mesmo bucket das capas ("capas").

alter table activities add column if not exists destaque boolean not null default false;
alter table activities add column if not exists destaque_fotos text[] not null default '{}';

-- No máximo 5 fotos por destaque
alter table activities drop constraint if exists destaque_fotos_max;
alter table activities add constraint destaque_fotos_max check (coalesce(array_length(destaque_fotos, 1), 0) <= 5);
