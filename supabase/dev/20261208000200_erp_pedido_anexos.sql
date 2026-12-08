-- bkm_dev, 8/dez/2026: anexos no pedido de compra, com descrição (migration 20261208000200).
-- Colar inteiro no SQL Editor. Se algo falhar, dá erro e nada fica. O corpo é o da migration (cada função trocada confere
-- antes que o trecho esperado está lá). Não precisa de papel nenhum.
begin;

-- Anexos no pedido de compra, cada um com uma descrição (Moises, 8/12/2026: "Quero incluir a possibilidade de subir
-- anexo e poder colocar uma descrição para cada anexo").
--
-- Usa o mesmo anexo da nota (erp.anexos: o arquivo fica no bucket do serviço de leitura, com o nome igual ao id da
-- linha, e o serviço só entrega a quem lê a linha aqui). O que muda:
-- 1. erp.anexos ganha a descrição (opcional, até 500 letras) e a ligação ao pedido (compromisso_id, compromisso_em).
--    Um anexo é da nota ou do pedido, nunca dos dois, e a ligação é uma vez só. O anexo do pedido não conta como o
--    arquivo da nota: a dispensa do título continua pedindo o anexo na nota (t_pedido_dispensa olha documento_id).
-- 2. Quem vê: o anexo do pedido segue o pedido (erp.vejo_compromisso, que já esconde o PJ de quem não é designado).
--    Solto (antes de ligar), só quem subiu e o master, como antes.
-- 3. Ligar: api.anexar_pedido(pedido, [{id, descricao}]) liga anexos soltos que a própria pessoa subiu, num pedido ativo
--    em que ela lança. Pode ser a qualquer hora com o pedido ativo, também depois de aprovado: anexo não volta o pedido
--    à aprovação (não muda valor, fornecedor nem rateio).
-- 4. Mudar e tirar: a descrição se corrige e o anexo se tira enquanto o pedido está ativo e ninguém votou nele ainda
--    (nenhum voto, nenhuma versão aprovada), por quem lança no pedido. Depois do primeiro voto, o anexo e a descrição
--    ficam como estão (o aprovador decidiu vendo aqueles arquivos), e dá para acrescentar outros. O arquivo nunca muda.
-- 5. api.descrever_anexo(id, texto): a descrição do anexo solto (quem subiu) ou do pedido (regra do item 4).
-- 6. api.pedido traz os anexos (nome, tipo, tamanho, descrição, quem subiu e quando) e "posso_tirar_anexo".
-- Sem auditoria em erp.auditoria, como no anexo da nota (a linha guarda quem subiu e quando ligou; o PJ não vai ao
-- administrador). Nenhuma função nova roda por baixo do RLS. Portabilidade: SQL e plpgsql padrão.

-- ---------------------------------------------------------------------------------------------
-- 0. Ferramenta da migration: troca um trecho de uma função existente, como o dono dela (no bkm_dev o postgres não é
--    superusuário). Falha se o trecho não está lá (outra versão no banco), e nada fica.
-- ---------------------------------------------------------------------------------------------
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

-- ---------------------------------------------------------------------------------------------
-- 1. As colunas
-- ---------------------------------------------------------------------------------------------
alter table erp.anexos
  add column descricao      text check (descricao is null or length(descricao) between 1 and 500),
  add column compromisso_id uuid references erp.compromissos,
  add column compromisso_em timestamptz,
  add constraint anexos_pedido_ligado check ((compromisso_id is null) = (compromisso_em is null)),
  add constraint anexos_nota_ou_pedido check (documento_id is null or compromisso_id is null);
create index on erp.anexos (compromisso_id) where compromisso_id is not null;

-- O pedido aceita mudar ou tirar anexo? Ativo, sem voto e sem versão aprovada. Lê pelo RLS de quem chama (quem lança no
-- pedido vê os votos e as aprovações dele; quem não vê o pedido não chega aqui pelas políticas, que pedem
-- lanco_compromisso antes).
create function erp.pedido_sem_voto(p_id uuid) returns boolean language sql stable set search_path = pg_catalog, pg_temp as $$
  select exists (select 1 from erp.compromissos c where c.id = p_id and c.tipo = 'pedido' and c.situacao = 'ativo')
     and not exists (select 1 from erp.pedido_votos v where v.compromisso_id = p_id)
     and not exists (select 1 from erp.pedido_aprovados a where a.compromisso_id = p_id) $$;

-- ---------------------------------------------------------------------------------------------
-- 2. O gatilho: o arquivo não muda; a nota e o pedido se ligam uma vez só; no anexo do pedido só a descrição muda
-- ---------------------------------------------------------------------------------------------
select pg_temp.trocar('erp.tg_anexo()'::regprocedure,
  $o$    if new.documento_id is not null then raise exception 'O anexo se liga à nota no lançamento'; end if;
    new.ligado_em := null;$o$,
  $n$    if new.documento_id is not null then raise exception 'O anexo se liga à nota no lançamento'; end if;
    if new.compromisso_id is not null then raise exception 'O anexo se liga ao pedido depois de subir'; end if;
    new.ligado_em := null;
    new.compromisso_em := null;
    new.descricao := nullif(btrim(new.descricao), '');$n$);
select pg_temp.trocar('erp.tg_anexo()'::regprocedure,
  $o$  if old.documento_id is not null then raise exception 'Anexo já ligado à nota não muda'; end if;$o$,
  $n$  if old.documento_id is not null then raise exception 'Anexo já ligado à nota não muda'; end if;
  new.descricao := nullif(btrim(new.descricao), '');
  if old.compromisso_id is not null then
    if new.compromisso_id is distinct from old.compromisso_id or new.documento_id is not null
       or new.leitura is distinct from old.leitura or new.compromisso_em is distinct from old.compromisso_em then
      raise exception 'Anexo do pedido não muda: só a descrição';
    end if;
    return new;
  end if;
  if new.compromisso_id is not null then
    if new.documento_id is not null then raise exception 'O anexo é da nota ou do pedido, não dos dois'; end if;
    if not exists (select 1 from erp.compromissos c where c.id = new.compromisso_id and c.tipo = 'pedido' and c.situacao = 'ativo') then
      raise exception 'Pedido não encontrado ou encerrado';
    end if;
    new.compromisso_em := clock_timestamp();
  else
    new.compromisso_em := null;
  end if;$n$);

-- ---------------------------------------------------------------------------------------------
-- 3. Quem vê, muda e apaga
-- ---------------------------------------------------------------------------------------------
drop policy perfil_le on erp.anexos;
drop policy perfil_inclui on erp.anexos;
drop policy perfil_altera on erp.anexos;
drop policy perfil_apaga on erp.anexos;
create policy perfil_le on erp.anexos for select to authenticated
  using (erp.membro() and (case when documento_id is not null then erp.vejo_documento(documento_id)
                                when compromisso_id is not null then erp.vejo_compromisso(compromisso_id)
                                else criado_por = erp.eu() or erp.sou_master() end));
create policy perfil_inclui on erp.anexos for insert to authenticated
  with check (erp.escrevo() and documento_id is null and compromisso_id is null and criado_por = erp.eu());
-- solto: quem subiu muda a leitura e a descrição e liga o anexo a uma nota que ele mesmo lançou (e em que lança) ou a
-- um pedido em que lança. Do pedido: a descrição, por quem lança no pedido, enquanto ninguém votou (o gatilho só deixa
-- a descrição mudar). Uma política só (o teste do catálogo pede os nomes de sempre).
create policy perfil_altera on erp.anexos for update to authenticated
  using (erp.escrevo() and documento_id is null
         and ((compromisso_id is null and criado_por = erp.eu())
              or (compromisso_id is not null and erp.lanco_compromisso(compromisso_id) and erp.pedido_sem_voto(compromisso_id))))
  with check (erp.escrevo()
              and ((documento_id is null and compromisso_id is null and criado_por = erp.eu())
                   or (compromisso_id is null and criado_por = erp.eu() and erp.lanco_documento(documento_id)
                       and exists (select 1 from erp.documentos_fiscais d where d.id = documento_id and d.criado_por = erp.eu()))
                   or (documento_id is null and compromisso_id is not null and erp.lanco_compromisso(compromisso_id)
                       and (criado_por = erp.eu() or erp.pedido_sem_voto(compromisso_id)))));
create policy perfil_apaga on erp.anexos for delete to authenticated
  using (erp.escrevo() and documento_id is null
         and ((compromisso_id is null and criado_por = erp.eu())
              or (compromisso_id is not null and erp.lanco_compromisso(compromisso_id) and erp.pedido_sem_voto(compromisso_id))));

-- ---------------------------------------------------------------------------------------------
-- 4. O que já existia passa a ignorar o anexo do pedido
-- ---------------------------------------------------------------------------------------------
-- os soltos para retomar um lançamento (e a senha do PDF) não incluem os do pedido
select pg_temp.trocar('api.meus_anexos_soltos()'::regprocedure,
  'where a.documento_id is null and a.criado_por = erp.eu()',
  'where a.documento_id is null and a.compromisso_id is null and a.criado_por = erp.eu()');
-- o lançamento do título não liga anexo de pedido à nota
select pg_temp.trocar('erp._ligar_anexos(uuid, jsonb)'::regprocedure,
  'where id = any(v_ids) and documento_id is null and criado_por = erp.eu()',
  'where id = any(v_ids) and documento_id is null and compromisso_id is null and criado_por = erp.eu()');
-- o anexo que a pessoa vê, com a descrição e o pedido
select pg_temp.trocar('api.anexo(uuid)'::regprocedure,
  $o$'documento_id', a.documento_id,$o$,
  $n$'documento_id', a.documento_id, 'compromisso_id', a.compromisso_id, 'descricao', a.descricao,$n$);

-- ---------------------------------------------------------------------------------------------
-- 5. Ligar ao pedido e descrever
-- ---------------------------------------------------------------------------------------------
-- p_anexos: [{id, descricao?}], os anexos soltos que a pessoa subiu
create function api.anexar_pedido(p_pedido uuid, p_anexos jsonb) returns void
language plpgsql volatile security invoker set search_path = pg_catalog, pg_temp as $$
declare x jsonb; v_n int; v_id uuid;
begin
  perform erp.exigir_editor();
  if jsonb_typeof(p_anexos) is distinct from 'array' or jsonb_array_length(p_anexos) = 0 then raise exception 'Nenhum anexo'; end if;
  if jsonb_array_length(p_anexos) > 50 then raise exception 'No máximo 50 anexos por vez'; end if;
  if not erp.lanco_compromisso(p_pedido)
     or not exists (select 1 from erp.compromissos c where c.id = p_pedido and c.tipo = 'pedido' and c.situacao = 'ativo') then
    raise exception 'Pedido não encontrado, encerrado ou sem permissão para alterar';
  end if;
  for x in select * from jsonb_array_elements(p_anexos) loop
    begin v_id := (x->>'id')::uuid; exception when others then raise exception 'Anexo inválido'; end;
    if x ? 'descricao' and jsonb_typeof(x->'descricao') not in ('string', 'null') then raise exception 'Descrição inválida'; end if;
    update erp.anexos a set compromisso_id = p_pedido, descricao = case when x ? 'descricao' then x->>'descricao' else a.descricao end
     where a.id = v_id and a.documento_id is null and a.compromisso_id is null and a.criado_por = erp.eu();
    get diagnostics v_n = row_count;
    if v_n = 0 then raise exception 'Anexo não encontrado ou já ligado'; end if;
  end loop;
end $$;

create function api.descrever_anexo(p_id uuid, p_descricao text) returns void
language plpgsql volatile security invoker set search_path = pg_catalog, pg_temp as $$
declare v_n int;
begin
  perform erp.exigir_editor();
  update erp.anexos set descricao = p_descricao where id = p_id and documento_id is null;
  get diagnostics v_n = row_count;
  if v_n = 0 then raise exception 'Anexo não encontrado, ou o pedido já tem voto: a descrição não muda mais'; end if;
end $$;

-- Tirar o anexo do pedido (enquanto ninguém votou; o arquivo do bucket fica, sem linha que o entregue)
create function api.tirar_anexo_pedido(p_id uuid) returns void
language plpgsql volatile security invoker set search_path = pg_catalog, pg_temp as $$
declare v_n int;
begin
  perform erp.exigir_editor();
  delete from erp.anexos where id = p_id and compromisso_id is not null;
  get diagnostics v_n = row_count;
  if v_n = 0 then raise exception 'Anexo não encontrado, ou o pedido já tem voto: o anexo fica'; end if;
end $$;

-- ---------------------------------------------------------------------------------------------
-- 6. O detalhe do pedido traz os anexos
-- ---------------------------------------------------------------------------------------------
select pg_temp.trocar('api.pedido(uuid)'::regprocedure,
  $o$'meu', c.criado_por = erp.eu(),$o$,
  $n$'meu', c.criado_por = erp.eu(),
    'anexos', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'nome', a.nome, 'tipo_mime', a.tipo_mime, 'tamanho', a.tamanho,
                          'descricao', a.descricao, 'enviado_por', (select u.nome from erp.usuarios u where u.id = a.criado_por),
                          'enviado_em', a.criado_em) order by a.compromisso_em, a.id)
                         from erp.anexos a where a.compromisso_id = c.id), '[]'::jsonb),
    'posso_tirar_anexo', erp.escrevo() and erp.lanco_compromisso(c.id) and erp.pedido_sem_voto(c.id),$n$);

-- ---------------------------------------------------------------------------------------------
-- 7. Quem executa
-- ---------------------------------------------------------------------------------------------
revoke execute on function erp.pedido_sem_voto(uuid) from public;
grant execute on function erp.pedido_sem_voto(uuid) to authenticated, erp_sistema, erp_conferencia, erp_situacao, erp_reclassificacao, erp_acesso;
do $$
declare f regprocedure;
begin
  foreach f in array array['api.anexar_pedido(uuid, jsonb)', 'api.descrever_anexo(uuid, text)', 'api.tirar_anexo_pedido(uuid)']::regprocedure[] loop
    execute format('revoke execute on function %s from public', f);
    if exists (select 1 from pg_roles where rolname = 'anon') then execute format('revoke execute on function %s from anon', f); end if;
    if exists (select 1 from pg_roles where rolname = 'service_role') then execute format('revoke execute on function %s from service_role', f); end if;
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $$;

commit;
