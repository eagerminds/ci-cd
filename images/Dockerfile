# syntax=docker/dockerfile:1
# -----------------------------------------------------------------------------
# cicd runner image (single parameterized Dockerfile for every technology).
# Build context: repository root. Built by scripts/build-images.sh from
# images/matrix.txt (for linux/amd64 and linux/arm64) and published to
# ghcr.io/eagerminds/cicd-<tech>; do not build by hand for production use.
# -----------------------------------------------------------------------------
ARG BASE_IMAGE=debian:bookworm-slim

# --- tools: the binaries shared by every image ---------------------------------
# Downloaded once per architecture for all the images (this stage does not
# depend on their base image, so its cache is shared), on the platform of the
# builder: a multi-platform build downloads the arm64 binaries without
# emulating anything.
FROM --platform=$BUILDPLATFORM debian:bookworm-slim AS tools
ARG TARGETARCH
ARG KUBECTL_VERSION
ARG HELM_VERSION
ARG SONAR_SCANNER_VERSION
ARG AWSCLI_VERSION
ARG DOCKER_VERSION
ARG BUILDX_VERSION
SHELL ["/bin/bash", "-o", "pipefail", "-c"]
RUN apt-get update -qq \
 && apt-get install -y -qq --no-install-recommends ca-certificates curl unzip >/dev/null \
 && rm -rf /var/lib/apt/lists/*
COPY images/common/download-tools.sh /tmp/
RUN bash /tmp/download-tools.sh "${TARGETARCH}" /out

# --- the runner image ----------------------------------------------------------
FROM ${BASE_IMAGE}
ARG BASE_IMAGE

ARG TECH=base
ARG INSTALL_DEPLOY_TOOLS=false
ARG INSTALL_SONAR_SCANNER=true
ARG INSTALL_BROWSERS=false

USER root
SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# Two layers, so the cache of the common tools survives a change in the script
# of a technology, and each image only copies its own script (a change in
# php.sh does not rebuild the java images). The tools come from the tools
# stage, mounted only during the RUN: the image keeps just what it installs.
COPY images/common/install-tools.sh /tmp/cicd-install/
RUN --mount=type=bind,from=tools,source=/out,target=/tmp/cicd-tools \
    INSTALL_DEPLOY_TOOLS="${INSTALL_DEPLOY_TOOLS}" INSTALL_SONAR_SCANNER="${INSTALL_SONAR_SCANNER}" \
    bash /tmp/cicd-install/install-tools.sh \
 && rm -rf /tmp/cicd-install

COPY images/tech/${TECH}.sh /tmp/cicd-install/
RUN INSTALL_BROWSERS="${INSTALL_BROWSERS}" bash "/tmp/cicd-install/${TECH}.sh" \
 && rm -rf /tmp/cicd-install

ENV PATH="/root/.dotnet/tools:${PATH}" \
    CICD_HOME=/opt/cicd \
    DOTNET_CLI_TELEMETRY_OPTOUT=1 \
    DOTNET_NOLOGO=1 \
    AWS_PAGER="" \
    COMPOSER_ALLOW_SUPERUSER=1 \
    PIP_ROOT_USER_ACTION=ignore \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    POETRY_VIRTUALENVS_IN_PROJECT=true \
    UV_LINK_MODE=copy

# The toolkit, in layers of their own (--link): a change in it does not need the
# layers of the tools, so CI neither downloads nor extracts them.
COPY --link toolkit/ /opt/cicd/
COPY --link charts/ /opt/cicd/charts/
COPY --link LICENSE NOTICE /opt/cicd/
# Smoke test: the toolkit runs in this image. It runs again only when the tools
# or the toolkit change, not with every version.
RUN chmod +x /opt/cicd/bin/cicd \
 && ln -sf /opt/cicd/bin/cicd /usr/local/bin/cicd \
 && cicd --version \
 # The project is mounted with the owner of the machine or the runner: let git read it.
 && git config --system safe.directory '*'

# The project is mounted here locally; the cicd action mounts the workspace at its own path.
WORKDIR /workspace

# The version changes with every development build: declared here, after every
# step that changes the filesystem (RUN, WORKDIR), so it does not invalidate
# them, and written by a layer of its own (--link) that does not need the ones
# below.
ARG TOOLKIT_VERSION=0.0.0-dev
LABEL org.opencontainers.image.title="cicd-${TECH}" \
      org.opencontainers.image.description="Eagerminds corporate CI/CD runner (${TECH})" \
      org.opencontainers.image.version="${TOOLKIT_VERSION}" \
      org.opencontainers.image.vendor="Eagerminds DevOps" \
      org.opencontainers.image.licenses="Apache-2.0" \
      org.opencontainers.image.base.name="${BASE_IMAGE}"
# The version of the toolkit in this image (X.Y.Z, or X.Y.Z-dev.N from main).
COPY --link <<EOF /opt/cicd/VERSION
${TOOLKIT_VERSION}
EOF
CMD ["bash"]
