-- Só para o Supabase (bkm_dev e, quando for, a produção): as telas do ERP se atualizam sozinhas, sem F5
-- (pedido do Moises, 8/12/2026: "essa atualização não pode ser real time, sem necessidade de atualização?").
-- Não é migration: o Realtime é do Supabase, como o da página das PRV (supabase/dev/pagina_prv_realtime.sql).
-- Sem este arquivo, nada quebra: a tela relê ao voltar para a aba e a cada 60 s no Para aprovar.
--
-- 1. Gatilhos (por comando, não por linha) nas tabelas de aprovação e de acesso mandam pelo Broadcast do Realtime
--    o aviso "mudou" no canal privado erp-mudou, só com o assunto: {"o": "aprovar"} ou {"o": "acesso"}.
--    O aviso NÃO leva id, valor, nome nem tabela: a tela relê pelas funções de sempre, que passam pela RLS
--    (quem não vê um título, uma previsão ou o PJ continua sem ver). Falha do Realtime nunca derruba a gravação.
--    Gravação desfeita (rollback) não avisa: a mensagem do Realtime é uma linha da mesma transação.
-- 2. Política em realtime.messages: só quem é membro do ERP (erp.membro()) ouve o canal erp-mudou. Nenhuma política
--    de insert para o canal: o navegador não manda nada nele.
-- Pode colar de novo: refaz tudo.

set client_min_messages = warning;

create or replace function erp.tg_ao_vivo_mudou() returns trigger
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
begin
  begin
    perform realtime.send(jsonb_build_object('o', tg_argv[0]), 'mudou', 'erp-mudou', true);
  exception when others then
    null;   -- a tela continua relendo ao voltar à aba e a cada 60 s
  end;
  return null;
end $$;
revoke execute on function erp.tg_ao_vivo_mudou() from public;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'anon') then
    execute 'revoke execute on function erp.tg_ao_vivo_mudou() from anon, authenticated, service_role';
  end if;
end $$;

do $$
declare t text;
begin
  -- o que muda o "Para aprovar" (e as listas de títulos, previsões, pedidos e contas)
  foreach t in array array['titulos', 'titulo_alcadas', 'titulo_aprovacoes', 'titulo_revisoes',
                           'previsoes', 'previsao_alcadas', 'previsao_aprovacoes',
                           'compromissos', 'compromisso_aprovacoes', 'pedido_alcadas', 'pedido_votos'] loop
    execute format('drop trigger if exists t_ao_vivo on erp.%I', t);
    execute format('create trigger t_ao_vivo after insert or update or delete on erp.%I
                      for each statement execute function erp.tg_ao_vivo_mudou(%L)', t, 'aprovar');
  end loop;
  -- o que muda o acesso de alguém (quem é, o que lança e vê, o que aprova)
  foreach t in array array['usuarios', 'atribuicoes', 'perfil_centros', 'perfis_modelo', 'centro_aprovadores',
                           'centro_diretores', 'listas_financeiro', 'designados_pj'] loop
    execute format('drop trigger if exists t_ao_vivo on erp.%I', t);
    execute format('create trigger t_ao_vivo after insert or update or delete on erp.%I
                      for each statement execute function erp.tg_ao_vivo_mudou(%L)', t, 'acesso');
  end loop;
end $$;

drop policy if exists erp_mudou_ouvir on realtime.messages;
create policy erp_mudou_ouvir on realtime.messages for select to authenticated
  using (realtime.topic() = 'erp-mudou' and extension = 'broadcast' and erp.membro());

-- Conferência (deve mostrar 19 gatilhos e a política)
select (select count(*) from pg_trigger where tgname = 't_ao_vivo') as gatilhos,
       (select polname from pg_policy where polname = 'erp_mudou_ouvir' and polrelid = 'realtime.messages'::regclass) as politica;
