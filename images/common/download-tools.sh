#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# Downloads the tools shared by every cicd runner image, for one architecture,
# into OUT: the Docker CLI (with buildx), AWS CLI v2, kubectl, Helm and
# SonarScanner CLI. Runs in the "tools" stage of images/Dockerfile, once per
# architecture for all the images (the stage does not depend on their base
# image), on the platform of the builder: nothing here runs the binaries, so a
# multi-platform build does not emulate it. install-tools.sh copies what each
# image needs.
#
#   download-tools.sh <amd64|arm64> OUT
#
# Versions are pinned through build arguments (see images/versions.env).
# -----------------------------------------------------------------------------
set -Eeuo pipefail

: "${KUBECTL_VERSION:?}" "${HELM_VERSION:?}" "${SONAR_SCANNER_VERSION:?}" "${AWSCLI_VERSION:?}" \
  "${DOCKER_VERSION:?}" "${BUILDX_VERSION:?}"
arch="${1:?architecture (amd64 or arm64)}" out="${2:?output directory}"
case "$arch" in
  amd64) aws_arch=x86_64; sonar_arch=linux-x64; docker_arch=x86_64 ;;
  arm64) aws_arch=aarch64; sonar_arch=linux-aarch64; docker_arch=aarch64 ;;
  *) echo "Unsupported architecture: $arch" >&2; exit 1 ;;
esac

mkdir -p "$out/bin" "$out/cli-plugins"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"

# AWS CLI v2: the layout of its installer (aws/install), which runs the binary
# and so cannot be used for another architecture: /usr/local/aws-cli/v2/<version>
# with dist/, bin/ and the "current" link.
curl -fsSLo awscliv2.zip "https://awscli.amazonaws.com/awscli-exe-linux-${aws_arch}-${AWSCLI_VERSION}.zip"
unzip -q awscliv2.zip
aws_dir="$out/aws-cli/v2/${AWSCLI_VERSION}"
mkdir -p "$aws_dir/bin"
cp -r aws/dist "$aws_dir/dist"
ln -s ../dist/aws "$aws_dir/bin/aws"
ln -s ../dist/aws_completer "$aws_dir/bin/aws_completer"
ln -s "/usr/local/aws-cli/v2/${AWSCLI_VERSION}" "$out/aws-cli/v2/current"

# Docker CLI (static binary; the engine is the one of the machine, through its
# socket) and the buildx plugin for `docker build` with BuildKit.
curl -fsSLo docker.tgz "https://download.docker.com/linux/static/stable/${docker_arch}/docker-${DOCKER_VERSION}.tgz"
tar -xzf docker.tgz docker/docker
install -m 0755 docker/docker "$out/bin/docker"
buildx="buildx-${BUILDX_VERSION}.linux-${arch}"
curl -fsSLo "$buildx" "https://github.com/docker/buildx/releases/download/${BUILDX_VERSION}/${buildx}"
curl -fsSLo buildx-checksums.txt "https://github.com/docker/buildx/releases/download/${BUILDX_VERSION}/checksums.txt"
grep " \*\?${buildx}\$" buildx-checksums.txt | sed 's/ \*/  /' | sha256sum -c - >/dev/null
install -m 0755 "$buildx" "$out/cli-plugins/docker-buildx"

# kubectl (checksum verified)
curl -fsSLo kubectl "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/${arch}/kubectl"
curl -fsSLo kubectl.sha256 "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/${arch}/kubectl.sha256"
echo "$(cat kubectl.sha256)  kubectl" | sha256sum -c - >/dev/null
install -m 0755 kubectl "$out/bin/kubectl"

# Helm (checksum verified)
helm_tgz="helm-${HELM_VERSION}-linux-${arch}.tar.gz"
curl -fsSLo "$helm_tgz" "https://get.helm.sh/${helm_tgz}"
curl -fsSLo "$helm_tgz.sha256sum" "https://get.helm.sh/${helm_tgz}.sha256sum"
sha256sum -c "$helm_tgz.sha256sum" >/dev/null
tar -xzf "$helm_tgz"
install -m 0755 "linux-${arch}/helm" "$out/bin/helm"

# SonarScanner CLI (bundles its own JRE). Java/.NET use their own scanners.
curl -fsSLo sonar.zip "https://binaries.sonarsource.com/Distribution/sonar-scanner-cli/sonar-scanner-cli-${SONAR_SCANNER_VERSION}-${sonar_arch}.zip"
unzip -q sonar.zip
mv "sonar-scanner-${SONAR_SCANNER_VERSION}-${sonar_arch}" "$out/sonar-scanner"

# The versions, recorded by install-tools.sh in each image.
cat > "$out/versions.txt" <<EOF
aws=aws-cli/${AWSCLI_VERSION}
docker=${DOCKER_VERSION}
buildx=${BUILDX_VERSION}
kubectl=${KUBECTL_VERSION}
helm=${HELM_VERSION}
sonar-scanner=${SONAR_SCANNER_VERSION}
EOF
