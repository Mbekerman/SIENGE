-- Descrição dos anexos do título e anexos adicionais (Moises, 8/12/2026: "Pode ter a opção no título também. Nenhum é
-- obrigatório, são opcionais. No título tem que ter a opção de inclusão de anexos adicionais").
--
-- Não há regra nova no banco: a coluna erp.anexos.descricao existe desde 20261208000200, e quem subiu o anexo solto já
-- muda a descrição dele (api.descrever_anexo, política perfil_altera); o lançamento liga os anexos à nota como antes
-- (erp._ligar_anexos). O anexo adicional é um anexo como os outros, só que guardado sem leitura (leitor, ?ler=0).
-- Aqui só o rastro do título passa a mostrar a descrição e se o arquivo foi lido.
-- Nenhuma função nova, nenhum privilégio novo. Portabilidade: SQL e plpgsql padrão.

create function pg_temp.trocar(p_fn regprocedure, p_de text, p_para text) returns void language plpgsql as $$
declare v_def text := pg_get_functiondef(p_fn); v_novo text; v_dono text; v_esq text; v_dar boolean;
begin
  v_novo := replace(v_def, p_de, p_para);
  if v_novo = v_def then raise exception '%: ponto de troca não achado (a versão no banco não é a esperada); nada foi mudado', p_fn; end if;
  select pg_get_userbyid(p.proowner), n.nspname into v_dono, v_esq
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace where p.oid = p_fn;
  if v_dono = current_user then execute v_novo; return; end if;
  v_dar := not has_schema_privilege(v_dono, v_esq, 'create');
  if v_dar then execute format('grant create on schema %I to %I', v_esq, v_dono); end if;
  execute format('set local role %I', v_dono);
  execute v_novo;
  reset role;
  if v_dar then execute format('revoke create on schema %I from %I', v_esq, v_dono); end if;
end $$;

-- o rastro do título: cada anexo com a descrição e se foi lido (o adicional não é lido)
select pg_temp.trocar('api.titulo_rastro(uuid)'::regprocedure,
  $r$'tamanho', a.tamanho, 'enviado_por', (select n.nome from nome n where n.id = a.criado_por),$r$,
  $r$'tamanho', a.tamanho, 'descricao', a.descricao, 'lido', a.leitura is not null, 'enviado_por', (select n.nome from nome n where n.id = a.criado_por),$r$);
