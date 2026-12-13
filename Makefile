# Sigma Protocol — atalhos para build, execução e testes.
# Rode `make` (ou `make help`) para ver os alvos. Sobrescreva qualquer
# parâmetro na linha de comando, ex.:
#   make downloadFile FILE=foto.png
#   make server BIND=:9000 WINDOW=512
#   make probe SERVERS=1.2.3.4:9000,127.0.0.1:9000

# ------------------------------------------------------------------ parâmetros
# Sobrescreva na linha de comando, ex.: make downloadFile FILE=foto.png
#   PASSWORD  senha (vai para SIGMA_PASSWORD)      DASH     endereço do dashboard (vazio desliga)
#   BIND      endereço de escuta do servidor       PINGS    PINGs por servidor no probe
#   SERVER    servidor do cliente (um só)           SIZE     tamanho do arquivo de teste
#   SERVERS   lista de servidores (mini-CDN)        RTO      timeout de retransmissão (ex.: 200ms)
#   DIR       diretório de arquivos do servidor     LOSS     simulação de perda (ex.: 0.05)
#   OUT       destino dos downloads                 DELAY    simulação de atraso (ex.: 50ms)
#   WINDOW    janela de transmissão (blocos)        CLOUD    IP do servidor na nuvem (GCP)
#   FILE      nome do arquivo (download/geração)    SSH_USER usuário SSH da VM
#   SRC       arquivo a enviar (upload)             RESULTS  saída dos CSVs dos cenários
PASSWORD ?= segredo
BIND     ?= 127.0.0.1:9000
SERVER   ?= 127.0.0.1:9000
SERVERS  ?= 127.0.0.1:9000
DIR      ?= shared
OUT      ?= downloads
WINDOW   ?= 1024
FILE     ?= teste.bin
SRC      ?= $(DIR)/$(FILE)
DASH     ?= :8080
PINGS    ?= 10
SIZE     ?= 83886080
RTO      ?=
LOSS     ?=
DELAY    ?=
CLOUD    ?= 136.66.39.190
SSH_USER ?= pedroalves
RESULTS  ?= results

# ------------------------------------------------------------------ internos
NIX        := nix develop path:. -c
SERVER_BIN := bin/sigma-server
CLIENT_BIN := bin/sigma-client
export SIGMA_PASSWORD := $(PASSWORD)

# flags opcionais (só entram se o parâmetro foi definido)
RTO_FLAG   := $(if $(RTO),-rto $(RTO),)
LOSS_FLAG  := $(if $(LOSS),-sim-loss $(LOSS),)
DELAY_FLAG := $(if $(DELAY),-sim-delay $(DELAY),)
DASH_FLAG  := $(if $(DASH),-dashboard $(DASH),)

SHELL := bash
.ONESHELL:
.SILENT:
.DEFAULT_GOAL := help

.PHONY: help build init server dashboard list sendFile downloadFile probe \
        mini-cdn test-file cloud-probe cloud-download deploy \
        scenario1 scenario2 scenario3 scenario4 perf window-compare \
        test vet lint race fuzz check report stop clean

help: ## mostra esta ajuda
	@echo "Sigma Protocol — alvos disponíveis:"
	@echo
	@grep -E '^[a-zA-Z0-9_-]+:.*?## .*$$' $(MAKEFILE_LIST) \
	  | awk 'BEGIN{FS=":.*?## "}{printf "  \033[36m%-15s\033[0m %s\n", $$1, $$2}'
	@echo
	@echo "Parâmetros (sobrescreva com VAR=valor): PASSWORD BIND SERVER SERVERS"
	@echo "  DIR OUT WINDOW FILE SRC DASH PINGS SIZE RTO LOSS DELAY CLOUD."

# --------------------------------------------------------------- build / setup
build: ## compila os binários (bin/sigma-server, bin/sigma-client)
	$(NIX) go build -o bin/ ./cmd/...

test-file: ## cria um arquivo de teste em $(DIR)/$(FILE) (SIZE bytes)
	mkdir -p $(DIR)
	if [ ! -f "$(DIR)/$(FILE)" ]; then
	  echo "gerando $(DIR)/$(FILE) ($(SIZE) bytes)..."
	  head -c $(SIZE) /dev/urandom > "$(DIR)/$(FILE)"
	fi
	echo "arquivo pronto: $(DIR)/$(FILE)"

init: build test-file ## build + arquivo de teste + sobe o servidor (use os alvos do cliente em outro terminal)
	echo "Servidor em $(BIND) | dir=$(DIR) | dashboard=http://localhost$(DASH)"
	echo "Em outro terminal: make list | make downloadFile | make sendFile"
	$(SERVER_BIN) -bind $(BIND) -dir $(DIR) -window $(WINDOW) $(DASH_FLAG) -v

# --------------------------------------------------------------------- servidor
server: build ## sobe um servidor (foreground) com dashboard
	echo "Servidor em $(BIND) | dashboard=http://localhost$(DASH)"
	$(SERVER_BIN) -bind $(BIND) -dir $(DIR) -window $(WINDOW) $(DASH_FLAG) $(LOSS_FLAG) $(DELAY_FLAG) -v

dashboard: server ## alias de 'server' (o servidor já expõe o dashboard em $(DASH))

# ----------------------------------------------------------------------- cliente
list: build ## lista os arquivos do servidor ($(SERVER))
	$(CLIENT_BIN) -server $(SERVER) list

downloadFile: build ## baixa $(FILE) do servidor para $(OUT)
	mkdir -p $(OUT)
	rm -f "$(OUT)/$(FILE)"
	$(CLIENT_BIN) -server $(SERVER) -o $(OUT) -window $(WINDOW) $(RTO_FLAG) $(LOSS_FLAG) $(DELAY_FLAG) get $(FILE)

sendFile: build ## envia $(SRC) para o servidor
	$(CLIENT_BIN) -server $(SERVER) -window $(WINDOW) $(RTO_FLAG) $(LOSS_FLAG) $(DELAY_FLAG) put $(SRC)

probe: build ## mede o RTT dos servidores em $(SERVERS) e mostra a escolha (mini-CDN)
	$(CLIENT_BIN) -servers $(SERVERS) -pings $(PINGS) probe

# ------------------------------------------------------------------- mini-CDN local
mini-cdn: build test-file ## sobe 2 servidores locais (9000 perto, 9001 +40ms), roda o probe e deixa no ar
	echo "subindo servidor A (127.0.0.1:9000) e B (127.0.0.1:9001, +40ms de atraso)..."
	$(SERVER_BIN) -bind 127.0.0.1:9000 -dir $(DIR) -window $(WINDOW) -dashboard :8080 & P1=$$!
	$(SERVER_BIN) -bind 127.0.0.1:9001 -dir $(DIR) -window $(WINDOW) -dashboard :8081 -sim-delay 40ms & P2=$$!
	trap 'kill $$P1 $$P2 2>/dev/null || true' EXIT INT TERM
	sleep 1
	$(CLIENT_BIN) -servers 127.0.0.1:9000,127.0.0.1:9001 -pings $(PINGS) probe
	echo
	echo "servidores no ar: A=http://localhost:8080  B=http://localhost:8081  (Ctrl-C para encerrar)"
	wait

# ------------------------------------------------------------------------- nuvem
cloud-probe: build ## probe comparando a nuvem ($(CLOUD)) com um servidor local
	$(CLIENT_BIN) -servers $(CLOUD):9000,127.0.0.1:9000 -pings $(PINGS) probe

cloud-download: build ## baixa $(FILE) direto do servidor na nuvem ($(CLOUD))
	mkdir -p $(OUT)
	rm -f "$(OUT)/$(FILE)"
	$(CLIENT_BIN) -server $(CLOUD):9000 -o $(OUT) -window $(WINDOW) get $(FILE)

deploy: ## (re)implanta o servidor na VM da nuvem via SSH (deploy/gcp/deploy.sh)
	cd deploy/gcp && SIGMA_IP=$(CLOUD) SIGMA_SSH_USER=$(SSH_USER) SIGMA_PASSWORD=$(PASSWORD) ./deploy.sh

# ---------------------------------------------------- cenários de desempenho (§6)
# RTT nominal = 2x sim-delay; perda aplicada nos dois sentidos. CSV em $(RESULTS).
define run_scenario
	mkdir -p $(OUT) $(RESULTS)
	rm -f "$(OUT)/$(FILE)"
	$(SERVER_BIN) -bind 127.0.0.1:9000 -dir $(DIR) -window $(WINDOW) -rto 200ms $(1) & SRV=$$!
	trap 'kill $$SRV 2>/dev/null || true' EXIT INT TERM
	sleep 1
	$(CLIENT_BIN) -server 127.0.0.1:9000 -o $(OUT) -window $(WINDOW) -rto 200ms $(1) -csv $(RESULTS)/$(2).csv get $(FILE); rc=$$?
	kill $$SRV 2>/dev/null || true
	wait $$SRV 2>/dev/null || true
	exit $$rc
endef

scenario1: build test-file ## cenário C1: RTT 25ms, 0% perda (80 MiB)
	$(call run_scenario,-sim-delay 12.5ms,c1)

scenario2: build test-file ## cenário C2: RTT 100ms, 0% perda
	$(call run_scenario,-sim-delay 50ms,c2)

scenario3: build test-file ## cenário C3: RTT 100ms, 5% perda
	$(call run_scenario,-sim-delay 50ms -sim-loss 0.05,c3)

scenario4: build test-file ## cenário C4: RTT 400ms, 5% perda
	$(call run_scenario,-sim-delay 200ms -sim-loss 0.05,c4)

perf: scenario1 scenario2 scenario3 scenario4 ## roda os 4 cenários de desempenho em sequência
	echo "CSVs em $(RESULTS)/"

window-compare: build test-file ## compara stop-and-wait (janela 1) vs. janela deslizante (1024) no mesmo cenário
	mkdir -p $(OUT) $(RESULTS)
	$(SERVER_BIN) -bind 127.0.0.1:9000 -dir $(DIR) -window 1024 -rto 200ms -sim-delay 50ms & SRV=$$!
	trap 'kill $$SRV 2>/dev/null || true' EXIT INT TERM
	sleep 1
	echo "--- janela 1 (stop-and-wait) ---"
	rm -f "$(OUT)/$(FILE)"
	$(CLIENT_BIN) -server 127.0.0.1:9000 -o $(OUT) -window 1 -rto 200ms -sim-delay 50ms -csv $(RESULTS)/sw.csv get $(FILE)
	echo "--- janela 1024 (deslizante) ---"
	rm -f "$(OUT)/$(FILE)"
	$(CLIENT_BIN) -server 127.0.0.1:9000 -o $(OUT) -window 1024 -rto 200ms -sim-delay 50ms -csv $(RESULTS)/sr.csv get $(FILE); rc=$$?
	kill $$SRV 2>/dev/null || true
	wait $$SRV 2>/dev/null || true
	exit $$rc

# ----------------------------------------------------------- testes automatizados
test: ## roda a suíte de testes (go test ./...)
	$(NIX) go test ./...

vet: ## análise estática (go vet ./...)
	$(NIX) go vet ./...

lint: ## linter adicional (staticcheck ./...)
	$(NIX) staticcheck ./...

race: ## testes com detector de corrida (precisa de cgo)
	$(NIX) go test -race ./...

fuzz: ## fuzz do decodificador de cabeçalho (30s)
	$(NIX) go test -run='^$$' -fuzz=FuzzDecode -fuzztime=30s ./internal/wire/

check: test vet ## test + vet

# -------------------------------------------------------------- relatório / limpeza
report: ## compila o relatório (article/main.pdf)
	$(NIX) make -C article

stop: ## encerra servidores sigma em execução nesta máquina
	-pkill -f '$(SERVER_BIN)' 2>/dev/null || true
	echo "servidores encerrados (se havia algum)."

clean: ## remove binários, downloads e resultados dos cenários
	rm -rf bin $(OUT) $(RESULTS)
	echo "limpo."
