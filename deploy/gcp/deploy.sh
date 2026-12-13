#!/usr/bin/env bash
# Envia o sigma-server para a VM criada pelo OpenTofu/Terraform no Google Cloud e
# o sobe como serviço systemd. Gera, na VM, o arquivo de teste determinístico — o
# MESMO conteúdo pode ser gerado localmente (veja o fim do script) para que o
# servidor local e o da nuvem sirvam um arquivo com o mesmo SHA-256.
#
# Uso:
#   ./deploy.sh
#   SIGMA_PASSWORD=outra ./deploy.sh
#   FILE_SIZE=83886080 ./deploy.sh
#
# Pré-requisitos: tofu/terraform já aplicado, chave SSH e o ambiente nix do
# projeto (para o cross-compile de Go).
set -euo pipefail

cd "$(dirname "$0")"
REPO_ROOT="$(cd ../.. && pwd)"

# ---- parâmetros ----
SIGMA_PASSWORD="${SIGMA_PASSWORD:-segredo}"
UDP_PORT="${UDP_PORT:-9000}"
DASH_PORT="${DASH_PORT:-8080}"
WINDOW="${WINDOW:-1024}"
FILE_NAME="${FILE_NAME:-teste.bin}"
FILE_SIZE="${FILE_SIZE:-83886080}"  # 80 MiB
FILE_SEED="${FILE_SEED:-sigma-rc2}" # semente do gerador determinístico
GOARCH_TARGET="${GOARCH_TARGET:-amd64}"
SSH_KEY="${SSH_KEY:-$HOME/.ssh/id_ed25519}"

SSH_OPTS=(-i "$SSH_KEY" -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 -o UserKnownHostsFile="$HOME/.ssh/known_hosts")

# ---- descobre IP e usuário ----
# VM criada à mão (sem tofu): passe SIGMA_IP (e SIGMA_SSH_USER). Caso contrário,
# lê do estado do tofu/terraform.
if [ -n "${SIGMA_IP:-}" ]; then
  IP="$SIGMA_IP"
  REMOTE_USER="${SIGMA_SSH_USER:-$USER}"
else
  TF=tofu
  command -v tofu >/dev/null 2>&1 || TF=terraform
  IP="$("$TF" output -raw server_ip)"
  REMOTE_USER="$("$TF" output -raw ssh_user)"
fi
REMOTE_DIR="/home/${REMOTE_USER}/sigma"
if [ -z "$IP" ]; then
  echo "erro: sem IP. Defina SIGMA_IP=<ip-externo> (VM manual) ou rode 'tofu apply'." >&2
  exit 1
fi
echo "VM na nuvem: ${REMOTE_USER}@${IP}"

# ---- cross-compile ----
echo "compilando sigma-server para linux/${GOARCH_TARGET}..."
BIN="$(mktemp -d)/sigma-server"
( cd "$REPO_ROOT" && nix develop path:. -c env GOOS=linux GOARCH="$GOARCH_TARGET" CGO_ENABLED=0 go build -o "$BIN" ./cmd/sigma-server )
echo "binário: $(du -h "$BIN" | cut -f1)"

gen_file_cmd="openssl enc -aes-256-ctr -pass pass:${FILE_SEED} -nosalt -in /dev/zero 2>/dev/null | head -c ${FILE_SIZE} > ${REMOTE_DIR}/shared/${FILE_NAME}"

echo "aguardando SSH em $IP..."
for _ in $(seq 1 60); do
  if ssh "${SSH_OPTS[@]}" "${REMOTE_USER}@${IP}" true 2>/dev/null; then break; fi
  sleep 5
done

ssh "${SSH_OPTS[@]}" "${REMOTE_USER}@${IP}" "mkdir -p ${REMOTE_DIR}/shared"
scp "${SSH_OPTS[@]}" "$BIN" "${REMOTE_USER}@${IP}:${REMOTE_DIR}/sigma-server"
ssh "${SSH_OPTS[@]}" "${REMOTE_USER}@${IP}" \
  "chmod +x ${REMOTE_DIR}/sigma-server; [ -f ${REMOTE_DIR}/shared/${FILE_NAME} ] || { echo 'gerando arquivo de teste...'; ${gen_file_cmd}; }; sha256sum ${REMOTE_DIR}/shared/${FILE_NAME}"

ssh "${SSH_OPTS[@]}" "${REMOTE_USER}@${IP}" "bash -s" <<REMOTE
set -e
umask 077
printf 'SIGMA_PASSWORD=%s\n' '${SIGMA_PASSWORD}' > ${REMOTE_DIR}/env
sudo tee /etc/systemd/system/sigma.service >/dev/null <<UNIT
[Unit]
Description=Sigma server
After=network-online.target
Wants=network-online.target

[Service]
User=${REMOTE_USER}
EnvironmentFile=${REMOTE_DIR}/env
ExecStart=${REMOTE_DIR}/sigma-server -bind :${UDP_PORT} -dir ${REMOTE_DIR}/shared -window ${WINDOW} -dashboard :${DASH_PORT}
Restart=on-failure

[Install]
WantedBy=multi-user.target
UNIT
sudo systemctl daemon-reload
sudo systemctl enable --now sigma.service
sleep 1
sudo systemctl --no-pager --lines=5 status sigma.service || true
REMOTE

echo
echo "=== pronto — servidor na nuvem no ar ==="
echo
echo "1) suba o SEGUNDO servidor na SUA máquina (outro terminal), com o mesmo arquivo:"
echo "   mkdir -p shared"
echo "   openssl enc -aes-256-ctr -pass pass:${FILE_SEED} -nosalt -in /dev/zero 2>/dev/null | head -c ${FILE_SIZE} > shared/${FILE_NAME}"
echo "   export SIGMA_PASSWORD='${SIGMA_PASSWORD}'"
echo "   bin/sigma-server -bind :${UDP_PORT} -dir shared -window ${WINDOW} -dashboard :${DASH_PORT}"
echo
echo "2) rode o cliente (escolhe o de menor RTT — deve ser o local):"
echo "   export SIGMA_PASSWORD='${SIGMA_PASSWORD}'"
echo "   bin/sigma-client -servers ${IP}:${UDP_PORT},127.0.0.1:${UDP_PORT} -pings 10 probe"
echo "   bin/sigma-client -servers ${IP}:${UDP_PORT},127.0.0.1:${UDP_PORT} -o downloads get ${FILE_NAME}"
echo "   # para medir o impacto, force a nuvem:"
echo "   bin/sigma-client -server ${IP}:${UDP_PORT} -o downloads get ${FILE_NAME}"
echo
echo "dashboard da nuvem: http://${IP}:${DASH_PORT}"
echo "logs:               ssh ${REMOTE_USER}@${IP} 'journalctl -u sigma -f'"
