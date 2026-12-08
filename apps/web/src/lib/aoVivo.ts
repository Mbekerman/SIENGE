// Telas ao vivo (pedido do Moises, 8/12/2026: "essa atualização não pode ser real time, sem necessidade de
// atualização?"). O banco manda pelo Broadcast do Realtime o aviso "mudou" no canal privado erp-mudou
// (supabase/dev/erp_ao_vivo_realtime.sql), só com o assunto, sem dado nenhum: {"o": "aprovar"} quando muda algo
// que mexe no Para aprovar (títulos, previsões, contas, pedidos e as aprovações deles) e {"o": "acesso"} quando
// muda o acesso de alguém. A tela relê pelas funções de sempre, que passam pela RLS: o aviso não mostra nada
// que a pessoa já não veria apertando F5.
// Sem o Realtime (canal recusado, rede caída), continua valendo a releitura ao voltar para a aba e a do
// Para aprovar a cada 60 s.
import { useEffect } from 'react';
import { useQueryClient } from '@tanstack/react-query';
import { supabase } from './supabase';
import { reler } from './reler';

export const CANAL_AO_VIVO = 'erp-mudou';
/** Espera para juntar vários avisos seguidos (um lançamento grava várias tabelas) numa releitura só. */
export const JUNTAR_MS = 400;

/** Liga o canal enquanto há login (uid). */
export function useAoVivo(uid: string | undefined) {
  const qc = useQueryClient();
  useEffect(() => {
    if (!uid) return;
    let vivo = true;
    let espera: ReturnType<typeof setTimeout> | undefined;
    const pendentes = new Set<string>();
    const canal = supabase.channel(CANAL_AO_VIVO, { config: { private: true } });
    canal.on('broadcast', { event: 'mudou' }, (m) => {
      const o = (m.payload as { o?: unknown } | undefined)?.o;
      pendentes.add(typeof o === 'string' ? o : 'acesso');
      clearTimeout(espera);
      espera = setTimeout(() => { const a = [...pendentes]; pendentes.clear(); reler(qc, a); }, JUNTAR_MS);
    });
    // o canal privado confere o login na entrada: o token tem de estar no Realtime antes de entrar
    supabase.realtime.setAuth().catch(() => undefined).then(() => { if (vivo) canal.subscribe(); });
    return () => { vivo = false; clearTimeout(espera); supabase.removeChannel(canal); };
  }, [uid, qc]);
}
