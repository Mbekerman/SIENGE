// Admin › Poderes de configuração (Moises, 28/11/2026: "Quero que o Master possa atribuir poder a um usuário pra ele criar
// centros, núcleos, divisões, naturezas e etc. Tb poder de aprovação pra isso e pra ligar centro a núcleo"; 30/11: "quero
// poder liberar pessoas pra criar sem aprovação também"). Só o master. No alto, quantas aprovações cada tipo precisa; embaixo,
// as pessoas, e a gaveta de cada uma com as marcas por tipo: pedir (espera aprovação), fazer direto (vale na hora; o master
// é avisado) e aprovar. Cada marca grava na hora. As regras estão no banco (migration 20261130000100_erp_poderes_config):
// o administrador não aprova, quem pede não aprova o próprio pedido, sem aprovadores bastantes o pedido vai ao master.
import { useEffect, useState } from 'react';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { Alerta, COR, Cab, Carregando, Chip, Colunas, Gaveta, Grupo, Secao, Vazio, type Linha } from '../components/Comum';
import { acha, usePagina } from '../lib/navegar';
import { mensagemErro, rpc } from '../lib/supabase';
import type { Marcas, Poderes as P, TipoPoder } from '../lib/tipos';

const CHAVE = ['poderes'];
const PAPEL: Record<string, string> = { diretor: 'Diretor', gestor: 'Gestor', analista: 'Analista', leitura: 'Leitura' };
const MARCAS: { k: keyof Marcas; r: string; d: string }[] = [
  { k: 'pedir', r: 'Pedir', d: 'Cria, renomeia, desativa e reativa por pedido, que espera aprovação' },
  { k: 'direto', r: 'Fazer direto', d: 'Faz na hora, sem aprovação; fica registrado e você é avisado' },
  { k: 'aprovar', r: 'Aprovar', d: 'Aprova os pedidos dos outros (não os próprios, nem os que lhe dão acesso)' },
];
const COLS = [36, 64];
const ROT = [{ t: 'Pessoa' }, { t: 'Poderes' }];

/** O resumo das marcas de uma pessoa: "Centros: pedir, aprovar · Divisões: direto". */
function resumo(p: P, pe: P['pessoas'][number]): string {
  const r = p.tipos.flatMap(t => {
    const m = pe.poderes[t.tipo];
    if (!m) return [];
    const q = MARCAS.filter(x => m[x.k]).map(x => x.r.toLowerCase());
    return q.length ? [`${t.rotulo}: ${q.join(', ')}`] : [];
  });
  return r.length ? r.join(' · ') : 'Nenhum';
}

export function Poderes() {
  const pg = usePagina('/poderes');
  const q = useQuery({ queryKey: CHAVE, queryFn: () => rpc<P>('poderes') });
  const p = q.data;
  const linha = (pe: P['pessoas'][number]): Linha => ({
    id: pe.id,
    titulo: <>{pe.nome}{pe.administrador && <> <Chip t="TI" c="ci" /></>}</>,
    cels: [{ c: <span className="sec">{resumo(p!, pe)}</span> }],
    valor: PAPEL[pe.papel] ?? pe.papel,
    sub: <span>{resumo(p!, pe)}</span>,
  });
  const todas = p ? p.pessoas.filter(pe => acha(pg.busca, pe.nome)) : [];
  const sel = p && pg.id ? p.pessoas.find(x => x.id === pg.id) : undefined;
  return (
    <>
      <div className="f-pag">
        <Cab t="Poderes de configuração" abas={false}>{pg.busca && <button className="btn t" onClick={pg.limpar}>Limpar busca</button>}</Cab>
        {q.isLoading ? <Carregando /> : q.error ? <Vazio t={mensagemErro(q.error)} /> : !p ? <Vazio t="Sem acesso." />
          : <>
              <Minimos p={p} />
              {!todas.length ? <Vazio t="Nada encontrado." limpar={pg.limpar} /> : <>
                <Colunas cols={COLS} rot={ROT} />
                <Grupo nome="Com poder" cor={COR.azul} linhas={todas.filter(pe => pe.ativo && Object.keys(pe.poderes).length).map(linha)} sel={pg.id} abrir={pg.abrir} cols={COLS} />
                <Grupo nome="Sem poder" cor={COR.cinza} linhas={todas.filter(pe => pe.ativo && !Object.keys(pe.poderes).length).map(linha)} sel={pg.id} abrir={pg.abrir} cols={COLS} />
                <Grupo nome="Inativos" cor={COR.cinza} linhas={todas.filter(pe => !pe.ativo).map(linha)} sel={pg.id} abrir={pg.abrir} cols={COLS} fechado />
              </>}
            </>}
      </div>
      {p && pg.id && (sel ? <Pessoa key={sel.id} p={p} pe={sel} fechar={pg.fechar} />
        : <Gaveta titulo="Pessoa" fechar={pg.fechar}><Vazio t="Não encontrada." /></Gaveta>)}
    </>
  );
}

/** O mínimo de aprovações de cada tipo, editado no lugar. */
function Minimos({ p }: { p: P }) {
  return (
    <section className="f-g ab">
      <div className="f-gh pod-h"><b>Aprovações por tipo</b><span className="sec peq">Sem aprovadores bastantes (fora quem pede e quem ganha acesso), o pedido vai a você.</span></div>
      <div className="pod-min">
        {p.tipos.map(t => <Minimo key={t.tipo} t={t} />)}
      </div>
    </section>
  );
}

function Minimo({ t }: { t: P['tipos'][number] }) {
  const qc = useQueryClient();
  const [v, setV] = useState(String(t.minimo));
  useEffect(() => setV(String(t.minimo)), [t.minimo]);
  const salvar = useMutation({
    mutationFn: (n: number) => rpc('salvar_minimo_poder', { p_tipo: t.tipo, p_minimo: n }),
    onSuccess: () => qc.invalidateQueries({ queryKey: CHAVE }),
    onError: () => setV(String(t.minimo)),
  });
  const gravar = () => { const n = Number(v); if (Number.isInteger(n) && n !== t.minimo) salvar.mutate(n); else setV(String(t.minimo)); };
  return (
    <label className="pod-mi">
      <span><b>{t.rotulo}</b>{!t.em_uso && <> <Chip t="Com a tela dele" c="ci" /></>}</span>
      <span className="pod-mi-v">
        <input className={`lt-in num ${salvar.error ? 'err' : ''}`} inputMode="numeric" value={v} maxLength={2} aria-label={`Mínimo de aprovações: ${t.rotulo}`}
          onChange={e => { setV(e.target.value.replace(/\D/g, '')); salvar.reset(); }} onBlur={gravar}
          onKeyDown={e => { if (e.key === 'Enter') { e.preventDefault(); gravar(); } if (e.key === 'Escape') setV(String(t.minimo)); }} />
        <span className="sec peq">{t.minimo === 1 ? 'aprovação' : 'aprovações'}</span>
      </span>
      <span className={`peq ${t.aprovadores < t.minimo ? 'at-t' : 'sec'}`}>
        {salvar.error ? mensagemErro(salvar.error)
          : t.aprovadores === 0 ? 'Ninguém aprova: os pedidos vão a você'
          : `${t.aprovadores} ${t.aprovadores === 1 ? 'pessoa aprova' : 'pessoas aprovam'}${t.aprovadores < t.minimo ? ': menos que o mínimo, os pedidos vão a você' : ''}`}
      </span>
    </label>
  );
}

/** A gaveta da pessoa: as marcas de cada tipo, que gravam ao clicar. */
function Pessoa({ p, pe, fechar }: { p: P; pe: P['pessoas'][number]; fechar: () => void }) {
  const qc = useQueryClient();
  const salvar = useMutation({
    mutationFn: (x: { tipo: TipoPoder; m: Marcas }) => rpc('salvar_poder', { p_pessoa: pe.id, p_tipo: x.tipo, p_pedir: x.m.pedir, p_direto: x.m.direto, p_aprovar: x.m.aprovar }),
    onSettled: () => qc.invalidateQueries({ queryKey: CHAVE }),
  });
  const marcar = (tipo: TipoPoder, k: keyof Marcas, on: boolean) => {
    const m: Marcas = { pedir: false, direto: false, aprovar: false, ...pe.poderes[tipo], [k]: on };
    salvar.mutate({ tipo, m });
  };
  return (
    <Gaveta titulo={pe.nome} sub={!pe.ativo ? <Chip t="Inativo" c="ci" /> : pe.administrador ? <Chip t="TI" c="ci" /> : undefined} fechar={fechar}>
      {salvar.error && <Alerta c="cr" t={mensagemErro(salvar.error)} />}
      {pe.administrador && <p className="sec peq">O administrador (o TI) não aprova nada no ERP: pode pedir e fazer direto, não aprovar.</p>}
      <table className="pod-t">
        <thead><tr><th>Tipo</th>{MARCAS.map(x => <th key={x.k} title={x.d}>{x.r}</th>)}</tr></thead>
        <tbody>
          {p.tipos.map(t => {
            const m = pe.poderes[t.tipo];
            return (
              <tr key={t.tipo}>
                <td>{t.rotulo}{!t.em_uso && <div className="sec peq">vale com a tela dele</div>}</td>
                {MARCAS.map(x => {
                  const bloq = x.k === 'aprovar' && pe.administrador && !m?.aprovar;
                  return (
                    <td key={x.k}>
                      <input type="checkbox" checked={!!m?.[x.k]} disabled={salvar.isPending || bloq}
                        aria-label={`${x.r}: ${t.rotulo}`} title={bloq ? 'O administrador não aprova' : x.d}
                        onChange={e => marcar(t.tipo, x.k, e.target.checked)} />
                    </td>
                  );
                })}
              </tr>
            );
          })}
        </tbody>
      </table>
      <Secao t="O que cada marca faz">
        {MARCAS.map(x => <div key={x.k} className="dd-li"><div><b>{x.r}</b><div className="sec peq">{x.d}</div></div></div>)}
      </Secao>
      <p className="sec peq">Toda mudança aqui fica registrada e chega a você como aviso crítico.</p>
    </Gaveta>
  );
}
