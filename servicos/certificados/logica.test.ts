// Testes com certificados de mentira, gerados na hora pelo openssl (nunca um A1 de verdade).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { abrirPfx, conferir, lerPedido, nomeSegredo, Recusa } from './logica.ts';

const CNPJ = '33333333000133';
function gerar(cn: string, senha: string, extra: string[] = []) {
  const d = mkdtempSync(join(tmpdir(), 'cert-teste-'));
  const o = (...a: string[]) => execFileSync('openssl', a, { cwd: d, stdio: 'pipe' });
  o('req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', 'k.pem', '-out', 'c.pem', '-days', '30',
    '-subj', `/C=BR/O=ICP-Brasil/CN=${cn}`, ...extra);
  o('pkcs12', '-export', '-inkey', 'k.pem', '-in', 'c.pem', '-out', 'a.pfx', '-passout', `pass:${senha}`);
  const r = { pfx: readFileSync(join(d, 'a.pfx')), chave: readFileSync(join(d, 'k.pem'), 'utf8'), cert: readFileSync(join(d, 'c.pem'), 'utf8') };
  rmSync(d, { recursive: true, force: true });
  return r;
}

test('abre o .pfx com a senha e confere o certificado da empresa', async () => {
  const g = gerar(`EMPRESA TESTE SPE LTDA:${CNPJ}`, 'segredo 123');
  const pem = await abrirPfx(g.pfx, 'segredo 123');
  const c = conferir(pem, CNPJ);
  assert.equal(c.titular, `EMPRESA TESTE SPE LTDA:${CNPJ}`);
  assert.match(c.impressao, /^[0-9a-f]{64}$/);
  assert.ok(c.validoAte > new Date());
  assert.ok(c.pem.startsWith('-----BEGIN PRIVATE KEY-----'));
  assert.doesNotMatch(c.pem, /Bag Attributes|friendlyName/);
});

test('senha errada não abre', async () => {
  const g = gerar(`EMPRESA:${CNPJ}`, 'certa');
  await assert.rejects(abrirPfx(g.pfx, 'errada'), (e) => e instanceof Recusa && /senha/.test(e.message));
});

test('certificado de outra empresa, vencido ou fora da ICP-Brasil é recusado', async () => {
  const g = gerar(`OUTRA EMPRESA:44444444000144`, 's');
  assert.throws(() => conferir(`${g.chave}\n${g.cert}`, CNPJ), /não é desta empresa/);
  const v = gerar(`EMPRESA:${CNPJ}`, 's');
  assert.throws(() => conferir(`${v.chave}\n${v.cert}`, CNPJ, new Date(Date.now() + 60 * 86_400_000)), /vencido/);
  const d = mkdtempSync(join(tmpdir(), 'cert-teste-'));
  execFileSync('openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', 'k.pem', '-out', 'c.pem', '-days', '30',
    '-subj', `/C=BR/O=Outra AC/CN=EMPRESA:${CNPJ}`], { cwd: d, stdio: 'pipe' });
  const pem = readFileSync(join(d, 'k.pem'), 'utf8') + readFileSync(join(d, 'c.pem'), 'utf8');
  rmSync(d, { recursive: true, force: true });
  assert.throws(() => conferir(pem, CNPJ), /ICP-Brasil/);
});

test('a chave tem de ser a do certificado', () => {
  const a = gerar(`EMPRESA:${CNPJ}`, 's');
  const b = gerar(`EMPRESA:${CNPJ}`, 's');
  assert.throws(() => conferir(`${a.chave}\n${b.cert}`, CNPJ), /chave do arquivo não é a do certificado/);
  assert.throws(() => conferir(b.cert, CNPJ), /uma chave e o certificado/);
});

test('o pedido: empresa, arquivo e senha conferidos antes de qualquer coisa', () => {
  const empresa = '2dca25cd-fe81-423c-9d18-d478499e41f9';
  const ok = lerPedido({ empresa, pfx: Buffer.from('abc').toString('base64'), senha: 's' });
  assert.equal(ok.empresa, empresa);
  assert.throws(() => lerPedido({ empresa: 'x', pfx: 'YWJj', senha: 's' }), /Empresa inválida/);
  assert.throws(() => lerPedido({ empresa, pfx: 'YWJj', senha: '' }), /Senha inválida/);
  assert.throws(() => lerPedido({ empresa, pfx: 'YWJj', senha: 'a\nb' }), /Senha inválida/);
  assert.throws(() => lerPedido({ empresa, pfx: '%%%', senha: 's' }), /Arquivo inválido/);
  assert.throws(() => lerPedido({ empresa, pfx: Buffer.alloc(70_000).toString('base64'), senha: 's' }), /não parece/);
  assert.equal(nomeSegredo(empresa), `notas-cert-${empresa}`);
});
