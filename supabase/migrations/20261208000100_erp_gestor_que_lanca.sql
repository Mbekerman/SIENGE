-- O gestor que lança dispensa a própria vaga (Moises, 8/12/2026: "Qualquer um que o gestor lançar").
-- Quando quem lançou o título, a previsão ou o pedido de compra é gestor do centro (vaga AREA), a fase do gestor do
-- centro sai da alçada daquele centro: o lançamento dele já vale como o olhar do gestor. As outras fases continuam
-- (AF, AD, diretor da área...), e quem lançou continua sem aprovar nada. Vale em qualquer centro.
-- Só sai uma vaga AREA (a dele) e só quando sobra uma fase que ele não aprova sozinho: a alçada que só tem a vaga do gestor continua com ela e, sem outro gestor, vai ao
-- master (nada é aprovado sem aprovador, Moises, 18/11/2026). Também vale quando o centro tem outro gestor: o
-- lançamento de um gestor não espera o outro.
-- A alçada guarda quem foi dispensado (gestor_lancou), para a tela e a auditoria.

-- Tira UMA vaga AREA (a do autor): numa faixa com duas vagas de gestor, a segunda continua (S-158)
create function erp._sem_uma_area(p_fases text[]) returns text[]
language sql immutable set search_path = erp, pg_catalog, pg_temp as $$
  select case when array_position(p_fases, 'AREA') is null then p_fases
              else p_fases[1:array_position(p_fases, 'AREA') - 1] || p_fases[array_position(p_fases, 'AREA') + 1:] end $$;

-- A regra, num lugar só: a vaga AREA sai quando quem lançou ocupa a vaga no centro e sobra uma fase que ele não aprova
-- sozinho. A fase AD que o próprio autor ocupa com a marca de aprovar o próprio não conta (S-159): sem isso, o gestor
-- que é AD com aprova_proprio lançaria e aprovaria sozinho numa faixa {AREA, AD}.
create function erp._gestor_dispensado(p_fases text[], p_centro uuid, p_autor uuid) returns boolean
language sql stable set search_path = erp, pg_catalog, pg_temp as $$
  select p_centro is not null and p_autor is not null and 'AREA' = any(coalesce(p_fases, '{}'))
     and erp._ocupa_vaga('AREA', p_centro, p_autor)
     and exists (select 1 from unnest(erp._sem_uma_area(p_fases)) v
                  where not (v = 'AD' and exists (select 1 from erp.listas_financeiro l
                                                   where l.lista = 'AD' and l.user_id = p_autor and l.aprova_proprio))) $$;

-- As vagas sem gente olham a alçada já sem a vaga dispensada (senão o título iria ao master pela vaga que sai)
create or replace function erp._vagas_sem_gente(p_fases text[], p_centro uuid, p_autor uuid) returns text[] language plpgsql stable as $$
declare r record; v_usados uuid[] := '{}'; v_quem uuid; v_falta text[] := '{}';
begin
  if erp._gestor_dispensado(p_fases, p_centro, p_autor) then p_fases := erp._sem_uma_area(p_fases); end if;
  for r in select i, p_fases[i] as vaga,
                  (select count(*) from erp.usuarios u where erp._ocupa_vaga(p_fases[i], p_centro, u.id)) as n
             from generate_subscripts(p_fases, 1) i order by 3, 1 loop
    select u.id into v_quem from erp.usuarios u
     where erp._ocupa_vaga(r.vaga, p_centro, u.id) and u.id <> all (v_usados)
       and (u.id is distinct from p_autor
            or (r.vaga = 'AD' and exists (select 1 from erp.listas_financeiro l where l.lista = 'AD' and l.user_id = u.id and l.aprova_proprio)))
     order by u.id limit 1;
    if v_quem is null then v_falta := v_falta || r.vaga; else v_usados := v_usados || v_quem; end if;
  end loop;
  return v_falta;
end $$;

alter table erp.titulo_alcadas add column gestor_lancou uuid references erp.usuarios;
alter table erp.previsao_alcadas add column gestor_lancou uuid references erp.usuarios;
alter table erp.pedido_alcadas add column gestor_lancou uuid references erp.usuarios;

-- Na gravação da alçada (título, previsão e pedido), por qualquer caminho: faixas, rito da conta, pedido dispensado.
-- Quem lançou vem do próprio registro; a marca gestor_lancou só o gatilho põe.
create function erp.tg_alcada_gestor_lancou() returns trigger language plpgsql
set search_path = erp, pg_catalog, pg_temp as $$
declare v_autor uuid;
begin
  new.gestor_lancou := null;
  -- um IF por tabela: cada ramo só cita a coluna da própria tabela
  if tg_table_name = 'titulo_alcadas' then
    select t.criado_por into v_autor from erp.titulos t where t.id = new.titulo_id;
  elsif tg_table_name = 'previsao_alcadas' then
    select p.criada_por into v_autor from erp.previsoes p where p.id = new.previsao_id;
  elsif tg_table_name = 'pedido_alcadas' then
    select c.criado_por into v_autor from erp.compromissos c where c.id = new.compromisso_id;
  end if;
  if erp._gestor_dispensado(new.fases, new.centro_custo_id, v_autor) then
    new.fases := erp._sem_uma_area(new.fases);
    new.gestor_lancou := v_autor;
    new.vagas_sem_gente := erp._vagas_sem_gente(new.fases, new.centro_custo_id, v_autor);
    new.falta_aprovadores := cardinality(new.vagas_sem_gente) > 0;
  end if;
  return new;
end $$;
create trigger t_gestor_lancou before insert on erp.titulo_alcadas for each row execute function erp.tg_alcada_gestor_lancou();
create trigger t_gestor_lancou before insert on erp.previsao_alcadas for each row execute function erp.tg_alcada_gestor_lancou();
create trigger t_gestor_lancou before insert on erp.pedido_alcadas for each row execute function erp.tg_alcada_gestor_lancou();

-- Permissões: como as outras funções internas do erp, só os papéis do banco (ninguém de fora chama)
do $$
declare f regprocedure;
begin
  foreach f in array array['erp._gestor_dispensado(text[], uuid, uuid)'::regprocedure, 'erp._sem_uma_area(text[])'::regprocedure, 'erp.tg_alcada_gestor_lancou()'::regprocedure,
                           'erp._vagas_sem_gente(text[], uuid, uuid)'::regprocedure] loop
    execute format('revoke execute on function %s from public', f);
    if exists (select 1 from pg_roles where rolname = 'anon') then execute format('revoke execute on function %s from anon', f); end if;
    if exists (select 1 from pg_roles where rolname = 'authenticated') then execute format('revoke execute on function %s from authenticated', f); end if;
    if exists (select 1 from pg_roles where rolname = 'service_role') then execute format('revoke execute on function %s from service_role', f); end if;
  end loop;
end $$;
grant execute on function erp._gestor_dispensado(text[], uuid, uuid), erp._sem_uma_area(text[]), erp.tg_alcada_gestor_lancou(), erp._vagas_sem_gente(text[], uuid, uuid)
  to erp_sistema, erp_conferencia, erp_situacao, erp_reclassificacao, erp_acesso, erp_config;
