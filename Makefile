# Thin wrappers around docker compose. Nothing here is required -- every target
# is one or two commands you could type -- but `make verify` in particular is
# worth using, because a shim that silently falls through to the unfiltered
# binary looks exactly like a working container.

COMPOSE  ?= docker compose
IMAGE    ?= damyr/hermes-docker:latest
# Upstream tag every target builds on. CI overrides it with the git tag on a
# release; locally there is rarely a reason to change it.
BASE_TAG ?= latest
export HERMES_BASE_TAG = $(BASE_TAG)

.DEFAULT_GOAL := help
.PHONY: help pull build up down restart logs shell webapp verify data-dir base-digest rtk-digest lint

help: ## Show this help
	@grep -hE '^[a-z-]+:.*?## ' $(MAKEFILE_LIST) \
	  | awk 'BEGIN{FS=":.*?## "}{printf "  \033[36m%-14s\033[0m %s\n", $$1, $$2}'

pull: ## Pull the published image (HERMES_IMAGE in .env)
	$(COMPOSE) pull

build: ## Build the image locally
	$(COMPOSE) build

up: data-dir ## Build if needed and start the stack
	$(COMPOSE) up -d --remove-orphans

down: ## Stop the stack
	$(COMPOSE) down

restart: ## Restart the container
	$(COMPOSE) restart

logs: ## Follow container logs
	$(COMPOSE) logs -f --tail=100

shell: ## Root shell in the running container
	$(COMPOSE) exec hermes bash

# Hermes v1.0.0 moved the web UI into the gateway: it is configured in the
# agent's own config.yaml, not by environment, so compose cannot set it. Run
# once per data volume (idempotent). The values must match compose.yaml (the
# container side of the port mapping) and scripts/healthcheck.sh.
webapp: ## Serve the web UI from the gateway on 0.0.0.0:9119 (Hermes >= v1.0.0)
	$(COMPOSE) exec -u hermes hermes hermes config set webapp.host 0.0.0.0
	$(COMPOSE) exec -u hermes hermes hermes config set webapp.port 9119
	$(COMPOSE) exec -u hermes hermes hermes config set webapp.enabled true
	$(COMPOSE) restart

data-dir: ## Create the data volume with the ownership the image expects
	@mkdir -p $${HERMES_DATA_DIR:-./data}
	@chown -R 10000:10000 $${HERMES_DATA_DIR:-./data} 2>/dev/null \
	  || echo "note: could not chown data dir, re-run with sudo if the agent cannot write"
	@chmod 0750 $${HERMES_DATA_DIR:-./data}

verify: ## Smoke-test rtk and the shims inside the built image
	@echo "== rtk present and pinned =="
	@docker run --rm --entrypoint rtk $(IMAGE) --version
	@echo "== shims resolve ahead of the real binaries =="
	@docker run --rm --entrypoint sh $(IMAGE) -c 'command -v git; command -v docker' \
	  | grep -q '^/opt/hermes/bin/' \
	    && echo "OK: shims are first on PATH" \
	    || { echo "FAIL: shims are not on PATH"; exit 1; }
	@echo "== no image-level ENV was baked in =="
	@docker run --rm --entrypoint sh $(IMAGE) -c 'echo "$$RTK_TELEMETRY_DISABLED"' \
	  | grep -q . \
	    && { echo "FAIL: image bakes runtime env; it belongs in compose.yaml"; exit 1; } \
	    || echo "OK: runtime env comes from the run phase only"
	@echo "== shim produces filtered output, not an error =="
	@docker run --rm --entrypoint sh $(IMAGE) -c 'cd /tmp && git init -q r && cd r && git status' >/dev/null \
	    && echo "OK: shimmed git works" \
	    || { echo "FAIL: shimmed git broke"; exit 1; }
	@echo "== kill switch falls back to the real binary =="
	@docker run --rm -e RTK_SHIM_DISABLED=1 --entrypoint sh $(IMAGE) -c 'git --version' >/dev/null \
	    && echo "OK: RTK_SHIM_DISABLED bypasses the shim" \
	    || { echo "FAIL: kill switch broken"; exit 1; }
	@echo "== no setuid binaries remain =="
	@test -z "$$(docker run --rm --entrypoint sh $(IMAGE) -c 'find / -xdev -type f -perm /6000 2>/dev/null')" \
	    && echo "OK: no setuid/setgid binaries" \
	    || { echo "FAIL: setuid binaries present"; exit 1; }
	@echo "== extra system package: libopus0 =="
	@docker run --rm --entrypoint sh $(IMAGE) -c 'ldconfig -p 2>/dev/null | grep -q libopus.so.0' \
	    && echo "OK: libopus present" \
	    || { echo "FAIL: libopus0 missing; the apt-get step in the Dockerfile did not run"; exit 1; }
	@echo "== extra Python packages import in the agent venv =="
	@docker run --rm --entrypoint /opt/hermes/.venv/bin/python $(IMAGE) -c 'import ddgs, faster_whisper, edge_tts' \
	    && echo "OK: ddgs, faster-whisper and edge-tts import" \
	    || { echo "FAIL: an extra Python package is broken; check HERMES_EXTRA_PYTHON_PACKAGES in the Dockerfile"; exit 1; }

base-digest: ## Resolve an upstream tag to its digest (BASE_TAG=latest)
	@curl -sS https://hub.docker.com/v2/repositories/nousresearch/hermes-agent/tags/$(BASE_TAG) \
	  | python3 -c 'import sys,json; d=json.load(sys.stdin); \
	      sys.exit("no such upstream tag: $(BASE_TAG)") if "digest" not in d \
	      else print(d["digest"], "pushed", d["last_updated"])'

rtk-digest: ## Print the checksums of the latest rtk release
	@curl -sSL https://api.github.com/repos/rtk-ai/rtk/releases/latest \
	  | python3 -c 'import sys,json; print(json.load(sys.stdin)["tag_name"])'
	@curl -sSL https://github.com/rtk-ai/rtk/releases/latest/download/checksums.txt

lint: ## Validate the compose file and shell scripts
	$(COMPOSE) config --quiet && echo "compose: OK"
	@command -v shellcheck >/dev/null && shellcheck scripts/*.sh || echo "shellcheck not installed, skipped"
