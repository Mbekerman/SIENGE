// Anexos do pedido de compra, cada um com uma descrição (Moises, 8/12/2026; migration 20261208000200). O arquivo vai ao
// serviço de arquivos sem leitura (guardarArquivo, ?ler=0) e se liga ao pedido por api.anexar_pedido, com a descrição.
// Antes do primeiro voto no pedido, quem lança nele corrige a descrição e tira o anexo; depois, o anexo fica como
// está e dá para acrescentar outros (não volta o pedido à aprovação).
import { useRef, useState } from 'react';
import { useMutation, useQueryClient } from '@tanstack/react-query';
import { Ic } from '../components/Comum';
import { data } from '../lib/format';
import { baixarAnexo, guardarArquivo, leitorLigado, LIMITE, TIPOS_ACEITOS } from '../lib/leitor';
import { mensagemErro, rpc } from '../lib/supabase';
import type { AnexoPedido } from '../lib/tipos';

export const tamanho = (b: number) => b >= 1048576 ? `${(b / 1048576).toLocaleString('pt-BR', { maximumFractionDigits: 1 })} MB` : `${Math.max(1, Math.round(b / 1024))} KB`;
const ext = (nome: string) => (nome.includes('.') ? nome.split('.').pop()?.toUpperCase() : '') ?? '';
const tipo = (mime: string) => mime.startsWith('image/') ? 'img' : mime === 'application/pdf' ? 'pdf' : '';

function Miniatura({ mime, nome }: { mime: string; nome: string }) {
  return <span className={`pa-th ${tipo(mime)}`}><Ic n={mime.startsWith('image/') ? 'imagem' : 'doc'} s={20} /><span className="pa-ext">{ext(nome)}</span></span>;
}

/** Arquivo escolhido, subindo ou já guardado (com id), esperando a ligação ao pedido. */
export interface NovoAnexo { k: number; nome: string; tamanho: number; mime: string; id?: string; erro?: string; descricao: string }
let seq = 1;

/** Lista dos arquivos novos, com a descrição de cada um e o botão de escolher arquivos. */
export function NovosAnexos({ xs, set, rotulo = 'Adicionar anexo', dica = 'Descrição (ex.: orçamento escolhido, proposta do 2º fornecedor)' }: {
  xs: NovoAnexo[]; set: (f: (xs: NovoAnexo[]) => NovoAnexo[]) => void; rotulo?: string; dica?: string;
}) {
  const inp = useRef<HTMLInputElement>(null);
  const muda = (k: number, m: Partial<NovoAnexo>) => set(ys => ys.map(y => (y.k === k ? { ...y, ...m } : y)));
  const pegar = (fs: FileList | null) => {
    for (const f of Array.from(fs ?? [])) {
      const k = seq++;
      set(ys => [...ys, { k, nome: f.name, tamanho: f.size, mime: f.type, descricao: '', ...(f.size > LIMITE ? { erro: 'O arquivo passa de 20 MB' } : {}) }]);
      if (f.size > LIMITE) continue;
      guardarArquivo(f).then(a => muda(k, { id: a.id, nome: a.nome, mime: a.tipo_mime })).catch(e => muda(k, { erro: mensagemErro(e) }));
    }
  };
  return (
    <div className="pa-lista">
      {xs.map(x => (
        <div key={x.k} className="pa-li">
          <Miniatura mime={x.mime} nome={x.nome} />
          <div className="pa-cp">
            <div className="pa-nome"><b title={x.nome}>{x.nome}</b><span className="sec peq">{x.erro ? '' : x.id ? tamanho(x.tamanho) : 'Enviando…'}</span></div>
            {x.erro ? <span className="lt-erro peq"><Ic n="warn" s={16} />{x.erro}</span>
              : <input className="lt-in" aria-label={`Descrição de ${x.nome}`} placeholder={dica} maxLength={500}
                  value={x.descricao} onChange={e => muda(x.k, { descricao: e.target.value })} />}
          </div>
          <button className="icb" title="Tirar o arquivo" onClick={() => set(ys => ys.filter(y => y.k !== x.k))}><Ic n="lixo" s={18} /></button>
        </div>
      ))}
      {leitorLigado
        ? <button className="btn t sm pa-add" onClick={() => inp.current?.click()}><Ic n="anexo" s={18} />{rotulo}</button>
        : <span className="sec peq">O envio de arquivos não está ligado neste ambiente.</span>}
      <input ref={inp} type="file" accept={TIPOS_ACEITOS} multiple hidden onChange={e => { pegar(e.target.files); e.target.value = ''; }} />
      <span className="sec peq">PDF, XML, JPEG ou PNG, até 20 MB cada.</span>
    </div>
  );
}

export const subindo = (xs: NovoAnexo[]) => xs.some(x => !x.id && !x.erro);
export const anexosParaBanco = (xs: NovoAnexo[]) => xs.filter(x => x.id).map(x => ({ id: x.id!, descricao: x.descricao.trim() || null }));

/** A seção da gaveta: os anexos do pedido, e acrescentar (quem altera o pedido). */
export function AnexosDoPedido({ pedido, anexos, mexer, acrescentar }: { pedido: string; anexos: AnexoPedido[]; mexer: boolean; acrescentar: boolean }) {
  const qc = useQueryClient();
  const [erro, setErro] = useState<string | null>(null);
  const [baixando, setBaixando] = useState<string | null>(null);
  const [novos, setNovos] = useState<NovoAnexo[]>([]);
  const [abrindo, setAbrindo] = useState(false);
  const [desc, setDesc] = useState<Record<string, string>>({});
  const recarregar = () => qc.invalidateQueries({ queryKey: ['pedido', pedido] });
  const anexar = useMutation({
    mutationFn: () => rpc('anexar_pedido', { p_pedido: pedido, p_anexos: anexosParaBanco(novos) }),
    onSuccess: () => { setNovos([]); setAbrindo(false); recarregar(); },
  });
  const descrever = useMutation({ mutationFn: (x: { id: string; t: string }) => rpc('descrever_anexo', { p_id: x.id, p_descricao: x.t }), onSuccess: recarregar, onError: e => setErro(mensagemErro(e)) });
  const tirar = useMutation({ mutationFn: (id: string) => rpc('tirar_anexo_pedido', { p_id: id }), onSuccess: recarregar, onError: e => setErro(mensagemErro(e)) });
  const baixar = (id: string, nome: string) => {
    setErro(null); setBaixando(id);
    baixarAnexo(id, nome).catch(e => setErro(mensagemErro(e))).finally(() => setBaixando(null));
  };
  return (
    <section>
      <div className="dd-h">Anexos{anexos.length ? ` (${anexos.length})` : ''}</div>
      <div className="pa-lista">
        {anexos.map(a => (
          <div key={a.id} className="pa-li">
            <button className="pa-bx" onClick={() => baixar(a.id, a.nome)} disabled={!leitorLigado || baixando === a.id} title="Baixar o arquivo"><Miniatura mime={a.tipo_mime} nome={a.nome} /></button>
            <div className="pa-cp">
              <div className="pa-nome">
                <button className="pa-lk" onClick={() => baixar(a.id, a.nome)} disabled={!leitorLigado || baixando === a.id} title={a.nome}>{a.nome}</button>
                <span className="sec peq">{baixando === a.id ? 'Baixando…' : tamanho(a.tamanho)}</span>
              </div>
              {mexer
                ? <input className="lt-in" aria-label={`Descrição de ${a.nome}`} placeholder="Sem descrição" maxLength={500}
                    value={desc[a.id] ?? a.descricao ?? ''} onChange={e => setDesc(d => ({ ...d, [a.id]: e.target.value }))}
                    onBlur={() => { const t = (desc[a.id] ?? a.descricao ?? '').trim(); if (t !== (a.descricao ?? '')) descrever.mutate({ id: a.id, t }); }} />
                : a.descricao ? <span className="pa-desc">{a.descricao}</span> : <span className="sec peq">Sem descrição</span>}
              <span className="sec peq">{a.enviado_por ?? ''} · {data(a.enviado_em)}</span>
            </div>
            {mexer && <button className="icb" title="Tirar o anexo do pedido" disabled={tirar.isPending} onClick={() => tirar.mutate(a.id)}><Ic n="lixo" s={18} /></button>}
          </div>
        ))}
        {!anexos.length && !abrindo && <span className="sec peq">Nenhum anexo.</span>}
      </div>
      {erro && <span className="lt-erro"><Ic n="warn" s={18} />{erro}</span>}
      {acrescentar && (abrindo || novos.length
        ? <div className="pa-novos">
            <NovosAnexos xs={novos} set={setNovos} rotulo={novos.length ? 'Mais arquivos' : 'Escolher arquivos'} />
            {anexar.error && <span className="lt-erro"><Ic n="warn" s={18} />{mensagemErro(anexar.error)}</span>}
            {!mexer && <span className="sec peq">O pedido já tem voto: o anexo e a descrição ficam como estão depois de anexados.</span>}
            <div className="lt-lin">
              <button className="btn t sm" onClick={() => { setNovos([]); setAbrindo(false); anexar.reset(); }}>Cancelar</button>
              <button className="btn p sm" disabled={!anexosParaBanco(novos).length || subindo(novos) || anexar.isPending} onClick={() => anexar.mutate()}>
                {anexar.isPending ? 'Anexando…' : subindo(novos) ? 'Enviando…' : `Anexar ${anexosParaBanco(novos).length || ''}`.trim()}</button>
            </div>
          </div>
        : <button className="btn t sm" onClick={() => setAbrindo(true)}><Ic n="anexo" s={18} />Adicionar anexo</button>)}
    </section>
  );
}
