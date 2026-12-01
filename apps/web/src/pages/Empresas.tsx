// Cadastros › Empresas: as empresas do grupo com o apelido, o nome pelo qual o sistema as chama (Moises, 23/11/2026).
// O apelido se edita no lugar, sem Editar nem Salvar (BKM Terrenos, ficha/edicao.tsx): grava ao sair do campo ou no
// Enter, Esc volta o que estava. A regra (quem muda, tamanho, repetido) está no banco, migration _erp_empresa_apelido.
import { useEffect, useState } from 'react';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { COR, Cab, Carregando, Chip, Colunas, Gaveta, Grupo, Kv, Secao, Vazio, type Linha } from '../components/Comum';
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
        <Cab t="Empresas" abas={false}>{pg.busca && <button className="btn t" onClick={pg.limpar}>Limpar busca</button>}</Cab>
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
