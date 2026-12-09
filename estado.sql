-- BORA JUNTO: estado (UF) das atividades. Rodar UMA vez em Supabase > SQL Editor > Run.
-- As atividades que já existem ficam como RS.
alter table activities add column if not exists estado text not null default 'RS'
  check (estado in ('AC','AL','AP','AM','BA','CE','DF','ES','GO','MA','MT','MS','MG','PA','PB','PR','PE','PI','RJ','RN','RS','RO','RR','SC','SP','SE','TO'));
notify pgrst, 'reload schema';
