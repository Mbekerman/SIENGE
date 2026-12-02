// Cadastros › Empresas: as empresas do grupo com o apelido, o nome pelo qual o sistema as chama (Moises, 23/11/2026).
// O apelido se edita no lugar, sem Editar nem Salvar (BKM Terrenos, ficha/edicao.tsx): grava ao sair do campo ou no
// Enter, Esc volta o que estava. A regra (quem muda, tamanho, repetido) está no banco, migration _erp_empresa_apelido.
import { useEffect, useState } from 'react';
import { useNavigate, useSearchParams } from 'react-router-dom';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { COR, Cab, Carregando, Chip, Colunas, Gaveta, Grupo, Ic, Kv, Secao, Vazio, type Linha } from '../components/Comum';
import { Popup } from '../components/Rastro';
import { Campo } from './Lancar';
import { certificadosLigado, enviarCertificado, type Certificados } from '../lib/certificados';
import { data, dataHora, documento } from '../lib/format';
import { acha, usePagina } from '../lib/navegar';
import { mensagemErro, rpc } from '../lib/supabase';
import type { Empresa } from '../lib/tipos';

const TIPO: Record<Empresa['tipo'], string> = { holding: 'Holding', incorporadora: 'Incorporadora', construtora: 'Construtora', spe: 'SPE', outra: 'Outra' };
const COLS = [34, 40, 14, 12];
const ROT = [{ t: 'Apelido' }, { t: 'Razão social', x: true }, { t: 'CNPJ' }, { t: 'Tipo' }];
const nome = (e: Empresa) => e.apelido ?? e.razao_social;

export function Empresas() {
  const pg = usePagina('/empresas');
  const q = useQuery({ queryKey: ['empresas'], queryFn: () => rpc<Empresa[]>('empresas') });
  const posso = useQuery({ queryKey: ['posso_criar_empresa'], queryFn: () => rpc<boolean>('posso_criar_empresa') });
  // Nova empresa no endereço (?novo=1), como a Nova previsão
  const [sp, setSp] = useSearchParams();
  const novo = sp.get('novo') === '1';
  const nav = useNavigate();
  const abrirNovo = (v: boolean) => { const n = new URLSearchParams(sp); if (v) n.set('novo', '1'); else n.delete('novo'); setSp(n); };
  const todas = (q.data ?? []).filter(e => acha(pg.busca, e.apelido, e.razao_social, e.documento));
  const linha = (e: Empresa): Linha => ({
    id: e.id,
    titulo: e.apelido ?? <span className="sec" title="Sem apelido: vale a razão social">{e.razao_social}</span>,
    cels: [{ c: e.razao_social, x: true }, { c: documento(e.documento) }, { c: TIPO[e.tipo] }],
    valor: TIPO[e.tipo],
    sub: <span>{e.razao_social}</span>,
  });
  const sel = pg.id ? (q.data ?? []).find(e => e.id === pg.id) : undefined;
  return (
    <>
      <div className="f-pag">
        <Cab t="Empresas" abas={false}>
          {pg.busca && <button className="btn t" onClick={pg.limpar}>Limpar busca</button>}
          {posso.data && <button className="btn p" onClick={() => abrirNovo(true)}><Ic n="add" s={18} />Nova empresa</button>}
        </Cab>
        {q.isLoading ? <Carregando /> : q.error ? <Vazio t={mensagemErro(q.error)} />
          : !todas.length ? <Vazio t={pg.busca ? 'Nada encontrado.' : 'Nenhuma empresa cadastrada.'} limpar={pg.busca ? pg.limpar : undefined} />
          : <>
              <Colunas cols={COLS} rot={ROT} />
              <Grupo nome="Ativas" cor={COR.azul} linhas={todas.filter(e => e.ativa).map(linha)} sel={pg.id} abrir={pg.abrir} cols={COLS} />
              <Grupo nome="Inativas" cor={COR.cinza} linhas={todas.filter(e => !e.ativa).map(linha)} sel={pg.id} abrir={pg.abrir} cols={COLS} fechado />
            </>}
      </div>
      {pg.id && (
        sel ? (
          <Gaveta titulo={nome(sel)} sub={sel.ativa ? <Chip t="Ativa" c="ok" /> : <Chip t="Inativa" c="ci" />} fechar={pg.fechar}>
            <Apelido e={sel} />
            <Kv l={[
              ['Razão social', sel.razao_social],
              ['CNPJ', documento(sel.documento)],
              ['Tipo', TIPO[sel.tipo]],
            ]} />
            <p className="sec peq">A razão social continua nos documentos, no envio ao Sienge e na conferência de quem recebe.</p>
            <Certificado e={sel} />
          </Gaveta>
        ) : (
          <Gaveta titulo="Empresa" fechar={pg.fechar}>{q.isLoading ? <Carregando /> : <Vazio t="Não encontrada ou sem acesso." />}</Gaveta>
        )
      )}
      {novo && <NovaEmpresa fechar={() => abrirNovo(false)} criada={id => { const n = new URLSearchParams(sp); n.delete('novo'); const q2 = n.toString(); nav(`/empresas/${id}${q2 ? `?${q2}` : ''}`); }} />}
    </>
  );
}

/** Campo do apelido, editado no lugar; quem não pode mudar só lê. */
function Apelido({ e }: { e: Empresa }) {
  const qc = useQueryClient();
  const [v, setV] = useState(e.apelido ?? '');
  useEffect(() => setV(e.apelido ?? ''), [e.id, e.apelido]);
  const salvar = useMutation({
    mutationFn: (a: string) => rpc<string | null>('salvar_apelido_empresa', { p_empresa: e.id, p_apelido: a }),
    onSuccess: a => { setV(a ?? ''); for (const k of ['empresas', 'titulos', 'previsoes', 'contratos', 'aprovacoes', 'lancamento_opcoes']) qc.invalidateQueries({ queryKey: [k] }); },
  });
  if (!e.posso_apelido) return <Kv l={[['Apelido', e.apelido ?? <span className="sec">Sem apelido</span>]]} />;
  const gravar = () => { if (v.trim() !== (e.apelido ?? '')) salvar.mutate(v); };
  return (
    <label className="em-ap">
      <span className="em-rot">Apelido</span>
      <input className={`lt-in ${salvar.error ? 'err' : ''}`} value={v} maxLength={40} placeholder={e.razao_social}
        onChange={x => { setV(x.target.value); salvar.reset(); }} onBlur={gravar}
        onKeyDown={x => { if (x.key === 'Enter') { x.preventDefault(); gravar(); } if (x.key === 'Escape') { x.stopPropagation(); setV(e.apelido ?? ''); salvar.reset(); } }} />
      <span className={salvar.error ? 'lt-erro' : 'sec peq'}>
        {salvar.error ? mensagemErro(salvar.error) : salvar.isPending ? 'Gravando…' : 'Nome pelo qual o sistema chama a empresa. Vazio, vale a razão social.'}
      </span>
    </label>
  );
}

const DIA = 86_400_000;

/** Certificado A1 da empresa (Moises, 1/12/2026): o que está guardado, se a busca de notas já o usa, e o envio ou a
 *  troca pelo master, AF e AD. O arquivo e a senha vão direto ao serviço dos certificados e não ficam em lugar nenhum. */
function Certificado({ e }: { e: Empresa }) {
  const qc = useQueryClient();
  const q = useQuery({ queryKey: ['certificados'], queryFn: () => rpc<Certificados>('certificados') });
  const [aberto, setAberto] = useState(false);
  const [arq, setArq] = useState<File | null>(null);
  const [senha, setSenha] = useState('');
  const enviar = useMutation({
    mutationFn: () => enviarCertificado(e.id, arq as File, senha),
    onSuccess: () => { setAberto(false); setArq(null); qc.invalidateQueries({ queryKey: ['certificados'] }); },
    onSettled: () => setSenha(''),
  });
  const { reset } = enviar;
  useEffect(() => { setAberto(false); setArq(null); setSenha(''); reset(); }, [e.id, reset]);
  if (q.isLoading) return <Secao t="Certificado A1"><Carregando /></Secao>;
  if (q.error) return <Secao t="Certificado A1"><p className="sec peq">{mensagemErro(q.error)}</p></Secao>;
  const c = q.data?.empresas.find(x => x.empresa_id === e.id);
  // certificado subido pelo Cloud Shell (antes da tela) não tem envio registrado: vale o que a busca viu
  const semEnvio = Boolean(c && !c.enviado_em);
  const validade = c?.valido_ate ?? c?.visto_valido_ate ?? null;
  const dias = validade ? Math.floor((new Date(validade).getTime() - Date.now()) / DIA) : null;
  const situacao = !c || dias === null ? <Chip t="Sem certificado" c="ci" />
    : dias !== null && dias < 0 ? <Chip t="Vencido" c="cr" />
    : dias !== null && dias <= 30 ? <Chip t={`Vence em ${dias} ${dias === 1 ? 'dia' : 'dias'}`} c="at" />
    : <Chip t="Válido" c="ok" />;
  const uso = !c ? null
    : c.em_uso || (semEnvio && c.visto_em) ? `Sim, visto em ${dataHora(c.visto_em)}`
    : c.visto_em ? 'Ainda não: a busca de notas usa o anterior até a próxima rodada'
    : 'Ainda não: entra na próxima rodada da busca de notas (de hora em hora)';
  const pode = Boolean(q.data?.posso_subir) && e.ativa;
  return (
    <Secao t="Certificado A1">
      <Kv l={[
        ['Situação', situacao],
        ['Titular', c?.titular],
        ['Válido até', validade ? data(validade) : null],
        ['Enviado', c?.enviado_em ? `${dataHora(c.enviado_em)}${c.enviado_por ? ` por ${c.enviado_por}` : ''}` : semEnvio ? 'Antes da tela, pelo Cloud Shell' : null],
        ['Em uso na busca de notas', uso],
      ]} />
      {!c && <p className="sec peq">Sem o certificado, o sistema não busca as notas desta empresa na Receita e na Sefaz.</p>}
      {pode && !certificadosLigado && <p className="sec peq">O envio de certificados não está ligado neste ambiente.</p>}
      {pode && certificadosLigado && !aberto && (
        <button className="btn t sm" style={{ alignSelf: 'flex-start' }} onClick={() => { setAberto(true); enviar.reset(); }}>
          {c ? 'Trocar certificado' : 'Enviar certificado'}
        </button>
      )}
      {enviar.isSuccess && !aberto && <p className="sec peq">Certificado guardado. O master foi avisado.</p>}
      {pode && certificadosLigado && aberto && (
        <form className="em-ap" autoComplete="off" onSubmit={x => { x.preventDefault(); if (arq && senha) enviar.mutate(); }}>
          <label className="em-ap">
            <span className="em-rot">Arquivo do certificado (.pfx ou .p12)</span>
            <input type="file" accept=".pfx,.p12,application/x-pkcs12" onChange={x => { setArq(x.target.files?.[0] ?? null); enviar.reset(); }} />
          </label>
          <label className="em-ap">
            <span className="em-rot">Senha do certificado</span>
            <input type="password" className={`lt-in ${enviar.error ? 'err' : ''}`} value={senha} maxLength={200} autoComplete="new-password"
              onChange={x => { setSenha(x.target.value); enviar.reset(); }} />
          </label>
          <span className={enviar.error ? 'lt-erro' : 'sec peq'}>
            {enviar.error ? mensagemErro(enviar.error) : enviar.isPending ? 'Conferindo e guardando…'
              : 'O sistema confere o CNPJ e a validade. O arquivo e a senha não ficam guardados no sistema, só no cofre do Google.'}
          </span>
          <div style={{ display: 'flex', gap: 8 }}>
            <button type="button" className="btn t" onClick={() => { setAberto(false); setArq(null); setSenha(''); enviar.reset(); }}>Cancelar</button>
            <button type="submit" className="btn p" disabled={!arq || !senha || enviar.isPending}>{enviar.isPending ? 'Enviando…' : 'Enviar'}</button>
          </div>
        </form>
      )}
    </Secao>
  );
}

const TIPOS = Object.entries(TIPO) as [Empresa['tipo'], string][];

/** Nova empresa (Moises, 1/12/2026; criam o master, AF e AD): CNPJ, razão social, nome fantasia, tipo e apelido. As
 *  regras (quem cria, dígito do CNPJ, CNPJ repetido, apelido) são do banco (api.criar_empresa), e a mensagem dele
 *  aparece no pé. Criada, a gaveta da empresa abre, para mandar o certificado A1. */
function NovaEmpresa({ fechar, criada }: { fechar: () => void; criada: (id: string) => void }) {
  const qc = useQueryClient();
  const [cnpj, setCnpj] = useState('');
  const [razao, setRazao] = useState('');
  const [fantasia, setFantasia] = useState('');
  const [tipo, setTipo] = useState<Empresa['tipo'] | ''>('spe');
  const [apelido, setApelido] = useState('');
  const [tentou, setTentou] = useState(false);
  const limpo = cnpj.toUpperCase().replace(/[^0-9A-Z]/g, '');
  const falta = [!limpo && 'o CNPJ', !razao.trim() && 'a razão social', !tipo && 'o tipo'].filter(Boolean) as string[];
  const enviar = useMutation({
    mutationFn: async () => {
      const id = await rpc<string | null>('criar_empresa', { p_cnpj: limpo, p_razao_social: razao, p_nome_fantasia: fantasia || null, p_tipo: tipo, p_apelido: apelido || null });
      // nulo = CNPJ que não pode virar empresa do grupo (o banco registra a tentativa)
      if (!id) throw new Error('Este CNPJ não pode ser usado para uma empresa do grupo. Fale com o master.');
      return id;
    },
    onSuccess: id => { for (const k of ['empresas', 'lancamento_opcoes', 'certificados']) qc.invalidateQueries({ queryKey: [k] }); criada(id); },
  });
  const criar = () => { setTentou(true); if (!falta.length) enviar.mutate(); };
  return (
    <Popup titulo="Nova empresa" fechar={fechar} pe={<>
      {enviar.error ? <span className="lt-erro"><Ic n="warn" s={18} />{mensagemErro(enviar.error)}</span>
        : tentou && falta.length ? <span className="lt-erro"><Ic n="warn" s={18} />Falta {falta.join(', ')}.</span> : <span className="esp" />}
      <button className="btn t" onClick={fechar}>Cancelar</button>
      <button className="btn p" onClick={criar} disabled={enviar.isPending}>{enviar.isPending ? 'Criando…' : 'Criar empresa'}</button>
    </>}>
      <p className="sec lt-intro">A empresa nasce ativa e o master é avisado. Depois de criada, a gaveta dela abre para você mandar o certificado A1.</p>
      <section className="lt-sec"><div className="kv lt-kv">
        <Campo r="CNPJ">
          <input className={`lt-in num ${tentou && !limpo ? 'err' : ''}`} value={limpo.length === 14 ? documento(limpo) : cnpj} maxLength={18}
            placeholder="00.000.000/0000-00" onChange={e => { setCnpj(e.target.value); enviar.reset(); }} autoFocus />
        </Campo>
        <Campo r="Razão social">
          <input className={`lt-in ${tentou && !razao.trim() ? 'err' : ''}`} value={razao} maxLength={200} onChange={e => { setRazao(e.target.value); enviar.reset(); }} />
        </Campo>
        <Campo r="Nome fantasia" msg="Opcional.">
          <input className="lt-in" value={fantasia} maxLength={200} onChange={e => setFantasia(e.target.value)} />
        </Campo>
        <Campo r="Tipo">
          <select className={`lt-in ${tentou && !tipo ? 'err' : ''}`} value={tipo} onChange={e => setTipo(e.target.value as Empresa['tipo'])}>
            {TIPOS.map(([k, r]) => <option key={k} value={k}>{r}</option>)}
          </select>
        </Campo>
        <Campo r="Apelido" msg="Opcional. Nome pelo qual o sistema chama a empresa; vazio, vale a razão social.">
          <input className="lt-in" value={apelido} maxLength={40} placeholder="Ex.: SPE 09" onChange={e => { setApelido(e.target.value); enviar.reset(); }} />
        </Campo>
      </div></section>
    </Popup>
  );
}
