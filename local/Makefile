SHELL := /bin/bash

.PHONY: infra dev dev-host grafana ts-dev go-dev down nuke logs logs-ts logs-go logs-svc ps

# Colorize log lines by level: ERROR=red, WARN=yellow, INFO=cyan, DEBUG=dim
_clr = awk '{if(/ERROR|error/)printf"\033[1;31m%s\033[0m\n",$$0;else if(/WARN|warn/)printf"\033[1;33m%s\033[0m\n",$$0;else if(/"level":"INFO"|"level":"info"/)printf"\033[36m%s\033[0m\n",$$0;else if(/DEBUG|debug/)printf"\033[2m%s\033[0m\n",$$0;else print;fflush()}'
_hdr = @printf '\033[1;34m━━ %s ━━\033[0m\n'

infra:
	docker compose up -d postgres redis nats

dev:
	docker compose --profile mocks up -d --build postgres redis nats api-docs-portal auth-service fleet-service notification-service tracking-service dispatch-service
	docker compose --profile mocks up -d --force-recreate kong

dev-host:
	docker compose up -d postgres redis nats api-docs-portal
	sed 's#http://\([a-z]*-service\|grafana\):#http://host.docker.internal:#' ../manifests/platform/base/kong/kong.yml > .kong.host.yml
	KONG_CONFIG_PATH=./.kong.host.yml docker compose up -d --force-recreate kong

grafana:
	docker compose --profile grafana up -d postgres loki promtail grafana

ts-dev:
	mkdir -p .logs/truckmoov-services-ts
	cd ../../truckmoov-services-ts && pnpm dev 2>&1 | tee ../truckmoov-gitops/local/.logs/truckmoov-services-ts/dev.log

go-dev:
	mkdir -p .logs/truckmoov-services-go
	cd ../../truckmoov-services-go && make dev 2>&1 | tee ../truckmoov-gitops/local/.logs/truckmoov-services-go/dev.log

down:
	docker compose down

nuke:
	docker compose down -v

logs:
	$(_hdr) "infra containers (health checks filtered)"
	docker compose logs -f --tail=100 --ansi always 2>&1 \
		| grep -v '"path":"/[a-z]*/health"' \
		| grep -v '"path":"/health"' \
		| $(_clr)

logs-ts:
	@if [ -f .logs/truckmoov-services-ts/dev.log ]; then \
		printf '\033[1;34m━━ truckmoov-services-ts ━━\033[0m\n'; \
		tail -f .logs/truckmoov-services-ts/dev.log | $(_clr); \
	else \
		printf '\033[1;33mNo TS logs found. Run \033[1;37mmake ts-dev\033[1;33m in another terminal first.\033[0m\n'; \
	fi

logs-go:
	@if [ -f .logs/truckmoov-services-go/dev.log ]; then \
		printf '\033[1;34m━━ truckmoov-services-go ━━\033[0m\n'; \
		tail -f .logs/truckmoov-services-go/dev.log | $(_clr); \
	else \
		printf '\033[1;33mNo Go logs found. Run \033[1;37mmake go-dev\033[1;33m in another terminal first.\033[0m\n'; \
	fi

SVC ?= kong
logs-svc:
	$(_hdr) "$(SVC)"
	docker compose logs -f --tail=100 --ansi always $(SVC) 2>&1 | $(_clr)

ps:
	docker compose ps
