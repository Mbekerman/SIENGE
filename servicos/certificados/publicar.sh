#!/usr/bin/env bash
# ERP BKM, serviço dos certificados A1 (Moises, 1/12/2026): publica o erp-certificados-dev no Cloud Run do bkm-erp e liga
# a tela Empresas do erp-web-dev a ele. Rodar no Cloud Shell do projeto bkm-erp, pelo Moises, depois da migration
# 20261201000100 no banco e da busca de notas publicada com a leitura pelo cofre (servicos/busca-notas/publicar.sh --publicar):
#   git clone --depth 1 --branch develop https://github.com/Mbekerman/SIENGE.git ~/SIENGE-cert
#   bash ~/SIENGE-cert/servicos/certificados/publicar.sh
# Pode rodar de novo (publica uma revisão nova com o código atual da develop).
# Guarda:
# - conta própria erp-certificados, sem papel nenhum além do papel erpCertificadosEscrita: criar segredo e acrescentar
#   versão. Não lê segredo nenhum, não lista, não apaga, não muda permissão. Acrescentar versão só nos notas-cert-*
#   (condição); criar segredo não aceita condição pelo nome no Secret Manager, então fica sem ela (um segredo criado com
#   outro nome não é lido por ninguém: a busca só lê notas-cert-<8 primeiros do id da empresa do rótulo).
# - o login da pessoa é conferido pelo banco em cada pedido (master, AF e AD); a chave do Supabase é a publicável.
# Para desfazer: gcloud run services delete erp-certificados-dev --region southamerica-east1 ;
#                gcloud run services update erp-web-dev --region southamerica-east1 --remove-env-vars CERTIFICADOS_URL
set -euo pipefail
P=bkm-erp-515119
R=southamerica-east1
NOME=erp-certificados
SA=$NOME@$P.iam.gserviceaccount.com
PAPEL=erpCertificadosEscrita
gcloud config set project "$P" >/dev/null
[ -n "$(gcloud config get-value account 2>/dev/null)" ] || { echo "Entre antes: gcloud auth login" >&2; exit 1; }
NUM=$(gcloud projects describe "$P" --format='value(projectNumber)')

gcloud iam service-accounts describe "$SA" >/dev/null 2>&1 || \
  gcloud iam service-accounts create "$NOME" --display-name "Certificados A1: só cria e acrescenta versão nos notas-cert-*"
gcloud iam roles describe "$PAPEL" --project "$P" >/dev/null 2>&1 || \
  gcloud iam roles create "$PAPEL" --project "$P" --title "ERP: grava certificado A1 (sem ler)" \
    --permissions secretmanager.secrets.create,secretmanager.versions.add --stage GA >/dev/null
gcloud projects add-iam-policy-binding "$P" --member "serviceAccount:$SA" --role "projects/$P/roles/$PAPEL" \
  --condition "expression=resource.type == \"cloudresourcemanager.googleapis.com/Project\" || resource.name.startsWith(\"projects/$NUM/secrets/notas-cert-\"),title=so-certificados-das-empresas" >/dev/null

# A conta não pode ter mais nada no projeto (confere)
OUTROS=$(gcloud projects get-iam-policy "$P" --format=json | python3 -c "import json,sys
for b in json.load(sys.stdin).get('bindings',[]):
  if 'serviceAccount:$SA' in b['members'] and b['role'] != 'projects/$P/roles/$PAPEL': print(b['role'])")
[ -z "$OUTROS" ] || { echo "A conta $SA tem papéis a mais no projeto: $OUTROS. Tire antes." >&2; exit 1; }

# O endereço e a chave publicável do Supabase são os do front de dev; o serviço aceita os dois endereços do front
ORIGENS=$(gcloud run services describe erp-web-dev --region "$R" --format=json | python3 -c "import json,sys
d=json.load(sys.stdin); u=json.loads(d['metadata'].get('annotations',{}).get('run.googleapis.com/urls','[]') or '[]')
print(','.join(dict.fromkeys([d['status']['url'], *u])))")
envweb() { gcloud run services describe erp-web-dev --region "$R" --format=json \
  | python3 -c "import json,sys; e=json.load(sys.stdin)['spec']['template']['spec']['containers'][0].get('env',[]); print(next((x.get('value','') for x in e if x['name']=='$1'),''))"; }
SUPABASE_URL=$(envweb SUPABASE_URL); SUPABASE_KEY=$(envweb SUPABASE_KEY)
case "$SUPABASE_KEY" in sb_publishable_*) ;; *) echo "Não achei a chave publicável no erp-web-dev." >&2; exit 1 ;; esac

umask 022
DIR=$(mktemp -d); trap 'rm -rf "$DIR"' EXIT
git clone --depth 1 --branch "${CERT_BRANCH:-develop}" https://github.com/Mbekerman/SIENGE.git "$DIR/SIENGE"

# O navegador chama o serviço direto (o login é conferido em cada pedido); a política da organização bloqueia allUsers,
# então --no-invoker-iam-check, como no erp-leitor-dev. Sem instância de pé: o envio é raro.
gcloud run deploy "$NOME-dev" --source "$DIR/SIENGE/servicos/certificados" --region "$R" \
  --service-account "$SA" --no-invoker-iam-check \
  --min-instances 0 --max-instances 1 --memory 256Mi --cpu 1 --timeout 60 --concurrency 5 \
  --set-env-vars "^|^SUPABASE_URL=$SUPABASE_URL|SUPABASE_KEY=$SUPABASE_KEY|ORIGENS=$ORIGENS|PROJETO=$P|REGIAO=$R"

URL=$(gcloud run services describe "$NOME-dev" --region "$R" --format='value(status.url)')
curl -fsS "$URL/saude" && echo
gcloud run services update erp-web-dev --region "$R" --update-env-vars "CERTIFICADOS_URL=$URL"
echo
echo "Pronto. Serviço: $URL"
echo "Abra a tela Empresas no ERP de dev, escolha a empresa e use Enviar certificado."
