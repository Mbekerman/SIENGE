// A parte do erp-certificados que não fala com a rede: abrir o .pfx, conferir o certificado e montar o pedido ao
// Secret Manager. Separada do servidor para os testes.
import { execFile } from 'node:child_process';
import { createHash, createPrivateKey, createPublicKey, X509Certificate } from 'node:crypto';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

export class Recusa extends Error {
  status: number;
  constructor(status: number, msg: string) { super(msg); this.status = status; }
}

export const MAX_PFX = 64 * 1024;          // um A1 tem de 3 a 10 KB
export const MAX_SENHA = 200;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

export interface Pedido { empresa: string; pfx: Buffer; senha: string }

/** Confere o corpo JSON { empresa, pfx (base64), senha } sem guardar nada. */
export function lerPedido(corpo: unknown): Pedido {
  const c = corpo as Record<string, unknown> | null;
  const empresa = typeof c?.empresa === 'string' ? c.empresa : '';
  if (!UUID.test(empresa)) throw new Recusa(422, 'Empresa inválida');
  const senha = typeof c?.senha === 'string' ? c.senha : '';
  if (!senha || senha.length > MAX_SENHA || /[\r\n\0]/.test(senha)) throw new Recusa(422, 'Senha inválida');
  const b64 = typeof c?.pfx === 'string' ? c.pfx : '';
  if (!b64 || !/^[A-Za-z0-9+/]+={0,2}$/.test(b64)) throw new Recusa(422, 'Arquivo inválido');
  const pfx = Buffer.from(b64, 'base64');
  if (!pfx.length || pfx.length > MAX_PFX) throw new Recusa(422, 'O arquivo não parece um certificado A1 (.pfx)');
  return { empresa, pfx, senha };
}

/** Roda o openssl com a senha pela entrada padrão (nunca na linha de comando). */
type Executar = (args: string[], entrada: string) => Promise<{ ok: boolean; saida: string }>;
export const executarOpenssl: Executar = (args, entrada) => new Promise((ok) => {
  const p = execFile('openssl', args, { timeout: 20_000, maxBuffer: 256 * 1024, encoding: 'utf8' },
    (erro, saida) => ok({ ok: !erro, saida: erro ? '' : String(saida) }));
  p.stdin?.end(entrada + '\n');
});

/** Abre o .pfx (com e sem o provedor legado, para os A1 com cifra antiga) e devolve chave + certificados em PEM.
 *  O arquivo vai para uma pasta temporária só do processo (/tmp do Cloud Run é memória) e sai logo depois. */
export async function abrirPfx(pfx: Buffer, senha: string, executar: Executar = executarOpenssl): Promise<string> {
  const dir = await mkdtemp(join(tmpdir(), 'a1-'));
  try {
    const arq = join(dir, 'a.pfx');
    await writeFile(arq, pfx, { mode: 0o600 });
    for (const extra of [[], ['-legacy']]) {
      const r = await executar(['pkcs12', ...extra, '-in', arq, '-nodes', '-passin', 'stdin'], senha);
      if (r.ok && r.saida.includes('PRIVATE KEY') && r.saida.includes('BEGIN CERTIFICATE')) return r.saida;
    }
    throw new Recusa(422, 'Não consegui abrir o certificado: confira a senha e se o arquivo é o .pfx do A1');
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
}

export interface Conferido { pem: string; titular: string; validoAte: Date; impressao: string }

/** Confere o PEM: uma chave, que é a do primeiro certificado; o certificado no prazo, da ICP-Brasil e com o CNPJ da
 *  empresa (no nome ou no campo do CNPJ do e-CNPJ). Devolve só a chave e os certificados, sem os atributos do openssl. */
export function conferir(pemBruto: string, cnpj: string, agora = new Date()): Conferido {
  const blocos = [...pemBruto.matchAll(/-----BEGIN ([A-Z ]+)-----[\s\S]+?-----END \1-----/g)];
  const chaves = blocos.filter((b) => /PRIVATE KEY$/.test(b[1])).map((b) => b[0]);
  const certs = blocos.filter((b) => b[1] === 'CERTIFICATE').map((b) => b[0]);
  if (chaves.length !== 1 || !certs.length) throw new Recusa(422, 'O arquivo precisa ter uma chave e o certificado');
  // o openssl põe primeiro o certificado da chave, mas não confio na ordem: o da empresa é o que casa com a chave
  const pub = createPublicKey(createPrivateKey(chaves[0])).export({ type: 'spki', format: 'der' });
  const x509 = certs.map((c) => new X509Certificate(c));
  const i = x509.findIndex((x) => x.publicKey.export({ type: 'spki', format: 'der' }).equals(pub));
  if (i < 0) throw new Recusa(422, 'A chave do arquivo não é a do certificado');
  const x = x509[i];
  if (new Date(x.validFrom) > agora) throw new Recusa(422, 'O certificado ainda não vale');
  const validoAte = new Date(x.validTo);
  if (validoAte <= agora) throw new Recusa(422, 'Certificado vencido');
  if (!/O=ICP-Brasil/.test(x.issuer)) throw new Recusa(422, 'O certificado não é da ICP-Brasil');
  if (!/^\d{14}$/.test(cnpj)) throw new Recusa(422, 'A empresa não tem CNPJ no cadastro');
  // e-CNPJ: o CNPJ vem no nome (CN=RAZAO:CNPJ) e no campo 2.16.76.1.3.3 do nome alternativo, que o Node não decodifica
  if (!x.subject.includes(cnpj) && !x.raw.includes(Buffer.from(cnpj, 'ascii'))) {
    throw new Recusa(422, 'O certificado não é desta empresa (o CNPJ não confere)');
  }
  const titular = /(?:^|\n)CN=([^\n]+)/.exec(x.subject)?.[1] ?? x.subject;
  const impressao = createHash('sha256').update(x.raw).digest('hex');
  const ordem = [certs[i], ...certs.filter((_, k) => k !== i)];
  return { pem: `${chaves[0]}\n${ordem.join('\n')}\n`, titular: titular.slice(0, 300), validoAte, impressao };
}

/** O segredo da empresa: notas-cert-<id inteiro> (S-148: com só os 8 primeiros, duas empresas com o mesmo começo
 *  gravariam uma no segredo da outra). Os antigos, de 8, a busca ainda lê enquanto não houver o de id inteiro. */
export const nomeSegredo = (empresa: string) => `notas-cert-${empresa}`;
export const rotuloEmpresa = (empresa: string) => empresa.replace(/-/g, '_');
