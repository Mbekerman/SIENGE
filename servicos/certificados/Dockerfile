# erp-certificados no Cloud Run (projeto bkm-erp). Contexto do build: servicos/certificados.
# Mesma imagem do leitor (node:22-alpine fixada pelo digest) e o openssl, para abrir o .pfx (o Node não lê PKCS#12).
# Sem dependências de npm.
FROM node:22-alpine@sha256:1314fb30ec37592d5845e5a160d522c0e680972aa534549940b8d73bde88481a
RUN apk add --no-cache openssl
WORKDIR /app
COPY logica.ts servidor.ts ./
USER node
ENV NODE_ENV=production PORT=8080
EXPOSE 8080
CMD ["node", "--experimental-strip-types", "--disable-warning=ExperimentalWarning", "servidor.ts"]
