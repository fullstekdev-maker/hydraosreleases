#!/bin/bash
# Publica o Hydra OS no Traefik que ja existe, sem reinicia-lo, e gera o convite do administrador.
# Uso: bash 2.sh DOMINIO
set -uo pipefail
DOMINIO="${1:-}"; B="${HYDRA_BASE:-/root}"; ENV_ARQ="${HYDRA_ENV:-/home/hydra/.hydraos/instances/default/.env}"; LOG=$B/hydra-install.log
[[ "$DOMINIO" =~ ^[a-z0-9.-]+\.[a-z]{2,}$ ]] || { echo "Informe o dominio"; exit 1; }
para() { echo "PAROU: $*"; exit 1; }
sem_convite() { sed -E 's#/invite/[A-Za-z0-9_-]+#/invite/(oculto)#g'; }

case "$(systemctl is-active hydra-install 2>/dev/null)" in active|activating)
  echo "AINDA INSTALANDO. Espere 5 minutos e rode de novo."; tail -1 "$LOG" | sem_convite | cut -c1-160; exit 0;; esac
if ! grep -q "Installation complete" "$LOG"; then tail -8 "$LOG" | sem_convite | cut -c1-300; para "a instalacao nao terminou"; fi
echo "1. instalacao concluida"

if ! grep -q '^HYDRAOS_BIND=' "$ENV_ARQ"; then echo 'HYDRAOS_BIND=loopback' >> "$ENV_ARQ"; fi
systemctl set-property "user-$(id -u hydra).slice" MemoryMax=4G
$B/como-hydra.sh 'systemctl --user restart hydraos' || para "o servico nao reiniciou"
for i in $(seq 1 40); do curl -s -m 3 http://127.0.0.1:3100/api/health | grep -q '"status":"ok"' && break; sleep 3; done
curl -s -m 5 http://127.0.0.1:3100/api/health | grep -q '"status":"ok"' || para "o Hydra OS nao respondeu"
ss -ltn | grep ':3100 ' | grep -qv '127.0.0.1:3100' && para "a porta 3100 ainda esta aberta para fora"
echo "2. Hydra OS no ar, so por dentro do servidor"

T=$(docker ps --format '{{.Names}} {{.Image}}' | grep -i traefik | head -1 | cut -d' ' -f1)
[ -n "$T" ] || para "Traefik nao encontrado"
[ "$(docker inspect "$T" --format '{{.HostConfig.NetworkMode}}')" = host ] || para "o Traefik nao usa a rede do servidor"
docker inspect "$T" --format '{{json .HostConfig.ExtraHosts}}' | grep -q host.docker.internal && para "o Traefik usa host.docker.internal"
ARGS=$(docker inspect "$T" --format '{{json .Args}} {{json .Config.Env}}')
ENTRADA=$(echo "$ARGS" | grep -o -i -E 'entrypoints[._][a-z0-9-]+[._]address=[^",]*:443"' | sed -E 's/^[^._]*[._]([^._]+).*/\1/' | sort -u)
CERT=$(echo "$ARGS" | grep -o -i -E 'certificatesresolvers[._][a-z0-9-]+' | sed -E 's/^[^._]*[._]//' | sort -u)
[ "$(echo "$ENTRADA" | grep -c .)" = 1 ] && [ "$(echo "$CERT" | grep -c .)" = 1 ] || para "nomes do Traefik: entrada=[$ENTRADA] certificado=[$CERT]"
echo "3. Traefik: entrada $ENTRADA, certificado $CERT"

if docker inspect hydra-rota >/dev/null 2>&1; then docker rm -f hydra-rota >/dev/null; fi
docker run -d --name hydra-rota --restart unless-stopped --network host --memory 16m --read-only --cap-drop ALL \
  --security-opt no-new-privileges --user 65534:65534 \
  --label traefik.enable=true \
  --label "traefik.http.routers.hydra-os.rule=Host(\`$DOMINIO\`)" \
  --label "traefik.http.routers.hydra-os.entrypoints=$ENTRADA" \
  --label traefik.http.routers.hydra-os.tls=true \
  --label "traefik.http.routers.hydra-os.tls.certresolver=$CERT" \
  --label traefik.http.routers.hydra-os.service=hydra-os \
  --label traefik.http.services.hydra-os.loadbalancer.server.port=3100 \
  busybox:1.37.0 sleep infinity >/dev/null || para "nao criou o container da rota"
OK=0; for i in $(seq 1 30); do curl -s -m 5 "https://$DOMINIO/api/health" | grep -q '"status":"ok"' && { OK=1; break; }; sleep 4; done

echo "4. servicos que ja existiam:"
RUIM=0; while read -r NOME _; do [ -n "$NOME" ] || continue
  E=$(docker inspect "$NOME" --format '{{.State.Status}}' 2>/dev/null || echo sumiu)
  [ "$E" = running ] || { echo "   $NOME: $E"; RUIM=1; }
done < "$B/antes-hydra.txt"; [ $RUIM = 0 ] && echo "   todos rodando"

if [ $OK = 0 ]; then
  echo "resposta: $(curl -sk -m 5 -o /dev/null -w '%{http_code}' "https://$DOMINIO/api/health")"
  docker logs --since 5m "$T" 2>&1 | grep -i -E 'hydra|error' | tail -5 | cut -c1-300; para "o endereco HTTPS nao respondeu"
fi
echo "5. https://$DOMINIO no ar, versao $(curl -s -m 5 "https://$DOMINIO/api/health" | grep -o '"version":"[^"]*"' | cut -d'"' -f4)"
echo "CONVITE (so para o dono, da controle total):"
$B/como-hydra.sh 'hydraos auth bootstrap-ceo' 2>&1 | grep -o -E "https://[^ ]*/invite/[A-Za-z0-9_-]+|already has an admin.*"
echo "TERMINOU"
