import { test } from 'node:test';
import assert from 'node:assert/strict';
import type { QueryClient } from '@tanstack/react-query';
import { RELER, reler } from './reler.ts';

function falso() {
  const chamadas: (string | null)[] = [];
  const qc = { invalidateQueries: (f?: { queryKey: string[] }) => { chamadas.push(f ? f.queryKey[0] : null); } };
  return { qc: qc as unknown as QueryClient, chamadas };
}

test('aprovar relê só as listas de aprovação, uma vez cada', () => {
  const { qc, chamadas } = falso();
  reler(qc, ['aprovar', 'aprovar']);
  assert.deepEqual(chamadas.sort(), [...RELER.aprovar].sort());
  assert.ok(chamadas.includes('aprovacoes'));
  assert.ok(!chamadas.includes(null));
});

test('acesso relê tudo', () => {
  const { qc, chamadas } = falso();
  reler(qc, ['aprovar', 'acesso']);
  assert.deepEqual(chamadas, [null]);
});

test('assunto desconhecido relê tudo (nunca fica tela velha)', () => {
  const { qc, chamadas } = falso();
  reler(qc, ['outro']);
  assert.deepEqual(chamadas, [null]);
});
