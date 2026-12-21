# Helper Makefile to group scripts for development

MAKEFLAGS += --warn-undefined-variables
SHELL := /bin/sh
.SHELLFLAGS := -ec
PROJECT_DIR := $(abspath $(dir $(MAKEFILE_LIST)))
DOCKER_IMAGE := matejkosiarcik/azlint:dev
DOCKER_ARCHS := amd64 arm64
cached = $(eval $(1) := $(2))$(value $(1))
NPM_COMPONENTS = $(call cached,NPM_COMPONENTS,$(shell find '.' -type f -name 'package-lock.json' -not \( -path '*/bundle/*' -or -path '*/cargo/*' -or -path '*/gitman-repos/*' -or -path '*/go/*' -or -path '*/node_modules/*' -or -path '*/python-vendor/*' -or -path '*/target/*' -or -path '*/vendor/*' -or -path '*/venv/*' \) -exec dirname {} \; | LC_ALL=C sort -u | base64 | tr -d '\n'))
PYTHON_COMPONENTS = $(call cached,PYTHON_COMPONENTS,$(shell find '.' -type f -name 'requirements.txt' -not \( -path '*/bundle/*' -or -path '*/cargo/*' -or -path '*/gitman-repos/*' -or -path '*/go/*' -or -path '*/node_modules/*' -or -path '*/python-vendor/*' -or -path '*/target/*' -or -path '*/vendor/*' -or -path '*/venv/*' \) -exec dirname {} \; | LC_ALL=C sort -u | base64 | tr -d '\n'))

# Define portable datetime format
define_log_function := log_timestamp() { date_supports_milliseconds="$$(date '+%3N')"; case "$${date_supports_milliseconds}" in [0-9][0-9][0-9]) milliseconds_format='%3N' ;; *) milliseconds_format='000' ;; esac; date "+%Y-%m-%dT%H:%M:%S.$${milliseconds_format}Z"; }; log() { log_level="$$1"; shift; log_timestamp="$$(log_timestamp)"; printf '%s\n' "$${*}" | while IFS= read -r log_message || [ -n "$${log_message}" ]; do printf '%s [%s]: %s\n' "$${log_timestamp}" "$$log_level" "$${log_message}"; done >&2; }

# TODO: Remove workaround with python3.14 after version compatibility - https://github.com/google/re2/issues/647
PYTHON ?= $(shell command -v python3.14 2>/dev/null || command -v python3)

.POSIX:
.SILENT:

.DEFAULT: all
.PHONY: all
all: clean bootstrap build test run-lint run-fmt docker-build docker-lint docker-fmt docker-build-multiplatform docker-lint-multiplatform
	$(define_log_function); log INFO 'All development tasks completed successfully'
	printf '\n'

.PHONY: bootstrap
bootstrap:
	# Check if there is an active virtualenv and abort
	$(define_log_function); \
	if [ -n "$${VIRTUAL_ENV+x}" ]; then \
		log ERROR 'There is an active Python virtualenv. Run "deactivate" and try again.'; \
		exit 1; \
	fi

	$(define_log_function); log INFO 'Installing dependencies (native)'

	mkdir -p './linters/bin'

	# NOTE: Shouldn't run in parallel, because it can collide when creating the same temporary cache directory
	printf '%s' "$(NPM_COMPONENTS)" | base64 -d | while IFS= read -r component; do \
		npm ci --prefix "$(PROJECT_DIR)/$${component}" --no-audit --no-fund --no-progress --no-save --loglevel=error <'/dev/null' && \
	true; done

	# Python dependencies
	printf '%s' "$(PYTHON_COMPONENTS)" | base64 -d | while IFS= read -r component; do \
		cd "$(PROJECT_DIR)/$${component}" && \
		rm -rf './venv' && \
		$(PYTHON) -m venv './venv' && \
		PATH="$${PWD}/venv/bin:$${PATH}" \
		PIP_DISABLE_PIP_VERSION_CHECK='1' \
		PYTHONDONTWRITEBYTECODE='1' \
			python3 -m pip install --quiet --no-compile --require-hashes --requirement './requirements.txt' <'/dev/null' && \
	true; done

	rm -rf "$(PROJECT_DIR)/venv"
	$(PYTHON) -m venv "$(PROJECT_DIR)/venv"
	PATH="$(PROJECT_DIR)/venv/bin:$${PATH}" \
	PYTHONPATH="$(PROJECT_DIR)/linters/python-vendor" \
	PIP_DISABLE_PIP_VERSION_CHECK='1' \
	PYTHONDONTWRITEBYTECODE='1' \
		python3 -m pip install --quiet --no-compile --require-hashes --requirement './linters/requirements.txt' --target './linters/python-vendor' <'/dev/null'

	find './linters/gitman-repos' -mindepth 1 -maxdepth 1 -type d -print0 | \
		PATH="$(PROJECT_DIR)/build-dependencies/gitman/venv/bin:$${PATH}" xargs -0 -n1 -P0 gitman install --quiet --force --root
	sh './utils/apply-git-patches.sh' './linters/git-patches/checkmake' './linters/gitman-repos/go-checkmake/gitman/checkmake'
	if [ "$$(uname -s)" != Linux ]; then \
		sh './utils/apply-git-patches.sh' './linters/git-patches/loksh' './linters/gitman-repos/shell-loksh/gitman/loksh' <'/dev/null' && \
	true; fi

	cd './linters/gitman-repos/shell-loksh/gitman/loksh' && \
		meson setup --fatal-meson-warnings --prefix="$${PWD}/install" './build' <'/dev/null' && \
		ninja --quiet -C './build' install <'/dev/null' && \
		cp './install/bin/ksh' "$(PROJECT_DIR)/linters/bin/loksh"

	cd './linters/gitman-repos/shell-oksh/gitman/oksh' && \
		'./configure' <'/dev/null' && \
		make <'/dev/null' && \
		DESTDIR="$${PWD}/install" make install <'/dev/null' && \
		cp './install/usr/local/bin/oksh' "$(PROJECT_DIR)/linters/bin/"

	# Create cache ahead of time, because it can fail when creating during runtime
	mkdir -p "$${HOME}/.cache/proselint"

	gem install bundler
	# --install-dir "$(PROJECT_DIR)/linters/ruby"
	PATH="$(PROJECT_DIR)/linters/ruby/bin:$${PATH}" \
	BUNDLE_DISABLE_SHARED_GEMS=true \
	BUNDLE_FROZEN=true \
	BUNDLE_GEMFILE="$(PROJECT_DIR)/linters/Gemfile" \
	BUNDLE_PATH="$(PROJECT_DIR)/linters/bundle" \
	BUNDLE_PATH__SYSTEM=false \
		bundle install --quiet <'/dev/null'

	PATH="$(PROJECT_DIR)/build-dependencies/yq/venv/bin:$${PATH}" \
		tomlq -r '."dev-dependencies" | to_entries | map("\(.key) \(.value)")[]' './linters/Cargo.toml' | \
		xargs -n2 -P0 sh -c \
		'cd "$${PWD}" && cargo install "$${0}" --quiet --force --root "$(PROJECT_DIR)/linters/cargo" --version "$${1}" --profile dev'

	cd './linters' && \
		composer install --quiet

	cd './linters/gitman-repos/go-checkmake/gitman/checkmake' && \
		BUILDER_NAME=nobody BUILDER_EMAIL=nobody@example.com make <'/dev/null' && \
		cp './checkmake' "$(PROJECT_DIR)/linters/bin/"

	cd './linters/gitman-repos/go-editorconfig-checker/gitman/editorconfig-checker' && \
		make build <'/dev/null' && \
		cp './bin/editorconfig-checker' "$(PROJECT_DIR)/linters/bin/"

	printf '%s\n' 'mvdan.cc/sh/v3/cmd/shfmt@latest' 'github.com/freshautomations/stoml@latest' 'github.com/pelletier/go-toml/cmd/tomljson@latest' 'github.com/rhysd/actionlint/cmd/actionlint@latest' | \
		GOPATH="$(PROJECT_DIR)/linters/go" GO111MODULE=on xargs -P0 -n1 go install -modcacherw

	cd './linters/gitman-repos/circleci-cli/gitman/circleci-cli' && \
		mkdir -p './install' && \
		DESTDIR="$${PWD}/install/" bash './install.sh' <'/dev/null' && \
		cp './install/circleci' "$(PROJECT_DIR)/linters/bin/"

	if command -v brew >'/dev/null' 2>&1; then \
		HOMEBREW_NO_ANALYTICS=1 \
		HOMEBREW_NO_AUTO_UPDATE=1 \
			brew bundle --help --quiet >'/dev/null' <'/dev/null'; \
	fi

	$(define_log_function); log INFO 'Dependencies installed successfully'
	printf '\n'

.PHONY: build
build:
	$(define_log_function); log INFO 'Building CLI (native)'
	npm --prefix './cli' run build
	$(define_log_function); log INFO 'Build was successful'
	printf '\n'

.PHONY: test
test:
	$(define_log_function); log INFO 'Testing CLI (native)'
	npm --prefix './cli' test
	$(define_log_function); log INFO 'Tests were successful'
	printf '\n'

.PHONY: run-lint
run-lint:
	$(define_log_function); log INFO 'Running "azlint lint" (native)'
	npm --prefix './cli' run azlint:lint
	$(define_log_function); log INFO 'Command "azlint lint" finished successfully'
	printf '\n'

.PHONY: run-fnt
run-fmt:
	$(define_log_function); log INFO 'Running "azlint fmt" (native)'
	npm --prefix './cli' run azlint:fmt
	$(define_log_function); log INFO 'Command "azlint fmt" finished successfully'
	printf '\n'

.PHONY: docker-build
docker-build:
	$(define_log_function); log INFO 'Building docker image'
	if [ "$$CI" = "1" ] || [ "$$GITHUB_ACTIONS" = "true" ] || [ "$$CIRCLECI" = "true" ]; then \
		progress='plain'; \
	else \
		progress='tty'; \
	fi; \
	docker buildx bake build --progress="$$progress" --allow="fs.read=$${PWD}" --set="*.output=type=docker,rewrite-timestamp=true" --provenance="false" --pull
	$(define_log_function); log INFO 'Docker image built successfully'
	printf '\n'

.PHONY: docker-build-multiplatform
docker-build-multiplatform:
	$(define_log_function); \
	if [ "$$CI" = "1" ] || [ "$$GITHUB_ACTIONS" = "true" ] || [ "$$CIRCLECI" = "true" ]; then \
		progress='plain'; \
	else \
		progress='tty'; \
	fi; \
	docker buildx bake build-multiplatform --progress="$$progress" --allow="fs.read=$${PWD}" --set="*.output=type=docker,rewrite-timestamp=true" --provenance="false" --pull
	printf '\n'

.PHONY: docker-lint
docker-lint:
	$(define_log_function); log INFO 'Running "azlint lint" in docker'
	time docker run --interactive --tty --rm --tmpfs '/tmp:rw,exec,nodev,noatime,nodiratime,uid=1000,gid=1000' --volume "$(PROJECT_DIR):/project:ro" "$(DOCKER_IMAGE)" lint
	$(define_log_function); log INFO 'Command "azlint lint" in docker finished successfully'
	printf '\n'

.PHONY: docker-lint-multiplatform
docker-lint-multiplatform:
	$(define_log_function); \
	printf '%s\n' $(DOCKER_ARCHS) | \
		while read -r arch; do \
			log INFO "Running \"azlint lint\" in docker on \"linux/$${arch}\"" && \
			time docker run --interactive --tty --rm --tmpfs '/tmp:rw,exec,nodev,noatime,nodiratime,uid=1000,gid=1000' --volume "$(PROJECT_DIR):/project:ro" --platform "linux/$${arch}" "$(DOCKER_IMAGE)-$$(printf '%s' "$${arch}" | tr '/' '-')" lint || exit $$?; \
			log INFO "Command \"azlint lint\" in docker on \"linux/$${arch}\" finished successfully" && \
		true; done
	printf '\n'

.PHONY: docker-fmt
docker-fmt:
	$(define_log_function); log INFO 'Running "azlint fmt" in docker'
	time docker run --interactive --tty --rm --tmpfs '/tmp:rw,exec,nodev,noatime,nodiratime,uid=1000,gid=1000' --volume "$(PROJECT_DIR):/project:rw" "$(DOCKER_IMAGE)" fmt
	$(define_log_function); log INFO 'Command "azlint fmt" in docker finished successfully'
	printf '\n'

.PHONY: docker-fmt-multiplatform
docker-fmt-multiplatform:
	$(define_log_function); \
	printf '%s\n' $(DOCKER_ARCHS) | \
		while read -r arch; do \
			log INFO "Running \"azlint fmt\" in docker on \"linux/$${arch}\"" && \
			time docker run --interactive --tty --rm --tmpfs '/tmp:rw,exec,nodev,noatime,nodiratime,uid=1000,gid=1000' --volume "$(PROJECT_DIR):/project:rw" --platform "linux/$${arch}" "$(DOCKER_IMAGE)-$$(printf '%s' "$${arch}" | tr '/' '-')" fmt || exit $$?; \
			log INFO "Command \"azlint fmt\" in docker on \"linux/$${arch}\" finished successfully" && \
		true; done
	printf '\n'

.PHONY: clean
clean:
	# Check if there is an active virtualenv and abort
	$(define_log_function); \
	if [ -n "$${VIRTUAL_ENV+x}" ]; then \
		log ERROR 'There is an active python virtualenv. Run "deactivate" and try again.'; \
		exit 1; \
	fi

	$(define_log_function); log INFO 'Cleaning repository'

	if [ -e "$(PROJECT_DIR)/linters/go" ]; then \
		chown -R "$$(whoami)" "$(PROJECT_DIR)/linters/go" && \
		find "$(PROJECT_DIR)/linters/go" -type f -exec chmod 0644 {} \; && \
		find "$(PROJECT_DIR)/linters/go" -type d -exec chmod 0755 {} \; && \
	true; fi

	find "$(PROJECT_DIR)" -type d \( \
		-name '.bundle' -or \
		-name '.mypy_cache' -or \
		-name 'build' -or \
		-name 'dist' -or \
		-name 'gitman-repositories' -or \
		-name 'node_modules' -or \
		-name 'python-vendor' -or \
		-name 'target' -or \
		-name 'test-report' -or \
		-name 'vendor' -or \
		-name 'venv' \
	\) -prune -exec rm -rf {} \;

	find './linters/gitman-repos' -name gitman -type d -prune -exec rm -rf {} \;
	rm -rf "$(PROJECT_DIR)/docs/demo/gitman" \
		"$(PROJECT_DIR)/linters/bin" \
		"$(PROJECT_DIR)/linters/bundle" \
		"$(PROJECT_DIR)/linters/cargo" \
		"$(PROJECT_DIR)/linters/go"

	$(define_log_function); log INFO 'Repository cleaned'
	printf '\n'

.PHONY: demo
demo:
	$(MAKE) -C './docs/demo' bootstrap record
