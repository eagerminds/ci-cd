#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# Installs the tools shared by every cicd runner image (Debian/Ubuntu based):
# git, jq, zip, curl and the rest from the distribution, and, from the "tools"
# stage of images/Dockerfile (download-tools.sh, mounted in CICD_TOOLS_DIR), the
# Docker CLI (with buildx), AWS CLI v2 and, when the image needs them, kubectl,
# Helm and SonarScanner CLI.
# -----------------------------------------------------------------------------
set -Eeuo pipefail

tools="${CICD_TOOLS_DIR:-/tmp/cicd-tools}"
INSTALL_DEPLOY_TOOLS="${INSTALL_DEPLOY_TOOLS:-true}"
INSTALL_SONAR_SCANNER="${INSTALL_SONAR_SCANNER:-true}"
[[ -f "$tools/versions.txt" ]] || { echo "No tools in ${tools} (the tools stage of images/Dockerfile)" >&2; exit 1; }

export DEBIAN_FRONTEND=noninteractive
# Retry the downloads of apt, here and in the scripts of each technology: a
# mirror that is syncing ("File has unexpected size") fails for a while.
echo 'Acquire::Retries "5";' > /etc/apt/apt.conf.d/80-cicd-retries
for attempt in 1 2 3 4 5; do
  apt-get update -qq && break
  (( attempt < 5 )) || exit 1
  echo "apt-get update failed (attempt ${attempt}); retrying in 30 s" >&2
  sleep 30
done
apt-get install -y -qq --no-install-recommends \
  bash ca-certificates curl git gnupg jq make openssh-client tar unzip zip less groff-base >/dev/null
rm -rf /var/lib/apt/lists/*

# AWS CLI v2, with the layout of its installer.
cp -a "$tools/aws-cli" /usr/local/aws-cli
ln -sf /usr/local/aws-cli/v2/current/bin/aws /usr/local/bin/aws
ln -sf /usr/local/aws-cli/v2/current/bin/aws_completer /usr/local/bin/aws_completer
aws --version

# Docker CLI (the engine is the one of the machine, through its socket) and buildx.
install -m 0755 "$tools/bin/docker" /usr/local/bin/docker
install -D -m 0755 "$tools/cli-plugins/docker-buildx" /usr/local/lib/docker/cli-plugins/docker-buildx
docker --version
docker buildx version

keep="aws|docker|buildx"
if [[ "$INSTALL_DEPLOY_TOOLS" == true ]]; then
  install -m 0755 "$tools/bin/kubectl" /usr/local/bin/kubectl
  install -m 0755 "$tools/bin/helm" /usr/local/bin/helm
  keep+="|kubectl|helm"
fi

# SonarScanner CLI (bundles its own JRE). Java/.NET use their own scanners.
if [[ "$INSTALL_SONAR_SCANNER" == true ]]; then
  cp -a "$tools/sonar-scanner" /opt/sonar-scanner
  ln -sf /opt/sonar-scanner/bin/sonar-scanner /usr/local/bin/sonar-scanner
  keep+="|sonar-scanner"
fi

# Record tool versions for traceability (cicd info shows them too).
grep -E "^(${keep})=" "$tools/versions.txt" > /opt/cicd-tools.txt
