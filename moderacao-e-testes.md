# BORA JUNTO — Moderação e plano de testes

## 1. SQL para rodar UMA vez (Supabase > SQL Editor)
```sql
create or replace function delete_my_account() returns void
language sql security definer set search_path = public, auth as $$
  delete from auth.users where id = auth.uid();
$$;
revoke all on function delete_my_account() from public, anon;
grant execute on function delete_my_account() to authenticated;
notify pgrst, 'reload schema';
```
(Se a exclusão der erro de "foreign key", me mande a mensagem que eu ajusto.)

## 2. Rotina de denúncias (1x por dia, 5 minutos)
Cole no SQL Editor e clique Run:
```sql
select r.created_at, r.reason, r.target_type, r.target_id,
       p1.name as denunciante, p2.name as denunciado
from reports r
left join profiles p1 on p1.id = r.reporter_id
left join profiles p2 on p2.id = r.reported_user_id
order by r.created_at desc limit 50;
```
(Se aparecer erro de coluna inexistente, rode `select * from reports limit 5;` e me envie o resultado.)

Checklist diário:
1. Rodar a consulta e olhar as denúncias novas.
2. Ofensa, ameaça, golpe ou risco a pessoas: remova a atividade (Table Editor > activities > apagar linha) e, se for grave, o usuário (Authentication > Users > Delete).
3. Dúvida ou briga entre dois usuários: não apague, observe; aconselhe bloquear.
4. Responder em até 48h quem denunciou, por e-mail.
5. Anotar o que decidiu (planilha simples: data, caso, decisão).

## 3. Plano de teste com pessoas reais (5 a 10, Gramado/Canela)
Quem: amigos/família de 18+ com perfis variados (celular Android e iPhone).
Tarefas (peça que façam sozinhos, sem ajuda):
1. Abrir o link, criar conta e confirmar o e-mail.
2. Instalar na tela inicial.
3. Completar perfil (cidade, interesses).
4. Criar uma atividade com foto de capa (uma com data, outra "a combinar").
5. Pessoa B demonstra interesse na atividade da pessoa A e entra no grupo.
6. Conversar no chat, sugerir datas e votar.
7. Receber notificações no sininho.
8. Avaliar depois de passada a atividade.
9. Denunciar e bloquear um usuário de teste.
10. Excluir a conta de teste.

Perguntas depois (anote respostas): Onde travou? O que não entendeu? Usaria de verdade? O que faltou? Algum texto confuso?
Critério para lançar: todos completam 1 a 7 sem ajuda e nenhum erro grave aparece.
Duração sugerida: 1 semana. Corrija o que mais se repetir primeiro.

## 4. Conversa privada
Instalação: rode UMA vez o arquivo `conversa-privada.sql` no Supabase (SQL Editor > colar tudo > Run).
Regras: só entre pessoas do mesmo grupo, só depois do aceite, quem foi recusado não pede de novo, bloqueio encerra a conversa.

Denúncia de conversa privada: aparece na consulta de denúncias (seção 2) com `target_type = mensagem` e os detalhes começando com `[Conversa privada]`. O `target_id` é o código da conversa. Para ler as mensagens dessa conversa (somente quando houver denúncia):
```sql
select m.created_at, p.name as quem, m.content
from dm_messages m left join profiles p on p.id = m.user_id
where m.thread_id = 'COLE_AQUI_O_target_id'
order by m.created_at;
```
Para encerrar uma conversa abusiva: Table Editor > dm_threads > apagar a linha (as mensagens somem junto).

Teste com pessoas reais (acrescente ao plano da seção 3):
11. No grupo, tocar em um participante e ver o perfil.
12. Pessoa A chama a pessoa B para conversa privada; B aceita; as duas trocam mensagens.
13. Pessoa C recusa um pedido; conferir que quem pediu não consegue pedir de novo.
14. Bloquear alguém dentro da conversa e conferir que ela some.

## 5. Alerta de segurança
Instalação: já foi rodado o arquivo `alerta-seguranca.sql` (se precisar refazer: SQL Editor > colar tudo > Run).
Como funciona: no grupo, "Estou saindo" com horário de volta → "Voltei bem" ao voltar. A cada 5 minutos o banco confere atrasos e avisa a pessoa e o grupo no sininho. A posição só é enviada quando a pessoa toca no botão e é apagada após 7 dias. O contato de confiança fica só no celular.

Teste com pessoas reais (acrescente ao plano da seção 3):
15. Pessoa A toca em "Estou saindo" com volta daqui a 10 minutos e permite a localização.
16. Pessoa B abre o grupo e vê A "Em atividade" com a última posição.
17. Esperar passar o horário (até 5 min a mais): A e B recebem aviso no sininho.
18. A toca em "Voltei bem": B recebe aviso de que A voltou bem.
19. Com o celular em modo avião, tocar em "Enviar minha posição"; desligar o modo avião e conferir que ela é enviada.
20. Cadastrar um contato de confiança e tocar em "Avisar contato": o WhatsApp abre com a mensagem pronta.

Para ver alertas ativos (SQL Editor):
```sql
select s.status, p.name, a.title, s.return_at, s.last_pos_at
from safety_checkins s join profiles p on p.id = s.user_id join activities a on a.id = s.activity_id
where s.status <> 'voltou' order by s.return_at;
```

## Denúncia de foto do álbum
Aparece na consulta de denúncias (seção 2) com `target_type = mensagem` e os detalhes começando com `[Foto do álbum]`. O `target_id` é o código da foto. Para ver de qual atividade e de quem é:
```sql
select f.path, f.created_at, p.name as enviou, a.title as atividade
from album_fotos f left join profiles p on p.id = f.user_id left join activities a on a.id = f.activity_id
where f.id = 'COLE_AQUI_O_TARGET_ID';
```
Para ver a foto: Storage > album > abra a pasta pelo `path`. Se precisar remover: apague o arquivo no Storage e a linha em Table Editor > album_fotos.

## 6. Grupos só para mulheres / só para homens
Instalação: rode UMA vez o arquivo `grupo-por-genero.sql` no Supabase (SQL Editor > colar tudo > Run). Antes disso o app continua funcionando, só sem a opção valer.
Como funciona: ao criar a atividade, "Quem pode participar" = Todos, Só mulheres ou Só homens. O banco impede a entrada de quem não se encaixa (não dá para burlar pelo app). O gênero é informado pela própria pessoa no perfil (ou na hora de entrar num grupo restrito) e depois só você altera.
Corrigir o gênero de alguém (só com pedido da pessoa):
```sql
update profiles set genero = 'mulher' where id = 'COLE_AQUI_O_ID';   -- ou 'homem', ou null
```
Teste com pessoas reais (acrescente ao plano da seção 3):
20. Uma mulher cria uma atividade "Só mulheres".
21. Um homem vê a atividade com o botão "Grupo só para mulheres" travado.
22. Uma pessoa sem gênero no perfil toca em "Bora junto": o app pergunta o gênero; se for mulher, entra.
23. Tentar mudar o gênero no perfil: não deve deixar.
