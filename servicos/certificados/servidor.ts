// erp-certificados: serviço do Cloud Run (projeto bkm-erp) que recebe o certificado A1 de uma empresa pela tela
// Empresas (Moises, 1/12/2026; sobem o master, AF e AD) e grava no Secret Manager, onde a busca de notas o lê.
//
// POST /certificado   JSON { empresa, pfx (base64), senha }, com Authorization: Bearer <login do Supabase>
// GET  /saude         200
//
// Guarda:
// - O login é conferido pelo banco ANTES de abrir o arquivo (api.certificado_autorizar, com o JWT da pessoa): só o
//   master, AF e AD passam, e o banco devolve o CNPJ da empresa. Só a chave publicável do Supabase fica aqui.
// - O .pfx e a senha só existem na memória deste pedido (o .pfx passa um instante pelo /tmp, que no Cloud Run é
//   memória); nada vai para o log, para o banco ou para a resposta.
// - A conta do serviço (erp-certificados) só cria segredos notas-cert-* e acrescenta versão a eles: não lê nenhum.
// - Depois de gravar, registra o envio no banco com o login da pessoa (api.registrar_certificado), que avisa o master.
//
// Variáveis: SUPABASE_URL, SUPABASE_KEY (publicável), ORIGENS (endereços do front, separados por vírgula), PROJETO
// (id do projeto do Google), REGIAO (réplica do segredo).
import { createServer, type IncomingMessage, type ServerResponse } from 'node:http';
import { abrirPfx, conferir, lerPedido, MAX_PFX, nomeSegredo, Recusa, rotuloEmpresa } from './logica.ts';

const env = (k: string) => { const v = process.env[k]; if (!v) throw new Error(`Falta a variável ${k}`); return v; };
const SUPABASE_URL = env('SUPABASE_URL').replace(/\/$/, '');
const SUPABASE_KEY = env('SUPABASE_KEY');
const ORIGENS = new Set(env('ORIGENS').split(',').map((s) => s.trim()).filter(Boolean));
const PROJETO = env('PROJETO');
const REGIAO = env('REGIAO');
if (!/^sb_publishable_/.test(SUPABASE_KEY)) throw new Error('SUPABASE_KEY precisa ser a chave publicável');
if (!/^[a-z][a-z0-9-]{4,28}[a-z0-9]$/.test(PROJETO)) throw new Error('PROJETO inválido');

const log = (msg: string, extra: Record<string, unknown> = {}) => console.log(JSON.stringify({ severity: 'INFO', msg, ...extra }));

async function rpc<T>(jwt: string, fn: string, args: Record<string, unknown>): Promise<T> {
  const r = await fetch(`${SUPABASE_URL}/rest/v1/rpc/${fn}`, {
    method: 'POST',
    headers: { apikey: SUPABASE_KEY, authorization: `Bearer ${jwt}`, 'content-type': 'application/json',
               'content-profile': 'api', 'accept-profile': 'api' },
    body: JSON.stringify(args), signal: AbortSignal.timeout(20_000),
  });
  const corpo = await r.text();
  if (r.status === 401 || r.status === 403) throw new Recusa(401, 'Entre de novo');
  if (!r.ok) {
    let m = 'Erro no banco';
    try { const j = JSON.parse(corpo); if (j?.code === 'P0001' && typeof j.message === 'string') m = j.message; } catch { /* */ }
    log('rpc recusada', { fn, status: r.status });
    throw new Recusa(r.status === 400 ? 422 : 502, m);
  }
  return (corpo ? JSON.parse(corpo) : null) as T;
}

// Token da conta de serviço, pelo servidor de metadados (sem chave guardada).
let token: { v: string; ate: number } | null = null;
async function google(): Promise<string> {
  if (token && token.ate > Date.now() + 60_000) return token.v;
  const r = await fetch('http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/token',
    { headers: { 'Metadata-Flavor': 'Google' }, signal: AbortSignal.timeout(5_000) });
  if (!r.ok) throw new Error(`metadados: ${r.status}`);
  const j = await r.json() as { access_token: string; expires_in: number };
  token = { v: j.access_token, ate: Date.now() + j.expires_in * 1000 };
  return token.v;
}
const SM = 'https://secretmanager.googleapis.com/v1';
const NAO_GUARDOU = 'O envio ficou registrado, mas não consegui guardar o certificado: a busca continua com o anterior. Tente de novo';

/** Grava o PEM numa versão nova do segredo da empresa; cria o segredo (com os rótulos que a busca procura) se faltar.
 *  A conta não tem secrets.get nem leitura: a criação devolve 409 quando o segredo já existe. */
async function gravarSegredo(empresa: string, pem: string): Promise<void> {
  const nome = nomeSegredo(empresa);
  const h = { authorization: `Bearer ${await google()}`, 'content-type': 'application/json' };
  const cria = await fetch(`${SM}/projects/${PROJETO}/secrets?secretId=${nome}`, {
    method: 'POST', headers: h, signal: AbortSignal.timeout(20_000),
    body: JSON.stringify({ replication: { userManaged: { replicas: [{ location: REGIAO }] } },
                           labels: { 'busca-notas': 'certificado', empresa: rotuloEmpresa(empresa) } }),
  });
  if (!cria.ok && cria.status !== 409) { log('segredo não criado', { status: cria.status }); throw new Recusa(502, NAO_GUARDOU); }
  const v = await fetch(`${SM}/projects/${PROJETO}/secrets/${nome}:addVersion`, {
    method: 'POST', headers: h, signal: AbortSignal.timeout(20_000),
    body: JSON.stringify({ payload: { data: Buffer.from(pem, 'utf8').toString('base64') } }),
  });
  if (!v.ok) { log('versão não gravada', { status: v.status }); throw new Recusa(502, NAO_GUARDOU); }
}

// Limite por login: 10 tentativas a cada 10 minutos (a senha errada conta). E 30 no total do serviço no mesmo prazo,
// contadas só depois de o banco aceitar o login (assim quem não entrou não trava os envios dos outros).
const DEZ_MIN = 10 * 60_000;
const tentativas = new Map<string, number[]>();
function passa(jwt: string): boolean {
  const agora = Date.now();
  const chave = jwt.slice(-32);
  const l = (tentativas.get(chave) ?? []).filter((t) => t > agora - DEZ_MIN);
  if (l.length >= 10) return false;
  l.push(agora);
  tentativas.delete(chave); tentativas.set(chave, l);
  // o Map guarda a ordem de inserção: sai a entrada mais antiga, nunca todas
  while (tentativas.size > 5000) tentativas.delete(tentativas.keys().next().value as string);
  return true;
}
let geral: number[] = [];
function passaGeral(): boolean {
  const agora = Date.now();
  geral = geral.filter((t) => t > agora - DEZ_MIN);
  if (geral.length >= 30) return false;
  geral.push(agora);
  return true;
}

function cors(req: IncomingMessage, res: ServerResponse) {
  const origem = req.headers.origin;
  if (origem && ORIGENS.has(origem)) {
    res.setHeader('access-control-allow-origin', origem);
    res.setHeader('vary', 'origin');
    res.setHeader('access-control-allow-headers', 'authorization, content-type');
    res.setHeader('access-control-allow-methods', 'POST');
    res.setHeader('access-control-max-age', '600');
  }
}
function json(res: ServerResponse, status: number, corpo: unknown) {
  res.writeHead(status, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store', 'x-content-type-options': 'nosniff' });
  res.end(JSON.stringify(corpo));
}
function lerCorpo(req: IncomingMessage): Promise<Buffer> {
  const max = Math.ceil(MAX_PFX * 4 / 3) + 4096;
  return new Promise((ok, falha) => {
    const partes: Buffer[] = []; let n = 0;
    req.on('data', (c: Buffer) => { n += c.length; if (n > max) { falha(new Recusa(413, 'Arquivo grande demais')); req.destroy(); } else partes.push(c); });
    req.on('end', () => ok(Buffer.concat(partes)));
    req.on('error', falha);
  });
}

createServer(async (req, res) => {
  cors(req, res);
  try {
    const url = new URL(req.url ?? '/', 'http://x');
    if (req.method === 'OPTIONS') { res.writeHead(204); res.end(); return; }
    if (req.method === 'GET' && url.pathname === '/saude') return json(res, 200, { ok: true });
    if (req.method !== 'POST' || url.pathname !== '/certificado') throw new Recusa(404, 'Não encontrado');
    const jwt = /^Bearer (\S+)$/.exec(req.headers.authorization ?? '')?.[1];
    if (!jwt || jwt.length > 8192) throw new Recusa(401, 'Entre de novo');
    if (!passa(jwt)) throw new Recusa(429, 'Muitas tentativas; espere alguns minutos');
    if (!String(req.headers['content-type'] ?? '').startsWith('application/json')) throw new Recusa(415, 'Pedido inválido');
    let corpo: unknown;
    try { corpo = JSON.parse((await lerCorpo(req)).toString('utf8')); } catch (e) { if (e instanceof Recusa) throw e; throw new Recusa(422, 'Pedido inválido'); }
    const p = lerPedido(corpo);
    // 1. o banco diz se a pessoa pode e qual o CNPJ (antes de abrir o arquivo)
    const cnpj = await rpc<string>(jwt, 'certificado_autorizar', { p_empresa: p.empresa });
    if (!passaGeral()) throw new Recusa(429, 'Muitos envios agora; espere alguns minutos');
    // 2. abre e confere
    const c = conferir(await abrirPfx(p.pfx, p.senha), cnpj);
    // 3. registra antes de guardar (S-148, falha fechada): o master é avisado mesmo que a gravação falhe, e a tela mostra
    //    "não em uso" até a busca ler o certificado; o contrário deixaria a busca usar um certificado sem registro nem aviso
    await rpc(jwt, 'registrar_certificado', { p_empresa: p.empresa, p_cnpj: cnpj, p_titular: c.titular,
                                              p_valido_ate: c.validoAte.toISOString(), p_impressao: c.impressao });
    // 4. guarda
    await gravarSegredo(p.empresa, c.pem);
    log('certificado gravado', { empresa: p.empresa.slice(0, 8), valido_ate: c.validoAte.toISOString() });
    return json(res, 200, { titular: c.titular, valido_ate: c.validoAte.toISOString() });
  } catch (e) {
    if (e instanceof Recusa) return json(res, e.status, { erro: e.message });
    log('erro', { erro: String((e as Error)?.message ?? e).slice(0, 200) });
    return json(res, 500, { erro: 'Erro inesperado' });
  }
}).listen(Number(process.env.PORT ?? 8080), () => log('erp-certificados no ar'));
