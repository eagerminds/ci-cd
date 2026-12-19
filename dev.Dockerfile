# syntax=docker/dockerfile:1
# -----------------------------------------------------------------------------
# Development container of this repository: everything `make check` needs
# (bash 5, git, jq, yq, zip, shellcheck, Helm, actionlint) plus the Docker CLI to
# build the runner images with the socket of the machine. Nothing else has to
# be installed locally:
#
#   docker compose run --rm dev make check
# -----------------------------------------------------------------------------
FROM debian:bookworm-slim

ARG HELM_VERSION=v4.0.0
ARG ACTIONLINT_VERSION=1.7.7
ARG DOCKER_VERSION=29.10.1
ARG BUILDX_VERSION=v0.39.1
ARG YQ_VERSION=v4.55.1

SHELL ["/bin/bash", "-o", "pipefail", "-c"]
RUN export DEBIAN_FRONTEND=noninteractive \
 && apt-get update -qq \
 && apt-get install -y -qq --no-install-recommends \
      bash ca-certificates curl git jq make shellcheck unzip zip >/dev/null \
 && rm -rf /var/lib/apt/lists/* \
 && arch="$(dpkg --print-architecture)" \
 && tmp="$(mktemp -d)" && cd "$tmp" \
 && helm_tgz="helm-${HELM_VERSION}-linux-${arch}.tar.gz" \
 && curl -fsSLo "$helm_tgz" "https://get.helm.sh/${helm_tgz}" \
 && curl -fsSLo "$helm_tgz.sha256sum" "https://get.helm.sh/${helm_tgz}.sha256sum" \
 && sha256sum -c "$helm_tgz.sha256sum" >/dev/null \
 && tar -xzf "$helm_tgz" && install -m 0755 "linux-${arch}/helm" /usr/local/bin/helm \
 && al_tgz="actionlint_${ACTIONLINT_VERSION}_linux_${arch}.tar.gz" \
 && curl -fsSLo "$al_tgz" "https://github.com/rhysd/actionlint/releases/download/v${ACTIONLINT_VERSION}/${al_tgz}" \
 && curl -fsSLo checksums.txt "https://github.com/rhysd/actionlint/releases/download/v${ACTIONLINT_VERSION}/actionlint_${ACTIONLINT_VERSION}_checksums.txt" \
 && grep " ${al_tgz}\$" checksums.txt | sha256sum -c - >/dev/null \
 && tar -xzf "$al_tgz" actionlint && install -m 0755 actionlint /usr/local/bin/actionlint \
 && case "$arch" in amd64) darch=x86_64 ;; arm64) darch=aarch64 ;; esac \
 && curl -fsSLo docker.tgz "https://download.docker.com/linux/static/stable/${darch}/docker-${DOCKER_VERSION}.tgz" \
 && tar -xzf docker.tgz docker/docker && install -m 0755 docker/docker /usr/local/bin/docker \
 && buildx="buildx-${BUILDX_VERSION}.linux-${arch}" \
 && curl -fsSLo "$buildx" "https://github.com/docker/buildx/releases/download/${BUILDX_VERSION}/${buildx}" \
 && curl -fsSLo buildx-checksums.txt "https://github.com/docker/buildx/releases/download/${BUILDX_VERSION}/checksums.txt" \
 && grep " \*\?${buildx}\$" buildx-checksums.txt | sed 's/ \*/  /' | sha256sum -c - >/dev/null \
 && install -D -m 0755 "$buildx" /usr/local/lib/docker/cli-plugins/docker-buildx \
 && yq_bin="yq_linux_${arch}" \
 && curl -fsSLo "$yq_bin" "https://github.com/mikefarah/yq/releases/download/${YQ_VERSION}/${yq_bin}" \
 && curl -fsSLo yq-checksums "https://github.com/mikefarah/yq/releases/download/${YQ_VERSION}/checksums-bsd" \
 && grep "^SHA256 (${yq_bin}) = " yq-checksums | sed -E 's/^SHA256 \((.*)\) = ([0-9a-f]{64})$/\2  \1/' | sha256sum -c - >/dev/null \
 && install -m 0755 "$yq_bin" /usr/local/bin/yq \
 && cd / && rm -rf "$tmp" \
 # The repository is mounted with the owner of the machine: let git read it.
 && git config --system safe.directory '*'

WORKDIR /src
CMD ["bash"]
