// O serviço dos certificados A1 (servicos/certificados, Cloud Run): recebe o .pfx e a senha com o login da pessoa,
// confere e grava no cofre do Google, onde a busca de notas lê. O arquivo e a senha só passam pela memória do pedido:
// nada fica no navegador, no banco ou no log.
import { CERTIFICADOS_URL } from './config';
import { supabase } from './supabase';

export const certificadosLigado = Boolean(CERTIFICADOS_URL);
export const LIMITE_PFX = 64 * 1024;

export interface CertificadoEmpresa {
  empresa_id: string; enviado_em: string | null; enviado_por: string | null; titular: string | null;
  valido_ate: string | null; impressao: string | null; visto_em: string | null; visto_valido_ate: string | null; em_uso: boolean;
}
export interface Certificados { posso_subir: boolean; empresas: CertificadoEmpresa[] }

function base64(b: ArrayBuffer): string {
  const u = new Uint8Array(b); let s = '';
  for (let i = 0; i < u.length; i += 0x8000) s += String.fromCharCode(...u.subarray(i, i + 0x8000));
  return btoa(s);
}

/** Manda o certificado da empresa. Devolve o titular e a validade que o serviço leu do arquivo. */
export async function enviarCertificado(empresa: string, f: File, senha: string): Promise<{ titular: string; valido_ate: string }> {
  if (!CERTIFICADOS_URL) throw new Error('O envio de certificados não está ligado neste ambiente');
  if (!f.size || f.size > LIMITE_PFX) throw new Error('O arquivo não parece um certificado A1 (.pfx)');
  const { data } = await supabase.auth.getSession();
  if (!data.session) throw new Error('Entre de novo');
  const r = await fetch(`${CERTIFICADOS_URL}/certificado`, {
    method: 'POST', body: JSON.stringify({ empresa, pfx: base64(await f.arrayBuffer()), senha }),
    headers: { authorization: `Bearer ${data.session.access_token}`, 'content-type': 'application/json' },
  }).catch(() => { throw new Error('Sem conexão com o serviço dos certificados. Verifique a internet e tente de novo.'); });
  const j = await r.json().catch(() => null) as { erro?: string; titular?: string; valido_ate?: string } | null;
  if (!r.ok || !j?.valido_ate) throw new Error(j?.erro ?? `O serviço respondeu ${r.status}`);
  return { titular: j.titular ?? '', valido_ate: j.valido_ate };
}
