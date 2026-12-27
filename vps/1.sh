#!/bin/bash
# Prepara uma VPS que ja tem outros servicos e instala o Hydra OS num usuario proprio.
# Uso: bash 1.sh DOMINIO [ENDERECO_DO_SUPORTE]
set -euo pipefail
DOMINIO="${1:-}"; SUPORTE="${2:-}"
[[ "$DOMINIO" =~ ^[a-z0-9.-]+\.[a-z]{2,}$ ]] || { echo "Informe o dominio"; exit 1; }
[[ -z "$SUPORTE" || "$SUPORTE" =~ ^https://[A-Za-z0-9./_-]+$ ]] || { echo "Endereco de suporte invalido"; exit 1; }
trap 'echo "PAROU na linha $LINENO. Nada do que ja existia foi alterado."' ERR
[ "$(id -u)" = 0 ] || { echo "Entre como root"; exit 1; }
if ss -ltn | grep -q ':3100 '; then echo "A porta 3100 ja esta em uso"; exit 1; fi
docker ps --format '{{.Names}} {{.Status}}' > /root/antes-hydra.txt
N=3107
id hydra >/dev/null 2>&1 || adduser --disabled-password --gecos "" hydra >/dev/null
command -v bwrap >/dev/null || { echo "Falta o pacote bubblewrap"; exit 1; }
if [ "$(id -u hydra)" != "$N" ]; then
  if getent passwd $N >/dev/null || getent group $N >/dev/null; then echo "Numero $N ocupado"; exit 1; fi
  loginctl disable-linger hydra; loginctl terminate-user hydra 2>/dev/null || true
  for i in 1 2 3 4 5 6 7 8 9 10; do pgrep -u hydra >/dev/null || break; sleep 1; done
  groupmod -g $N hydra; usermod -u $N -g $N hydra; chown -R hydra:hydra /home/hydra
fi
loginctl enable-linger hydra
for i in 1 2 3 4 5 6 7 8 9 10; do [ -S /run/user/$N/bus ] && break; sleep 1; done
cat > /root/como-hydra.sh <<'FIM'
#!/bin/bash
R=/run/user/$(id -u hydra)
exec sudo -u hydra -H env XDG_RUNTIME_DIR=$R DBUS_SESSION_BUS_ADDRESS=unix:path=$R/bus PATH=/home/hydra/.local/bin:/home/hydra/node/bin:/usr/local/bin:/usr/bin:/bin bash -c "cd ~ && $1"
FIM
chmod 700 /root/como-hydra.sh
/root/como-hydra.sh 'systemctl --user list-units --no-pager >/dev/null && echo "1. usuario ok"'
/root/como-hydra.sh 'set -e
if [ ! -x node/bin/node ]; then
  U=https://nodejs.org/dist/latest-v24.x
  curl -fsSL $U/SHASUMS256.txt -o soma.txt
  F=$(grep -o "node-v.*-linux-x64.tar.xz" soma.txt)
  curl -fsSLO $U/$F
  grep " $F\$" soma.txt | sha256sum -c --quiet
  mkdir -p node; tar -xJf $F -C node --strip-components=1; rm $F soma.txt
fi
echo "2. node $(node -v)"'
if ! /root/como-hydra.sh 'bwrap --unshare-user --ro-bind / / true' 2>/dev/null; then
  cat > /etc/apparmor.d/hydraos-bwrap <<'FIM'
abi <abi/4.0>,
include <tunables/global>
profile hydraos-bwrap /usr/bin/bwrap flags=(unconfined) {
  userns,
}
FIM
  apparmor_parser -r /etc/apparmor.d/hydraos-bwrap
fi
/root/como-hydra.sh 'bwrap --unshare-user --ro-bind / / true && echo "3. isolamento ok"'
D=/home/hydra/.hydraos
install -d -o hydra -g hydra -m 700 $D $D/instances $D/instances/default
if [ ! -f $D/instances/default/.env ]; then
  cat > $D/instances/default/.env <<FIM
HYDRAOS_PUBLIC_URL=https://$DOMINIO
HYDRAOS_AUTH_BASE_URL_MODE=explicit
TRUST_PROXY=loopback
FIM
  [ -z "$SUPORTE" ] || echo "HYDRAOS_SUPPORT_URL=\"$SUPORTE\"" >> $D/instances/default/.env
fi
chown hydra:hydra $D/instances/default/.env; chmod 600 $D/instances/default/.env
echo "4. configuracao ok"
[ "${SO_PREPARAR:-}" = 1 ] && exit 0
/root/como-hydra.sh 'curl -fsSL https://github.com/fullstekdev-maker/hydraosreleases/releases/latest/download/install.sh -o install.sh'
touch /root/hydra-install.log; chmod 600 /root/hydra-install.log
L=append:/root/hydra-install.log
systemd-run --quiet --unit=hydra-install -p Nice=15 -p IOSchedulingClass=idle -p MemoryMax=3500M -p StandardOutput=$L -p StandardError=$L /root/como-hydra.sh 'bash install.sh --vps'
echo "5. instalacao comecou"
T=$(docker ps --format '{{.Names}} {{.Image}}' | grep -i traefik | head -1 | cut -d' ' -f1 || true)
[ -n "$T" ] || { echo "TERMINOU (sem Traefik)"; exit 0; }
docker inspect "$T" --format '{{.Config.Image}}'
docker inspect "$T" --format '{{json .Args}}' | tr ',' '\n' | grep -i -E 'entrypoints|resolver|providers' | grep -v -i email || true
echo "TERMINOU"
