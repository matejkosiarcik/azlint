#
# checkov:skip=CKV_DOCKER_2:Disable HEALTHCHECK
# ^^^ Healhcheck doesn't make sense, because we are building a CLI tool, not server program
# checkov:skip=CKV_DOCKER_7:Disable FROM :latest
# ^^^ false positive for `--platform=${BUILDPLATFORM}`

### Build dependencies ###

# Upx #
FROM --platform=${BUILDPLATFORM} debian:13.8@sha256:3cda3ca472ce45507a5109c6a3907093e24d9ae67d55954c9a07a45665dafba2 AS helper__upx__final
WORKDIR /app
RUN apt-get update -qq && \
    DEBIAN_FRONTEND=noninteractive DEBCONF_TERSE=yes DEBCONF_NOWARNINGS=yes apt-get install -qq --yes --no-install-recommends --no-install-suggests \
        parallel upx-ucl >'/dev/null' && \
    rm -rf /var/lib/apt/lists/*

FROM debian:13.8-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS bins_aggregator__base
WORKDIR /app
RUN apt-get update -qq && \
    DEBIAN_FRONTEND=noninteractive DEBCONF_TERSE=yes DEBCONF_NOWARNINGS=yes apt-get install -qq --yes --no-install-recommends --no-install-suggests \
        file >'/dev/null' && \
    rm -rf /var/lib/apt/lists/*

# Executable optimizer #
FROM --platform=${BUILDPLATFORM} debian:13.8-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS executable_optimizer__base
WORKDIR /app
COPY utils/rust/get-target-arch.sh ./
ARG TARGETARCH
RUN apt-get update -qq && \
    DEBIAN_FRONTEND=noninteractive DEBCONF_TERSE=yes DEBCONF_NOWARNINGS=yes apt-get install -qq --yes --no-install-recommends --no-install-suggests \
        "binutils-$(sh './get-target-arch.sh' | tr '_' '-')-linux-gnu" file moreutils >'/dev/null' && \
    rm -rf /var/lib/apt/lists/*
COPY utils/validate-executable.sh ./

# Golang builder #
FROM --platform=${BUILDPLATFORM} golang:1.27.5-trixie@sha256:523e75d7317f946a01ec5c2be132f9b54a7440a23c82cc1c05410652921e8001 AS go_builder__base
RUN apt-get update -qq && \
    DEBIAN_FRONTEND=noninteractive DEBCONF_TERSE=yes DEBCONF_NOWARNINGS=yes apt-get install -qq --yes --no-install-recommends --no-install-suggests \
        moreutils >'/dev/null' && \
    rm -rf /var/lib/apt/lists/*
WORKDIR /app

# Gitman #
FROM --platform=${BUILDPLATFORM} debian:13.8-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS gitman__base
WORKDIR /app
RUN apt-get update -qq && \
    DEBIAN_FRONTEND=noninteractive DEBCONF_TERSE=yes DEBCONF_NOWARNINGS=yes apt-get install -qq --yes --no-install-recommends --no-install-suggests \
        python3 python3-pip git >'/dev/null' && \
    rm -rf /var/lib/apt/lists/*
COPY build-dependencies/gitman/requirements.txt ./
RUN --mount=type=cache,target=/root/.cache/pip \
    python3 -m pip install --quiet --no-compile --require-hashes --requirement './requirements.txt' --target './python-vendor'
ENV PATH="/app/python-vendor/bin:${PATH}" \
    PYTHONPATH="/app/python-vendor"

# LinuxBrew - rbenv #
FROM --platform=${BUILDPLATFORM} gitman__base AS rbenv__gitman
COPY linters/gitman-repos/rbenv-install/gitman.yml ./
RUN gitman install --quiet && \
    find '.' -type d -name '.git' -prune -exec rm -rf {} \;

# Dependency optimizer #
FROM --platform=${BUILDPLATFORM} debian:13.8-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS directory_optimizer__base
WORKDIR /optimizations
COPY utils/rust/get-target-arch.sh ./
ARG TARGETARCH
RUN apt-get update -qq && \
    DEBIAN_FRONTEND=noninteractive DEBCONF_TERSE=yes DEBCONF_NOWARNINGS=yes apt-get install -qq --yes --no-install-recommends --no-install-suggests \
        "binutils-$(sh './get-target-arch.sh' | tr '_' '-')-linux-gnu" file jq moreutils nodejs npm python3 python3-pip >'/dev/null' && \
    rm -rf /var/lib/apt/lists/*
COPY build-dependencies/yq/requirements.txt ./yq/
RUN --mount=type=cache,target=/root/.cache/pip \
    python3 -m pip install --quiet --no-compile --require-hashes --requirement './yq/requirements.txt' --target './yq/python-vendor'
COPY build-dependencies/yaml-minifier/package.json build-dependencies/yaml-minifier/package-lock.json ./yaml-minifier/
RUN NODE_OPTIONS=--dns-result-order=ipv4first npm ci --prefix './yaml-minifier' --no-audit --no-fund --no-progress --no-save --loglevel=error
ENV PATH="/optimizations/yq/python-vendor/bin:${PATH}" \
    PYTHONPATH="/optimizations/yq/python-vendor"
COPY build-dependencies/yaml-minifier/minify-yaml.js ./yaml-minifier/
COPY utils/optimize/.common.sh ./
WORKDIR /app

### Components/Linters ###

### GoLang - Actionlint ###

FROM --platform=${BUILDPLATFORM} go_builder__base AS linters__go__actionlint__build
ARG BUILDARCH TARGETARCH TARGETOS
RUN --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg \
    --mount=type=cache,target=/app/go/pkg \
    export GOPATH="${PWD}/go" GOOS="${TARGETOS}" GOARCH="${TARGETARCH}" GO111MODULE=on && \
    chronic go install -ldflags='-s -w -buildid=' 'github.com/rhysd/actionlint/cmd/actionlint@latest' && \
    if [ "${BUILDARCH}" != "${TARGETARCH}" ]; then \
        mv "./go/bin/linux_${TARGETARCH}/actionlint" './go/bin/actionlint' && \
    true; fi

FROM --platform=${BUILDPLATFORM} executable_optimizer__base AS linters__go__actionlint__optimize
COPY --from=linters__go__actionlint__build /app/go/bin/actionlint ./bin/
ARG TARGETARCH
RUN "$(sh './get-target-arch.sh')-linux-gnu-strip" --strip-all './bin/actionlint' && \
    sh './validate-executable.sh' './bin/actionlint'

FROM --platform=${BUILDPLATFORM} helper__upx__final AS linters__go__actionlint__upx
COPY --from=linters__go__actionlint__optimize /app/bin/actionlint ./
# RUN upx --best /app/actionlint

FROM bins_aggregator__base AS linters__go__actionlint__final
WORKDIR /app/bin
ENV BINPREFIX="/app/bin/"
COPY --from=linters__go__actionlint__upx /app/actionlint ./
WORKDIR /app
COPY utils/sanity-check/go-actionlint.sh ./sanity-check.sh
RUN sh './sanity-check.sh'

### GoLang - Shfmt ###

FROM --platform=${BUILDPLATFORM} gitman__base AS linters__go__shfmt__gitman
COPY linters/gitman-repos/go-shfmt/gitman.yml ./
RUN gitman install --quiet

FROM --platform=${BUILDPLATFORM} go_builder__base AS linters__go__shfmt__build
COPY --from=linters__go__shfmt__gitman /app/gitman/shfmt ./shfmt
COPY utils/git-latest-version.sh ./
ARG BUILDARCH TARGETARCH TARGETOS
RUN --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg \
    --mount=type=cache,target=/app/go/pkg \
    export GOPATH="${PWD}/go" GOOS="${TARGETOS}" GOARCH="${TARGETARCH}" GO111MODULE=on && \
    chronic go install -ldflags='-s -w -buildid=' "mvdan.cc/sh/v3/cmd/shfmt@v$(sh './git-latest-version.sh' './shfmt')" && \
    if [ "${BUILDARCH}" != "${TARGETARCH}" ]; then \
        mv "./go/bin/linux_${TARGETARCH}/shfmt" './go/bin/shfmt' && \
    true; fi

FROM --platform=${BUILDPLATFORM} executable_optimizer__base AS linters__go__shfmt__optimize
COPY --from=linters__go__shfmt__build /app/go/bin/shfmt ./bin/
ARG TARGETARCH
RUN "$(sh './get-target-arch.sh')-linux-gnu-strip" --strip-all './bin/shfmt' && \
    sh './validate-executable.sh' './bin/shfmt'

FROM --platform=${BUILDPLATFORM} helper__upx__final AS linters__go__shfmt__upx
COPY --from=linters__go__shfmt__optimize /app/bin/shfmt ./
# RUN upx --best /app/shfmt

FROM bins_aggregator__base AS linters__go__shfmt__final
WORKDIR /app/bin
ENV BINPREFIX="/app/bin/"
COPY --from=linters__go__shfmt__upx /app/shfmt ./
WORKDIR /app
COPY utils/sanity-check/go-shfmt.sh ./sanity-check.sh
RUN sh './sanity-check.sh'

### GoLang - Stoml ###

FROM --platform=${BUILDPLATFORM} gitman__base AS linters__go__stoml__gitman
COPY linters/gitman-repos/go-stoml/gitman.yml ./
RUN gitman install --quiet

FROM --platform=${BUILDPLATFORM} go_builder__base AS linters__go__stoml__build
COPY --from=linters__go__stoml__gitman /app/gitman/stoml ./stoml
COPY utils/git-latest-version.sh ./
ARG BUILDARCH TARGETARCH TARGETOS
RUN --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg \
    --mount=type=cache,target=/app/go/pkg \
    export GOPATH="${PWD}/go" GOOS="${TARGETOS}" GOARCH="${TARGETARCH}" GO111MODULE=on && \
    chronic go install -ldflags='-s -w -buildid=' "github.com/freshautomations/stoml@v$(sh './git-latest-version.sh' './stoml')" && \
    if [ "${BUILDARCH}" != "${TARGETARCH}" ]; then \
        mv "./go/bin/linux_${TARGETARCH}/stoml" './go/bin/stoml' && \
    true; fi

FROM --platform=${BUILDPLATFORM} executable_optimizer__base AS linters__go__stoml__optimize
COPY --from=linters__go__stoml__build /app/go/bin/stoml ./bin/
ARG TARGETARCH
RUN "$(sh './get-target-arch.sh')-linux-gnu-strip" --strip-all './bin/stoml' && \
    sh './validate-executable.sh' './bin/stoml'

FROM --platform=${BUILDPLATFORM} helper__upx__final AS linters__go__stoml__upx
COPY --from=linters__go__stoml__optimize /app/bin/stoml ./
# RUN upx --best /app/stoml

FROM bins_aggregator__base AS linters__go__stoml__final
WORKDIR /app/bin
ENV BINPREFIX="/app/bin/"
COPY --from=linters__go__stoml__upx /app/stoml ./
WORKDIR /app
COPY utils/sanity-check/go-stoml.sh ./sanity-check.sh
RUN sh './sanity-check.sh'

### GoLang - TomlJSON ###

FROM --platform=${BUILDPLATFORM} go_builder__base AS linters__go__tomljson__build
ARG BUILDARCH TARGETARCH TARGETOS
RUN --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg \
    --mount=type=cache,target=/app/go/pkg \
    export GOPATH="${PWD}/go" GOOS="${TARGETOS}" GOARCH="${TARGETARCH}" GO111MODULE=on && \
    chronic go install -ldflags='-s -w -buildid=' 'github.com/pelletier/go-toml/cmd/tomljson@latest' && \
    if [ "${BUILDARCH}" != "${TARGETARCH}" ]; then \
        mv "./go/bin/linux_${TARGETARCH}/tomljson" './go/bin/tomljson' && \
    true; fi

FROM --platform=${BUILDPLATFORM} executable_optimizer__base AS linters__go__tomljson__optimize
COPY --from=linters__go__tomljson__build /app/go/bin/tomljson ./bin/
ARG TARGETARCH
RUN "$(sh './get-target-arch.sh')-linux-gnu-strip" --strip-all './bin/tomljson' && \
    sh './validate-executable.sh' './bin/tomljson'

FROM --platform=${BUILDPLATFORM} helper__upx__final AS linters__go__tomljson__upx
COPY --from=linters__go__tomljson__optimize /app/bin/tomljson ./
# RUN upx --best /app/tomljson

FROM bins_aggregator__base AS linters__go__tomljson__final
WORKDIR /app/bin
ENV BINPREFIX="/app/bin/"
COPY --from=linters__go__tomljson__upx /app/tomljson ./
WORKDIR /app
COPY utils/sanity-check/go-tomljson.sh ./sanity-check.sh
RUN sh './sanity-check.sh'

### GoLang - Checkmake ###

FROM --platform=${BUILDPLATFORM} gitman__base AS linters__go__checkmake__gitman
COPY linters/gitman-repos/go-checkmake/gitman.yml ./
RUN gitman install --quiet && \
    find '.' -type d -name '.git' -prune -exec rm -rf {} \;
COPY utils/apply-git-patches.sh ./
COPY linters/git-patches/checkmake ./git-patches
RUN sh './apply-git-patches.sh' './git-patches' './gitman/checkmake'

FROM --platform=${BUILDPLATFORM} go_builder__base AS linters__go__checkmake__build
RUN apt-get update -qq && \
    DEBIAN_FRONTEND=noninteractive DEBCONF_TERSE=yes DEBCONF_NOWARNINGS=yes apt-get install -qq --yes --no-install-recommends --no-install-suggests \
        pandoc >'/dev/null' && \
    rm -rf /var/lib/apt/lists/*
COPY --from=linters__go__checkmake__gitman /app/gitman/checkmake /app/checkmake
WORKDIR /app/checkmake
ARG TARGETARCH TARGETOS
RUN --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg \
    GOOS="${TARGETOS}" GOARCH="${TARGETARCH}" BUILDER_NAME=nobody BUILDER_EMAIL=nobody@example.com make --silent binaries

FROM --platform=${BUILDPLATFORM} executable_optimizer__base AS linters__go__checkmake__optimize
COPY --from=linters__go__checkmake__build /app/checkmake/checkmake ./bin/
ARG TARGETARCH
RUN "$(sh './get-target-arch.sh')-linux-gnu-strip" --strip-all './bin/checkmake' && \
    sh './validate-executable.sh' './bin/checkmake'

FROM --platform=${BUILDPLATFORM} helper__upx__final AS linters__go__checkmake__upx
COPY --from=linters__go__checkmake__optimize /app/bin/checkmake ./
# RUN upx --best /app/checkmake

FROM bins_aggregator__base AS linters__go__checkmake__final
WORKDIR /app/bin
ENV BINPREFIX="/app/bin/"
COPY --from=linters__go__checkmake__upx /app/checkmake ./
WORKDIR /app
COPY utils/sanity-check/go-checkmake.sh ./sanity-check.sh
RUN sh './sanity-check.sh'

### GoLang - Editorconfig Checker ###

FROM --platform=${BUILDPLATFORM} gitman__base AS linters__go__editorconfig_checker__gitman
COPY linters/gitman-repos/go-editorconfig-checker/gitman.yml ./
RUN gitman install --quiet && \
    find '.' -type d -name '.git' -prune -exec rm -rf {} \;
COPY utils/apply-git-patches.sh ./
COPY linters/git-patches/editorconfig-checker ./git-patches
RUN sh './apply-git-patches.sh' './git-patches' './gitman/editorconfig-checker'

FROM --platform=${BUILDPLATFORM} go_builder__base AS linters__go__editorconfig_checker__build
COPY --from=linters__go__editorconfig_checker__gitman /app/gitman/editorconfig-checker /app/editorconfig-checker
WORKDIR /app/editorconfig-checker
ARG TARGETARCH TARGETOS
RUN --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg \
    GOOS="${TARGETOS}" GOARCH="${TARGETARCH}" make build --silent

FROM --platform=${BUILDPLATFORM} executable_optimizer__base AS linters__go__editorconfig_checker__optimize
COPY --from=linters__go__editorconfig_checker__build /app/editorconfig-checker/bin/editorconfig-checker ./bin/
ARG TARGETARCH
RUN "$(sh './get-target-arch.sh')-linux-gnu-strip" --strip-all './bin/editorconfig-checker' && \
    sh './validate-executable.sh' './bin/editorconfig-checker'

FROM --platform=${BUILDPLATFORM} helper__upx__final AS linters__go__editorconfig_checker__upx
COPY --from=linters__go__editorconfig_checker__optimize /app/bin/editorconfig-checker ./
# RUN upx --best /app/editorconfig-checker

FROM bins_aggregator__base AS linters__go__editorconfig_checker__final
WORKDIR /app/bin
ENV BINPREFIX="/app/bin/"
COPY --from=linters__go__editorconfig_checker__upx /app/editorconfig-checker ./
WORKDIR /app
COPY utils/sanity-check/go-editorconfig-checker.sh ./sanity-check.sh
RUN sh './sanity-check.sh'

FROM bins_aggregator__base AS linters__go__final
WORKDIR /app/bin
COPY --from=linters__go__actionlint__final /app/bin/actionlint ./
COPY --from=linters__go__checkmake__final /app/bin/checkmake ./
COPY --from=linters__go__editorconfig_checker__final /app/bin/editorconfig-checker ./
COPY --from=linters__go__shfmt__final /app/bin/shfmt ./
COPY --from=linters__go__stoml__final /app/bin/stoml ./
COPY --from=linters__go__tomljson__final /app/bin/tomljson ./

### Rust ###
FROM --platform=${BUILDPLATFORM} debian:13.8-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS linters__rust__all__dependencies
WORKDIR /app
RUN apt-get update -qq && \
    DEBIAN_FRONTEND=noninteractive DEBCONF_TERSE=yes DEBCONF_NOWARNINGS=yes apt-get install -qq --yes --no-install-recommends --no-install-suggests \
        jq python3 python3-pip >'/dev/null' && \
    rm -rf /var/lib/apt/lists/*
COPY build-dependencies/yq/requirements.txt ./
RUN --mount=type=cache,target=/root/.cache/pip \
    python3 -m pip install --quiet --no-compile --require-hashes --requirement './requirements.txt' --target './python-vendor'
ENV PATH="/app/python-vendor/bin:${PATH}" \
    PYTHONPATH="/app/python-vendor"
COPY linters/Cargo.toml ./
RUN tomlq -r '."dev-dependencies" | to_entries | map("\(.key) \(.value)")[]' './Cargo.toml' >'./cargo-dependencies.txt'

FROM --platform=${BUILDPLATFORM} rust:1.100.1-slim-trixie@sha256:391b75c3f92c9be38199a8c5b93a4e05394f1b33e288aac99f327706f918a578 AS linters__rust__all__build
WORKDIR /app
RUN apt-get update -qq && \
    DEBIAN_FRONTEND=noninteractive DEBCONF_TERSE=yes DEBCONF_NOWARNINGS=yes apt-get install -qq --yes --no-install-recommends --no-install-suggests \
        file >'/dev/null' && \
    rm -rf /var/lib/apt/lists/*
ARG BUILDARCH BUILDOS TARGETARCH TARGETOS
COPY utils/rust/get-target-arch.sh ./
RUN if [ "${BUILDARCH}" != "${TARGETARCH}" ]; then \
        apt-get update -qq && \
        DEBIAN_FRONTEND=noninteractive DEBCONF_TERSE=yes DEBCONF_NOWARNINGS=yes apt-get install -qq --yes --no-install-recommends --no-install-suggests \
            "gcc-$(sh './get-target-arch.sh' | tr '_' '-')-linux-gnu" "libc6-dev-${TARGETARCH}-cross" >'/dev/null' && \
        rm -rf /var/lib/apt/lists/* && \
    true; fi
COPY utils/rust/get-target-tripple.sh ./
RUN if [ "${BUILDARCH}" != "${TARGETARCH}" ]; then \
        rustup target add "$(sh './get-target-tripple.sh')" && \
    true; fi
ENV CARGO_PROFILE_RELEASE_LTO="true" \
    CARGO_PROFILE_RELEASE_PANIC="abort" \
    CARGO_PROFILE_RELEASE_CODEGEN_UNITS="1" \
    CARGO_PROFILE_RELEASE_OPT_LEVEL="s" \
    RUSTFLAGS="-Cstrip=symbols -Clink-args=-Wl,--build-id=none"
COPY --from=linters__rust__all__dependencies /app/cargo-dependencies.txt ./
RUN --mount=type=cache,target=/usr/local/cargo/registry \
    if [ "${BUILDARCH}" != "${TARGETARCH}" ]; then \
        export \
            HOST_CC=gcc \
            HOST_CXX=g++ \
            "AR_$(sh './get-target-arch.sh')_unknown_linux_gnu=/usr/bin/$(sh './get-target-arch.sh')-linux-gnu-ar" \
            "CC_$(sh './get-target-arch.sh')_unknown_linux_gnu=/usr/bin/$(sh './get-target-arch.sh')-linux-gnu-gcc" \
            "CARGO_TARGET_$(sh './get-target-arch.sh' | tr '[:lower:]' '[:upper:]')_UNKNOWN_LINUX_GNU_LINKER=/usr/bin/$(sh './get-target-arch.sh')-linux-gnu-gcc" \
        && \
    true; fi && \
    while read -r package version; do \
        cargo install "${package}" --quiet --force --version "${version}" --root "${PWD}/cargo" --target "$(sh './get-target-tripple.sh')" && \
    true; done <'./cargo-dependencies.txt'

FROM --platform=${BUILDPLATFORM} executable_optimizer__base AS linters__rust__all__optimize
COPY --from=linters__rust__all__build /app/cargo/bin ./bin/
# NOTE: `strip` is skipped, because it has no effect here
RUN find './bin' -type f -exec sh './validate-executable.sh' {} \;

FROM --platform=${BUILDPLATFORM} helper__upx__final AS linters__rust__all__upx
COPY --from=linters__rust__all__optimize /app/bin ./
# RUN parallel upx --best ::: /app/*

FROM bins_aggregator__base AS linters__rust__all__final
WORKDIR /app/bin
ENV BINPREFIX="/app/bin/"
COPY --from=linters__rust__all__upx /app ./
WORKDIR /app
COPY utils/sanity-check/rust.sh ./sanity-check.sh
RUN sh './sanity-check.sh'

### Custom - CircleCI CLI ###

FROM --platform=${BUILDPLATFORM} gitman__base AS linters__custom__circleci__gitman
COPY linters/gitman-repos/circleci-cli/gitman.yml ./
RUN gitman install --quiet && \
    find '.' -type d -name '.git' -prune -exec rm -rf {} \;

# It has custom install script that has to run https://circleci.com/docs/2.0/local-cli/#alternative-installation-method
FROM debian:13.8-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS linters__custom__circleci__base
RUN apt-get update -qq && \
    DEBIAN_FRONTEND=noninteractive DEBCONF_TERSE=yes DEBCONF_NOWARNINGS=yes apt-get install -qq --yes --no-install-recommends --no-install-suggests \
        ca-certificates curl >'/dev/null' && \
    rm -rf /var/lib/apt/lists/*
COPY --from=linters__custom__circleci__gitman /app/gitman/circleci-cli /app/circleci-cli
WORKDIR /app/circleci-cli
RUN bash './install.sh'

FROM --platform=${BUILDPLATFORM} helper__upx__final AS linters__custom__circleci__upx
COPY --from=linters__custom__circleci__base /usr/local/bin/circleci ./
# RUN upx --best /app/circleci

FROM bins_aggregator__base AS linters__custom__circleci__final
COPY utils/sanity-check/circleci.sh ./sanity-check.sh
COPY --from=linters__custom__circleci__upx /app/circleci ./bin/
ENV BINPREFIX="/app/bin/"
RUN sh './sanity-check.sh' && \
    rm -f './sanity-check.sh'

### Custom - Loksh ###

FROM --platform=${BUILDPLATFORM} gitman__base AS linters__shell__loksh__gitman
COPY linters/gitman-repos/shell-loksh/gitman.yml ./
RUN gitman install --quiet

FROM debian:13.8-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS linters__shell__loksh__base
RUN apt-get update -qq && \
    DEBIAN_FRONTEND=noninteractive DEBCONF_TERSE=yes DEBCONF_NOWARNINGS=yes apt-get install -qq --yes --no-install-recommends --no-install-suggests \
        build-essential ca-certificates git meson >'/dev/null' && \
    rm -rf /var/lib/apt/lists/*
COPY --from=linters__shell__loksh__gitman /app/gitman/loksh /app/loksh
WORKDIR /app/loksh
RUN CC="gcc -flto -fuse-linker-plugin -Wl,--build-id=none" \
    meson setup --fatal-meson-warnings --buildtype release --optimization s --strip --prefix="${PWD}/install" './build' && \
    ninja --quiet -C './build' install && \
    mv '/app/loksh/install/bin/ksh' '/app/loksh/install/bin/loksh'

FROM --platform=${BUILDPLATFORM} executable_optimizer__base AS linters__shell__loksh__optimize
COPY --from=linters__shell__loksh__base /app/loksh/install/bin/loksh ./bin/
# NOTE: `strip` is skipped, because it has no effect here
RUN sh './validate-executable.sh' './bin/loksh'

FROM --platform=${BUILDPLATFORM} helper__upx__final AS linters__shell__loksh__upx
COPY --from=linters__shell__loksh__optimize /app/bin/loksh ./
# RUN upx --best /app/loksh

FROM bins_aggregator__base AS linters__shell__loksh__final
COPY --from=linters__shell__loksh__upx /app/loksh ./bin/
COPY utils/sanity-check/shell-loksh.sh ./sanity-check.sh
ENV BINPREFIX="/app/bin/"
RUN sh './sanity-check.sh' && \
    rm -f './sanity-check.sh'

### Custom - Oksh ###
FROM --platform=${BUILDPLATFORM} gitman__base AS linters__shell__oksh__gitman
COPY linters/gitman-repos/shell-oksh/gitman.yml ./
RUN gitman install --quiet && \
    find '.' -type d -name '.git' -prune -exec rm -rf {} \;

FROM debian:13.8-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS linters__shell__oksh__base
RUN apt-get update -qq && \
    DEBIAN_FRONTEND=noninteractive DEBCONF_TERSE=yes DEBCONF_NOWARNINGS=yes apt-get install -qq --yes --no-install-recommends --no-install-suggests \
        build-essential >'/dev/null' && \
    rm -rf /var/lib/apt/lists/*
COPY --from=linters__shell__oksh__gitman /app/gitman/oksh /app/oksh
WORKDIR /app/oksh
RUN './configure' --enable-small --enable-lto --cc='gcc -Os -Wl,--build-id=none' && \
    make --silent && \
    DESTDIR="${PWD}/install" make install --silent

FROM --platform=${BUILDPLATFORM} executable_optimizer__base AS linters__shell__oksh__optimize
COPY --from=linters__shell__oksh__base /app/oksh/install/usr/local/bin/oksh ./bin/
# NOTE: `strip` is skipped, because it has no effect here
RUN sh './validate-executable.sh' './bin/oksh'

FROM --platform=${BUILDPLATFORM} helper__upx__final AS linters__shell__oksh__upx
COPY --from=linters__shell__oksh__optimize /app/bin/oksh ./
# RUN upx --best /app/oksh

FROM bins_aggregator__base AS linters__shell__oksh__final
COPY --from=linters__shell__oksh__upx /app/oksh ./bin/
COPY utils/sanity-check/shell-oksh.sh ./sanity-check.sh
ENV BINPREFIX="/app/bin/"
RUN sh './sanity-check.sh' && \
    rm -f './sanity-check.sh'

### Haskell - ShellCheck ###

FROM koalaman/shellcheck:v0.12.0@sha256:58f379f5dc85dd049c9795f66706745f7cf9c8638f5149f4a5b87c0d42de4149 AS linters__haskell__shellcheck__base

FROM --platform=${BUILDPLATFORM} helper__upx__final AS linters__haskell__shellcheck__upx
COPY --from=linters__haskell__shellcheck__base /bin/shellcheck ./
# RUN upx --best /app/shellcheck

FROM bins_aggregator__base AS linters__haskell__shellcheck__final
WORKDIR /app/bin
ENV BINPREFIX="/app/bin/"
COPY --from=linters__haskell__shellcheck__upx /app/shellcheck ./
WORKDIR /app
COPY utils/sanity-check/haskell-shellcheck.sh ./sanity-check.sh
RUN sh './sanity-check.sh'

### Haskell - Hadolint ###

FROM hadolint/hadolint:v2.16.1@sha256:e34c5043282e5d76212d5aff8e0cf002fb9348d6ccf19bd487b4a4675a16ff6d AS linters__haskell__hadolint__base

FROM --platform=${BUILDPLATFORM} helper__upx__final AS linters__haskell__hadolint__upx
COPY --from=linters__haskell__hadolint__base /bin/hadolint ./
# RUN upx --best /app/hadolint

FROM bins_aggregator__base AS linters__haskell__hadolint__final
WORKDIR /app/bin
ENV BINPREFIX="/app/bin/"
COPY --from=linters__haskell__hadolint__upx /app/hadolint ./
WORKDIR /app
COPY utils/sanity-check/haskell-hadolint.sh ./sanity-check.sh
RUN sh './sanity-check.sh'

FROM bins_aggregator__base AS linters__haskell__final
WORKDIR /app/bin
COPY --from=linters__haskell__hadolint__final /app/bin/hadolint ./
COPY --from=linters__haskell__shellcheck__final /app/bin/shellcheck ./

### NodeJS/NPM - All ###

# TODO: Installing most NodeJS dependencies could run with "--platform=${BUILDPLATFORM}", but JSCPD currently fails
FROM node:26.14.0-slim@sha256:0266f6c9d930c7e62881a56f737231ea23fc02b0e96703da0784a09032f71389 AS linters__nodejs__base
WORKDIR /app
COPY linters/package.json linters/package-lock.json ./
COPY linters/npm-patches/ ./npm-patches/
RUN NODE_OPTIONS=--dns-result-order=ipv4first npm ci --no-audit --no-fund --no-progress --no-save --loglevel=error && \
    npm prune --production

FROM --platform=${BUILDPLATFORM} directory_optimizer__base AS linters__nodejs__optimize
COPY utils/optimize/optimize-nodejs.sh /optimizations/
COPY --from=linters__nodejs__base /app/node_modules ./node_modules
RUN sh '/optimizations/optimize-nodejs.sh'

FROM node:26.14.0-slim@sha256:0266f6c9d930c7e62881a56f737231ea23fc02b0e96703da0784a09032f71389 AS linters__nodejs__final
WORKDIR /app
COPY utils/sanity-check/nodejs.sh ./sanity-check.sh
COPY --from=linters__nodejs__optimize /app/node_modules ./node_modules
ENV BINPREFIX="/app/node_modules/.bin/"
RUN sh './sanity-check.sh'

### Ruby/Gem Runtime ###

# Install ruby with rbenv
FROM debian:13.8-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS linters__ruby__rbenv__install
WORKDIR /app
RUN apt-get update -qq && \
    DEBIAN_FRONTEND=noninteractive DEBCONF_TERSE=yes DEBCONF_NOWARNINGS=yes apt-get install -qq --yes --no-install-recommends --no-install-suggests \
        autoconf bison build-essential ca-certificates curl git moreutils \
        libffi-dev libgdbm-dev libncurses5-dev libreadline-dev libreadline-dev libssl-dev libyaml-dev zlib1g-dev >'/dev/null' && \
    rm -rf /var/lib/apt/lists/*
COPY --from=rbenv__gitman /app/gitman/rbenv-installer ./rbenv-installer
ENV PATH="${PATH}:/root/.rbenv/bin:/.rbenv/bin:/.rbenv/shims" \
    RBENV_ROOT="/.rbenv"
RUN bash './rbenv-installer/bin/rbenv-installer'
COPY ./utils/rbenv-install-logging.sh /utils/
COPY ./.ruby-version ./
# hadolint ignore=DL3001
RUN --mount=type=cache,target=/.rbenv/cache \
    ruby_version="$(cat './.ruby-version')" && \
    (sh '/utils/rbenv-install-logging.sh' &) && \
    chronic rbenv install "${ruby_version}" && \
    kill "$(cat './logging-pid.txt')" && \
    ln -s "/.rbenv/versions/${ruby_version}" '/.rbenv/versions/current'

FROM debian:13.8-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS linters__ruby__base
WORKDIR /app
RUN apt-get update -qq && \
    DEBIAN_FRONTEND=noninteractive DEBCONF_TERSE=yes DEBCONF_NOWARNINGS=yes apt-get install -qq --yes --no-install-recommends --no-install-suggests \
        libyaml-0-2 libyaml-dev build-essential >'/dev/null' && \
    rm -rf /var/lib/apt/lists/*
COPY linters/Gemfile linters/Gemfile.lock ./
COPY --from=linters__ruby__rbenv__install /.rbenv/versions /.rbenv/versions
ENV BUNDLE_DISABLE_SHARED_GEMS="true" \
    BUNDLE_FROZEN="true" \
    BUNDLE_GEMFILE="/app/Gemfile" \
    BUNDLE_PATH="/app/bundle" \
    BUNDLE_PATH__SYSTEM="false" \
    PATH="${PATH}:/.rbenv/versions/current/bin"
RUN bundle install --quiet

FROM --platform=${BUILDPLATFORM} directory_optimizer__base AS linters__ruby__optimize
COPY utils/optimize/optimize-bundle.sh /optimizations/
COPY --from=linters__ruby__rbenv__install /.rbenv/versions /.rbenv/versions
COPY --from=linters__ruby__base /app/bundle ./bundle
RUN sh '/optimizations/optimize-bundle.sh'

FROM debian:13.8-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS linters__ruby__final
WORKDIR /app
RUN apt-get update -qq && \
    DEBIAN_FRONTEND=noninteractive DEBCONF_TERSE=yes DEBCONF_NOWARNINGS=yes apt-get install -qq --yes --no-install-recommends --no-install-suggests \
        libyaml-0-2 libyaml-dev build-essential >'/dev/null' && \
    rm -rf /var/lib/apt/lists/*
COPY utils/sanity-check/ruby.sh ./sanity-check.sh
COPY linters/Gemfile linters/Gemfile.lock ./
COPY --from=linters__ruby__rbenv__install /.rbenv/versions /.rbenv/versions
COPY --from=linters__ruby__optimize /app/bundle ./bundle
ENV BUNDLE_DISABLE_SHARED_GEMS="true" \
    BUNDLE_FROZEN="true" \
    BUNDLE_GEMFILE="/app/Gemfile" \
    BUNDLE_PATH__SYSTEM="false" \
    BUNDLE_PATH="/app/bundle" \
    PATH="${PATH}:/.rbenv/versions/current/bin"
RUN sh './sanity-check.sh'

### Python/Pip - All ###

FROM debian:13.8-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS linters__python__base
WORKDIR /app
RUN apt-get update -qq && \
    DEBIAN_FRONTEND=noninteractive DEBCONF_TERSE=yes DEBCONF_NOWARNINGS=yes apt-get install -qq --yes --no-install-recommends --no-install-suggests \
        python3 python3-pip >'/dev/null' && \
    rm -rf /var/lib/apt/lists/*
COPY linters/requirements.txt ./
ENV PIP_DISABLE_PIP_VERSION_CHECK="1" \
    PIP_ROOT_USER_ACTION="ignore" \
    PYTHONDONTWRITEBYTECODE="1"
RUN --mount=type=cache,target=/root/.cache/pip \
    python3 -m pip install --quiet --no-compile --require-hashes --requirement './requirements.txt' --target './python-vendor'

FROM --platform=${BUILDPLATFORM} directory_optimizer__base AS linters__python__optimize
COPY utils/optimize/optimize-python.sh /optimizations/
COPY --from=linters__python__base /app/python-vendor ./python-vendor
# TODO: Re-enable
# RUN sh /optimizations/optimize-python.sh

FROM debian:13.8-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS linters__python__final
WORKDIR /app
RUN apt-get update -qq && \
    DEBIAN_FRONTEND=noninteractive DEBCONF_TERSE=yes DEBCONF_NOWARNINGS=yes apt-get install -qq --yes --no-install-recommends --no-install-suggests \
        python-is-python3 python3 python3-pip >'/dev/null' && \
    rm -rf /var/lib/apt/lists/*
COPY utils/sanity-check/python.sh ./sanity-check.sh
COPY --from=linters__python__optimize /app/python-vendor ./python-vendor
ENV BINPREFIX="/app/python-vendor/bin/" \
    PIP_DISABLE_PIP_VERSION_CHECK="1" \
    PIP_ROOT_USER_ACTION="ignore" \
    PYTHONDONTWRITEBYTECODE="1" \
    PYTHONPATH="/app/python-vendor"
RUN sh './sanity-check.sh'

### PHP - Composer ###

FROM composer:2.11.3@sha256:faffbcaa22e8687143d4d26d474105f78a9ab13cd2835e3292b52d2768d75e50 AS linters__php__composer__bin__base

FROM --platform=${BUILDPLATFORM} debian:13.8-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS linters__php__composer__bin__optimize
WORKDIR /app
COPY --from=linters__php__composer__bin__base /usr/bin/composer ./bin/
# TODO: optimize `composer` script

FROM debian:13.8-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS linters__php__composer__vendor__base
WORKDIR /app
RUN apt-get update -qq && \
    DEBIAN_FRONTEND=noninteractive DEBCONF_TERSE=yes DEBCONF_NOWARNINGS=yes apt-get install -qq --yes --no-install-recommends --no-install-suggests \
        ca-certificates composer php php-mbstring php-zip >'/dev/null' && \
    rm -rf /var/lib/apt/lists/*
COPY linters/composer.json linters/composer.lock ./
RUN composer install --no-cache --quiet

FROM --platform=${BUILDPLATFORM} directory_optimizer__base AS linters__php__composer__vendor__optimize
COPY utils/optimize/optimize-composer.sh /optimizations/
COPY --from=linters__php__composer__vendor__base /app/vendor ./vendor
RUN sh '/optimizations/optimize-composer.sh'

FROM debian:13.8-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS linters__php__composer__final
WORKDIR /app
RUN apt-get update -qq && \
    DEBIAN_FRONTEND=noninteractive DEBCONF_TERSE=yes DEBCONF_NOWARNINGS=yes apt-get install -qq --yes --no-install-recommends --no-install-suggests \
        ca-certificates php >'/dev/null' && \
    rm -rf /var/lib/apt/lists/*
COPY utils/sanity-check/composer.sh ./sanity-check.sh
COPY linters/composer.json ./linters/
COPY --from=linters__php__composer__vendor__optimize /app/vendor ./linters/vendor
COPY --from=linters__php__composer__bin__optimize /app/bin/composer ./bin/
ENV BINPREFIX="/app/bin/" \
    VENDORPREFIX="/app/linters/" \
    COMPOSER_ALLOW_SUPERUSER="1"
RUN sh './sanity-check.sh'

### Custom - LinuxBrew ###

FROM --platform=${BUILDPLATFORM} gitman__base AS linters__brew__gitman
COPY linters/gitman-repos/brew-install/gitman.yml ./
RUN gitman install --quiet && \
    find '.' -type d -name '.git' -prune -exec rm -rf {} \;

# This is first part of HomeBrew, here we just install it
# We have to provide our custom `uname`, because HomeBrew prohibits installation on non-x64 Linux systems
# TODO: Re-enable --platform=${BUILDPLATFORM}
FROM debian:13.8-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS linters__brew__install
WORKDIR /app
RUN apt-get update -qq && \
    DEBIAN_FRONTEND=noninteractive DEBCONF_TERSE=yes DEBCONF_NOWARNINGS=yes apt-get install -qq --yes --no-install-recommends --no-install-suggests \
        ca-certificates curl git moreutils procps ruby >'/dev/null' && \
    if [ "$(uname -m)" != 'amd64' ]; then \
        dpkg --add-architecture amd64 && \
        apt-get update -qq && \
        DEBIAN_FRONTEND=noninteractive DEBCONF_TERSE=yes DEBCONF_NOWARNINGS=yes apt-get install -qq --yes --no-install-recommends --no-install-suggests \
            libc6:amd64 >'/dev/null' && \
    true; fi && \
    rm -rf /var/lib/apt/lists/* && \
    touch '/.dockerenv'
COPY utils/uname-x64.sh /usr/bin/uname-x64
RUN if [ "$(uname -m)" != 'amd64' ]; then \
        chmod a+x '/usr/bin/uname-x64' && \
        mv '/usr/bin/uname' '/usr/bin/uname-bak' && \
        mv '/usr/bin/uname-x64' '/usr/bin/uname' && \
    true; fi
COPY --from=linters__brew__gitman /app/gitman/brew-installer ./brew--installer
ENV HOMEBREW_NO_ANALYTICS="1" \
    HOMEBREW_NO_AUTO_UPDATE="1"
RUN NONINTERACTIVE=1 chronic bash './brew--installer/install.sh' && \
    eval "$('/home/linuxbrew/.linuxbrew/bin/brew' shellenv)" && \
    chronic brew update --quiet && \
    chronic brew bundle --help --quiet
    # TODO: Re-enable?
    # find /home/linuxbrew -type d -name .git -prune -exec rm -rf {} \;

# We need to replace ruby bundled with HomeBrew, because it is only a x64 version
# Instead we install the same ruby version via rbenv and replace it in HomeBrew
FROM debian:13.8-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS linters__brew__rbenv__install
WORKDIR /app
RUN apt-get update -qq && \
    DEBIAN_FRONTEND=noninteractive DEBCONF_TERSE=yes DEBCONF_NOWARNINGS=yes apt-get install -qq --yes --no-install-recommends --no-install-suggests \
        autoconf bison build-essential ca-certificates curl git moreutils \
        libffi-dev libgdbm-dev libncurses5-dev libreadline-dev libreadline-dev libssl-dev libyaml-dev zlib1g-dev >'/dev/null' && \
    rm -rf /var/lib/apt/lists/*
COPY --from=rbenv__gitman /app/gitman/rbenv-installer ./rbenv-installer
ENV PATH="${PATH}:/root/.rbenv/bin:/.rbenv/bin:/.rbenv/shims" \
    RBENV_ROOT="/.rbenv"
RUN bash './rbenv-installer/bin/rbenv-installer'
COPY ./utils/rbenv-install-logging.sh /utils/
COPY --from=linters__brew__install /home/linuxbrew/.linuxbrew/Homebrew/Library/Homebrew/vendor/portable-ruby-version ./
# hadolint ignore=DL3001
RUN --mount=type=cache,target=/.rbenv/cache \
    ruby_version_short="$(sed -E 's~_.*$~~' <'./portable-ruby-version')" && \
    (sh '/utils/rbenv-install-logging.sh' &) && \
    chronic rbenv install "${ruby_version_short}" && \
    kill "$(cat './logging-pid.txt')" && \
    ln -s "/.rbenv/versions/${ruby_version_short}" '/.rbenv/versions/brew'

# TODO: Re-enable --platform=${BUILDPLATFORM}
FROM debian:13.8-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS linters__brew__rbenv__link
WORKDIR /app
COPY --from=linters__brew__install /home/linuxbrew /home/linuxbrew
COPY --from=linters__brew__rbenv__install /.rbenv/versions /.rbenv/versions
# RUN ruby_version_full="$(cat /home/linuxbrew/.linuxbrew/Homebrew/Library/Homebrew/vendor/portable-ruby-version)" && \
#     ruby_version_short="$(sed -E 's~_.+$~~' </home/linuxbrew/.linuxbrew/Homebrew/Library/Homebrew/vendor/portable-ruby-version)" && \
#     ln -sf "/.rbenv/versions/${ruby_version_short}" "/home/linuxbrew/.linuxbrew/Homebrew/Library/Homebrew/vendor/${ruby_version_full}" && \
#     ln -sf "/.rbenv/versions/${ruby_version_short}/bundle" "/home/linuxbrew/.linuxbrew/Homebrew/Library/Homebrew/vendor/bundle" && \
#     ln -sf "/.rbenv/versions/${ruby_version_short}/gems" "/home/linuxbrew/.linuxbrew/Homebrew/Library/Homebrew/vendor/gems" && \
#     find /.rbenv/versions -mindepth 1 -maxdepth 1 -type d -not -name "${ruby_version_short}" -exec rm -rf {} \;

# In this stage we collect trace information about which files from linuxbrew and rbenv's ruby are actually needed
FROM debian:13.8-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS linters__brew__trace
WORKDIR /app
RUN apt-get update -qq && \
    DEBIAN_FRONTEND=noninteractive DEBCONF_TERSE=yes DEBCONF_NOWARNINGS=yes apt-get install -qq --yes --no-install-recommends --no-install-suggests \
        curl git inotify-tools psmisc >'/dev/null' && \
    rm -rf /var/lib/apt/lists/*
COPY utils/sanity-check/brew.sh ./sanity-check.sh
COPY --from=linters__brew__rbenv__link /home/linuxbrew /home/linuxbrew
COPY --from=linters__brew__rbenv__link /.rbenv/versions /.rbenv/versions
ENV BINPREFIX="/home/linuxbrew/.linuxbrew/bin/" \
    HOMEBREW_NO_ANALYTICS="1" \
    HOMEBREW_NO_AUTO_UPDATE="1"
ENV PATH="/.rbenv/versions/brew/bin:${PATH}"
# TODO: Re-enable on all architectures
# RUN touch /.dockerenv rbenv-list.txt brew-list.txt && \
#     if [ "$(uname -m)" = x86_64  ]; then \
#         inotifywait --daemon --recursive --event access /.rbenv/versions --outfile rbenv-list.txt --format '%w%f' && \
#         inotifywait --daemon --recursive --event access /home/linuxbrew --outfile brew-list.txt --format '%w%f' && \
#         sh sanity-check.sh && \
#         killall inotifywait && \
#     true; fi

# Use trace information to optimize rbenv and brew directories
# TODO: Re-enable --platform=${BUILDPLATFORM}
FROM directory_optimizer__base AS linters__brew__optimize
COPY utils/optimize/optimize-rbenv.sh utils/optimize/optimize-brew.sh /optimizations/
COPY --from=linters__brew__trace /home/linuxbrew /home/linuxbrew
COPY --from=linters__brew__trace /.rbenv/versions /.rbenv/versions
# COPY --from=linters__brew__trace /app/rbenv-list.txt /app/brew-list.txt ./
# TODO: Re-enable on all architectures
# RUN if [ "$(uname -m)" = x86_64  ]; then \
#         sh /optimizations/optimize-rbenv.sh && \
#         sh /optimizations/optimize-brew.sh && \
#     true; fi

# Aggregate everything brew here and do one more sanity-check
FROM debian:13.8-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS linters__brew__final
WORKDIR /app
RUN apt-get update -qq && \
    DEBIAN_FRONTEND=noninteractive DEBCONF_TERSE=yes DEBCONF_NOWARNINGS=yes apt-get install -qq --yes --no-install-recommends --no-install-suggests \
        ca-certificates curl git >'/dev/null' && \
    rm -rf /var/lib/apt/lists/*
COPY utils/sanity-check/brew.sh ./sanity-check.sh
COPY --from=linters__brew__optimize /home/linuxbrew /home/linuxbrew
COPY --from=linters__brew__optimize /.rbenv/versions /.rbenv/versions
ENV BINPREFIX="/home/linuxbrew/.linuxbrew/bin/" \
    HOMEBREW_NO_ANALYTICS="1" \
    HOMEBREW_NO_AUTO_UPDATE="1"
# TODO: Make ruby version dynamic
ENV PATH="/.rbenv/versions/brew/bin:${PATH}"
RUN touch '/.dockerenv' && \
    if [ "$(uname -m)" = x86_64  ]; then \
        sh './sanity-check.sh' && \
    true; fi && \
    find '/home/linuxbrew/.linuxbrew/var/homebrew/locks' -mindepth 1 -maxdepth 1 -delete && \
    chmod 1777 '/home/linuxbrew/.linuxbrew/var/homebrew/locks'

### CLI ###

FROM --platform=${BUILDPLATFORM} node:26.14.0-slim@sha256:0266f6c9d930c7e62881a56f737231ea23fc02b0e96703da0784a09032f71389 AS cli__base
WORKDIR /app/cli
COPY cli/package.json cli/package-lock.json ./
RUN NODE_OPTIONS=--dns-result-order=ipv4first npm ci --no-audit --no-fund --no-progress --no-save --loglevel=error && \
    npx modclean --patterns default:safe --run --error-halt && \
    npx node-prune
COPY cli/tsconfig.json cli/rollup.config.js ./
COPY cli/src/ ./src/
RUN npm run build && \
    npm prune --production

FROM --platform=${BUILDPLATFORM} directory_optimizer__base AS cli__optimize
WORKDIR /app/cli
COPY utils/optimize/optimize-nodejs.sh /optimizations/
COPY --from=cli__base /app/cli/node_modules ./node_modules
RUN sh '/optimizations/optimize-nodejs.sh'

FROM --platform=${BUILDPLATFORM} debian:13.8-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS cli__final
WORKDIR /app/cli
COPY --from=cli__base /app/cli/dist ./dist
COPY --from=cli__optimize /app/cli/node_modules ./node_modules

### AZLint binaries ###
FROM --platform=${BUILDPLATFORM} debian:13.8-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS azlint__bin
WORKDIR /app
# hadolint ignore=SC2016
RUN printf '%s\n%s\n%s\n' '#!/bin/sh' 'set -euf' 'exec node '\''/app/cli/dist/main.js'\'' "${@}"' >'./azlint' && \
    printf '%s\n%s\n%s\n' '#!/bin/sh' 'set -euf' 'exec azlint fmt "${@}"' >'./fmt' && \
    printf '%s\n%s\n%s\n' '#!/bin/sh' 'set -euf' 'exec azlint lint "${@}"' >'./lint' && \
    chmod a+x './azlint' './fmt' './lint'

# prefinal #
FROM debian:13.8-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS prefinal
RUN apt-get update -qq && \
    DEBIAN_FRONTEND=noninteractive DEBCONF_TERSE=yes DEBCONF_NOWARNINGS=yes apt-get install -qq --yes --no-install-recommends --no-install-suggests \
        moreutils curl git libxml2-utils \
        bmake make \
        nodejs npm \
        php php-mbstring \
        python-is-python3 python3 python3-pip \
        bash dash ksh ksh93u+m mksh posh zsh \
        >'/dev/null' && \
    rm -rf /var/lib/apt/lists/*
COPY --from=linters__brew__final /home/linuxbrew /home/linuxbrew
COPY --from=linters__brew__final /.rbenv/versions /.rbenv/versions
COPY --from=linters__ruby__final /.rbenv/versions /.rbenv/versions
COPY --from=azlint__bin /app/azlint /app/fmt /app/lint /app/bin/
WORKDIR /app
COPY VERSION.txt ./
WORKDIR /app/cli
COPY --from=cli__final /app/cli/dist ./dist
COPY --from=cli__final /app/cli/node_modules ./node_modules
COPY cli/src/shell-dry-run.sh cli/src/shell-dry-run-utils.sh ./dist/
WORKDIR /app/linters
COPY linters/Gemfile linters/Gemfile.lock linters/composer.json ./
COPY --from=linters__php__composer__final /app/linters/vendor ./vendor
COPY --from=linters__nodejs__final /app/node_modules ./node_modules
COPY --from=linters__python__final /app/python-vendor ./python-vendor
COPY --from=linters__ruby__final /app/bundle ./bundle
COPY --from=linters__ruby__final /.rbenv /.rbenv
WORKDIR /app/linters/bin
COPY --from=linters__php__composer__final /app/bin ./
COPY --from=linters__haskell__final /app/bin ./
COPY --from=linters__go__final /app/bin ./
COPY --from=linters__rust__all__final /app/bin ./
COPY --from=linters__custom__circleci__final /app/bin ./
COPY --from=linters__shell__loksh__final /app/bin ./
COPY --from=linters__shell__oksh__final /app/bin ./
WORKDIR /app-tmp
ENV COMPOSER_ALLOW_SUPERUSER="1" \
    HOMEBREW_NO_ANALYTICS="1" \
    HOMEBREW_NO_AUTO_UPDATE="1" \
    PATH="${PATH}:/app/linters/bin:/home/linuxbrew/.linuxbrew/bin" \
    PIP_DISABLE_PIP_VERSION_CHECK="1" \
    PIP_ROOT_USER_ACTION="ignore"
COPY utils/sanity-check/system.sh ./sanity-check.sh
RUN chronic sh './sanity-check.sh'

### Final stage ###

FROM debian:13.8-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0
ARG UID="1000"
ARG GID="1000"
RUN find '/' -type f -not -path '/proc/*' -not -path '/sys/*' >'/filelist.txt' 2>'/dev/null' && \
    apt-get update -qq && \
    DEBIAN_FRONTEND=noninteractive DEBCONF_TERSE=yes DEBCONF_NOWARNINGS=yes apt-get install -qq --yes --no-install-recommends --no-install-suggests \
        curl git libxml2-utils libyaml-0-2 \
        bmake make \
        php php-mbstring \
        python-is-python3 python3 python3-pip \
        bash dash ksh ksh93u+m mksh posh zsh \
        >'/dev/null' && \
    curl -fsSL 'https://deb.nodesource.com/setup_lts.x' -o '/tmp/nodesource_setup.sh' && \
    bash '/tmp/nodesource_setup.sh' && \
    DEBIAN_FRONTEND=noninteractive DEBCONF_TERSE=yes DEBCONF_NOWARNINGS=yes apt-get install -qq --yes --no-install-recommends --no-install-suggests \
        nodejs \
        >'/dev/null' && \
    rm -f '/tmp/nodesource_setup.sh' && \
    rm -rf /var/lib/apt/lists/* '/var/log/apt' /var/log/dpkg* '/var/cache/apt' '/usr/share/zsh/vendor-completions' && \
    find '/usr/share/bug' '/usr/share/doc' '/var/cache' '/var/lib/apt' '/var/log' -type f | while read -r file; do \
        if ! grep -- "${file}" <'/filelist.txt' >'/dev/null'; then \
            rm -f "${file}" && \
        true; fi && \
    true; done && \
    rm -f '/filelist.txt' && \
    git config --system --add safe.directory '*' && \
    git config --global --add safe.directory '*' && \
    mkdir -p '/root/.cache/Homebrew' '/root/.cache/proselint' '/root/.npm' && \
    groupadd --gid "${GID}" azlint && \
    useradd --no-log-init --create-home --home '/home/azlint' --uid "${UID}" --gid "${GID}" --shell '/bin/sh' azlint && \
    su - azlint -c "git config --global --add safe.directory '*'" && \
    su - azlint -c "mkdir -p '/home/azlint/.cache/Homebrew' '/home/azlint/.cache/proselint' '/home/azlint/.npm'"
COPY --from=prefinal --chown=azlint:azlint /home/linuxbrew /home/linuxbrew
COPY --from=prefinal --chown=azlint:azlint /.rbenv/versions /.rbenv/versions
COPY --from=prefinal --chown=azlint:azlint /app/ /app/
ENV NODE_OPTIONS="--dns-result-order=ipv4first" \
    PATH="${PATH}:/app/bin:/usr/local/go/bin:/home/linuxbrew/.linuxbrew/bin" \
    PIP_DISABLE_PIP_VERSION_CHECK="1" \
    PIP_ROOT_USER_ACTION="ignore" \
    PYTHONDONTWRITEBYTECODE="1"
USER azlint
WORKDIR /project
ENTRYPOINT ["azlint"]
CMD []
