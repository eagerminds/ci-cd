#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# Builds (and optionally pushes) the cicd runner images from images/matrix.txt.
# Runs in the development container (docker compose run --rm dev make images)
# or in the images workflow; it only needs Docker with buildx.
#
#   scripts/build-images.sh [--push [--digests DIR] | --merge DIR | --promote X.Y.Z-dev.N]
#                           [--filter IMAGE[:TOOLCHAIN][,…]] [--jobs N]
#                           [--registry REGISTRY/OWNER] [--platforms linux/amd64,linux/arm64]
#                           [--channel release|dev] [--version X.Y.Z-dev.N]
#                           [--cache-registry REGISTRY/OWNER]
#
#   --filter php            every toolchain of an image; php:8.5,node:26 selects lines
#   --jobs N                images built at the same time (default 4, or
#                           CICD_IMAGES_JOBS); each one logs to build/images/<image>-<toolchain>.log
#   --digests DIR           with --push and one platform: push each image by digest,
#                           without tags, and write the digest to DIR/<image>-<toolchain>/<os>-<arch>
#   --merge DIR             build nothing: publish the tags of each image as one
#                           manifest for --platforms, from the digests in DIR
#   --promote X.Y.Z-dev.N   release channel: publish each image of the release
#                           from that development version of it (same content),
#                           with only its version rewritten (the label and the
#                           layer of /opt/cicd/VERSION); nothing is executed, so
#                           both platforms are published from any runner
#
# Tags (release channel, tag v1.4.2 with VERSION=1.4.2):
#   ghcr.io/eagerminds/cicd-base:1.4.2  …:1.4  …:1
#   ghcr.io/eagerminds/cicd-java:21-1.4.2  …:21-1.4  …:21-1
# Tags (dev channel, builds from main; the version comes from `cicd version`,
# e.g. 1.4.3-dev.57, or from --version / CICD_IMAGES_VERSION):
#   cicd-base:1.4.3-dev.57 and the moving cicd-base:dev
#   cicd-java:21-1.4.3-dev.57 and the moving cicd-java:21-dev
#
# Without --push, every image is built for the platform of the machine, loaded
# into Docker and smoke tested there. With --push it is built for every platform
# and pushed as one manifest, without loading it into Docker: the smoke test of
# images/Dockerfile runs during the build, and an unchanged layer of the tools is
# neither downloaded nor extracted (the toolkit and the version are layers of
# their own).
# The images workflow builds each platform on a runner of that architecture
# instead (nothing emulated): --digests pushes them untagged, and --merge then
# publishes the tags of both.
# Images are independent (one base image each), so they are built in parallel:
# a queue of --jobs builds, each with its own log; a failure does not stop the
# others, and its log is shown at the end. CICD_IMAGES_PROGRESS=N shows every N
# seconds the step each running build is in (default 300 in GitHub Actions,
# where the logs are only seen at the end; 0 elsewhere). The tools they share
# are downloaded once per architecture (the tools stage of images/Dockerfile).
#
# Cache: locally, the one of Docker. In CI every run starts empty, so the
# published images (<toolchain>-dev, and the major tag of a release) are the
# cache: they carry the cache metadata (inline cache), so an unchanged layer is
# neither rebuilt nor uploaded, and no extra storage is used. With --push they
# come from --registry; --cache-registry (or CICD_IMAGES_CACHE_REGISTRY) takes
# them from another registry, also without --push (the base image that the ci
# workflow builds for cicd-local). A missing image is only a cache miss.
# CICD_IMAGES_REGISTRY_CACHE=false turns it off. With --push,
# CICD_IMAGES_PRUNE_TO=15gb trims the build cache after each image (runners with
# little disk).
# -----------------------------------------------------------------------------
set -Eeuo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

push=false filter="" jobs="${CICD_IMAGES_JOBS:-4}" platforms="${CICD_IMAGES_PLATFORMS:-linux/amd64,linux/arm64}"
registry="${CICD_IMAGES_REGISTRY:-ghcr.io/eagerminds}"
channel="${CICD_IMAGES_CHANNEL:-}" version="${CICD_IMAGES_VERSION:-}"
cache_registry="${CICD_IMAGES_CACHE_REGISTRY:-}"
digests="" merge_dir="" promote=""
beat="${CICD_IMAGES_PROGRESS:-$([[ -n "${GITHUB_ACTIONS:-}" ]] && echo 300 || echo 0)}"
while (($#)); do
  case "$1" in
    --push) push=true; shift ;;
    --filter) filter="$2"; shift 2 ;;
    --jobs) jobs="$2"; shift 2 ;;
    --registry) registry="$2"; shift 2 ;;
    --platforms) platforms="$2"; shift 2 ;;
    --channel) channel="$2"; shift 2 ;;
    --version) version="$2"; shift 2 ;;
    --cache-registry) cache_registry="$2"; shift 2 ;;
    --digests) digests="$2"; shift 2 ;;
    --merge) merge_dir="$2"; shift 2 ;;
    --promote) promote="$2"; shift 2 ;;
    -h|--help) sed -n '3,/^# ---/p' "$0" | sed '$d'; exit 0 ;;
    *) echo "Unknown option $1" >&2; exit 2 ;;
  esac
done

[[ "$jobs" =~ ^[1-9][0-9]*$ ]] || { echo "--jobs must be a positive number (got $jobs)" >&2; exit 2; }
[[ "$beat" =~ ^[0-9]+$ ]] || { echo "CICD_IMAGES_PROGRESS must be seconds (got $beat)" >&2; exit 2; }
if [[ -n "$digests" ]]; then
  [[ "$push" == true ]] || { echo "--digests needs --push" >&2; exit 2; }
  [[ "$platforms" != *,* ]] || { echo "--digests builds one platform (got $platforms)" >&2; exit 2; }
fi
if [[ -n "$merge_dir" ]]; then
  [[ "$push" != true ]] || { echo "--merge builds nothing: without --push" >&2; exit 2; }
  [[ -d "$merge_dir" ]] || { echo "--merge: no directory $merge_dir" >&2; exit 2; }
fi
if [[ -n "$promote" ]]; then
  [[ "$push" != true && -z "$merge_dir" ]] || { echo "--promote builds nothing: without --push or --merge" >&2; exit 2; }
  [[ "$promote" =~ ^[0-9]+\.[0-9]+\.[0-9]+-dev\.[0-9]+$ ]] || { echo "--promote must be X.Y.Z-dev.N (got $promote)" >&2; exit 2; }
fi
[[ -z "$filter" || "$filter" =~ ^[a-z0-9]+(:[A-Za-z0-9._-]+)?(,[a-z0-9]+(:[A-Za-z0-9._-]+)?)*$ ]] \
  || { echo "--filter must be IMAGE[:TOOLCHAIN][,…] (got $filter)" >&2; exit 2; }

release_version="$(tr -d '[:space:]' < VERSION)"
[[ "$release_version" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]] || { echo "VERSION must be X.Y.Z (got $release_version)" >&2; exit 2; }
major="${BASH_REMATCH[1]}" minor="${BASH_REMATCH[2]}"
if [[ -z "$channel" ]]; then
  if [[ "${GITHUB_REF_TYPE:-}" == tag && "${GITHUB_REF_NAME:-}" == "v${release_version}" ]]; then channel=release; else channel=dev; fi
fi
[[ "$channel" == release || "$channel" == dev ]] || { echo "--channel must be release or dev" >&2; exit 2; }
[[ -z "$promote" || "$channel" == release ]] || { echo "--promote publishes a release: in the release channel (tag v${release_version}, or --channel release)" >&2; exit 2; }
if [[ "$channel" == release ]]; then
  version="$release_version"
else
  # Dogfooding: the same development version as any project (<next>-dev.<build>).
  [[ -n "$version" ]] || version="$(toolkit/bin/cicd version --tech generic)"
  [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+-dev\.[0-9]+$ ]] || { echo "Development version must be X.Y.Z-dev.N (got $version)" >&2; exit 2; }
fi
# Images used as cache: those of --registry when pushing, unless another one is
# given.
[[ -n "$cache_registry" || "$push" != true ]] || cache_registry="$registry"
[[ "${CICD_IMAGES_REGISTRY_CACHE:-true}" == true ]] || cache_registry=""
revision="${GITHUB_SHA:-$(git rev-parse HEAD 2>/dev/null || echo unknown)}"
source_url="${GITHUB_SERVER_URL:-https://github.com}/${GITHUB_REPOSITORY:-eagerminds/ci-cd}"

# Pinned tool versions
declare -a tool_args=()
while IFS='=' read -r k v; do
  [[ -z "$k" || "$k" == \#* ]] && continue
  tool_args+=(--build-arg "${k}=${v}")
done < images/versions.env

# Whether a matrix line (image, toolchain) is selected by --filter.
selected() {
  local image="$1" toolchain="$2" item
  [[ -z "$filter" ]] && return 0
  for item in ${filter//,/ }; do
    [[ "$item" == "$image" || "$item" == "${image}:${toolchain}" ]] && return 0
  done
  return 1
}

# Sets repo, prefix (of its tags) and tags (those it is published with) of an
# image, in the caller's variables.
image_ref() {
  local image="$1" toolchain="$2"
  repo="${registry}/cicd-${image}" prefix=""
  [[ "$toolchain" == "-" ]] || prefix="${toolchain}-"
  if [[ "$channel" == release ]]; then
    tags=("${repo}:${prefix}${version}" "${repo}:${prefix}${major}.${minor}" "${repo}:${prefix}${major}")
  else
    tags=("${repo}:${prefix}${version}" "${repo}:${prefix}dev")
  fi
}

# Builds, smoke tests and (with --push) pushes one image. Its output goes to the
# log of the caller.
build_image() {
  local image="$1" toolchain="$2" rest="$3" name="$4" kv t repo prefix
  local -a args=(--build-arg "TECH=${image}" --build-arg "TOOLKIT_VERSION=${version}")
  for kv in $rest; do args+=(--build-arg "$kv"); done
  case "$image" in java|dotnet) args+=(--build-arg INSTALL_SONAR_SCANNER=false) ;; esac
  args+=(
    --label "org.opencontainers.image.revision=${revision}"
    --label "org.opencontainers.image.source=${source_url}"
  )

  local -a tags=()
  image_ref "$image" "$toolchain"
  local -a tag_args=()
  for t in "${tags[@]}"; do tag_args+=(--tag "$t"); done

  # The published images of this toolchain as cache (a missing tag, as in the
  # first run, is only a cache miss).
  local -a cache_args=()
  if [[ -n "$cache_registry" ]]; then
    local cache_repo="${cache_registry}/cicd-${image}"
    cache_args=(--cache-from "type=registry,ref=${cache_repo}:${prefix}dev")
    [[ "$channel" != release ]] || cache_args+=(--cache-from "type=registry,ref=${cache_repo}:${prefix}${major}")
  fi

  if [[ "$push" != true ]]; then
    echo "==> Building ${tags[0]}"
    docker buildx build --progress plain --file images/Dockerfile --load \
      "${cache_args[@]}" "${tool_args[@]}" "${args[@]}" "${tag_args[@]}" .
    # Smoke test of the loaded image: the toolkit and the Docker CLI run in it.
    docker run --rm "${tags[0]}" bash -c 'cicd --version && docker --version >/dev/null'
  else
    # Straight to the registry, without loading the image into Docker: that
    # would download and extract every layer, also the unchanged ones that the
    # registry already has. The image tests itself while it is built (the
    # smoke test of images/Dockerfile), and carries its cache metadata for the
    # next run.
    local -a push_cache=("${cache_args[@]}")
    (( ${#cache_args[@]} == 0 )) || push_cache+=(--cache-to type=inline)
    if [[ -n "$digests" ]]; then
      # Untagged: --merge publishes the tags once every platform is pushed.
      local meta digest
      meta="$(mktemp)"
      echo "==> Building ${repo} for ${platforms} and pushing it by digest"
      docker buildx build --progress plain --file images/Dockerfile --platform "$platforms" \
        --output "type=image,name=${repo},push-by-digest=true,name-canonical=true,push=true" \
        --metadata-file "$meta" "${push_cache[@]}" "${tool_args[@]}" "${args[@]}" .
      digest="$(grep -o '"containerimage.digest": *"sha256:[0-9a-f]*"' "$meta" | grep -o 'sha256:[0-9a-f]*')"
      rm -f "$meta"
      [[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]] || { echo "No digest in the build metadata" >&2; return 1; }
      mkdir -p "${digests}/${name}"
      echo "$digest" > "${digests}/${name}/${platforms//\//-}"
      echo "Pushed ${repo}@${digest}"
    else
      echo "==> Building ${tags[0]} for ${platforms} and pushing it"
      docker buildx build --progress plain --file images/Dockerfile --platform "$platforms" --push \
        "${push_cache[@]}" "${tool_args[@]}" "${args[@]}" "${tag_args[@]}" .
    fi
    # The build cache beyond CICD_IMAGES_PRUNE_TO (unset: kept) only takes disk
    # (CI runners).
    if [[ -n "${CICD_IMAGES_PRUNE_TO:-}" ]]; then
      docker buildx prune --force --max-used-space "$CICD_IMAGES_PRUNE_TO" >/dev/null \
        || echo "::warning::could not trim the build cache"
    fi
  fi
}

# Publishes the tags of one image as a manifest for every platform of
# --platforms, from the digests that --digests wrote for each one.
merge_image() {
  local image="$1" toolchain="$2" name="$3" p file digest repo prefix t
  local -a tags=() sources=() missing=() tag_args=()
  image_ref "$image" "$toolchain"
  for p in ${platforms//,/ }; do
    file="${merge_dir}/${name}/${p//\//-}"
    digest="$(cat "$file" 2>/dev/null || true)"
    if [[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]]; then sources+=("${repo}@${digest}"); else missing+=("$p"); fi
  done
  if (( ${#missing[@]} )); then
    echo "No image pushed for ${missing[*]}: its build failed or did not run" >&2
    return 1
  fi
  for t in "${tags[@]}"; do tag_args+=(--tag "$t"); done
  echo "==> Publishing ${tags[*]}"
  docker buildx imagetools create "${tag_args[@]}" "${sources[@]}"
  docker buildx imagetools inspect "${tags[0]}"
}

# Publishes one image of the release from the development image with the same
# content: a new image on top of it with the version of the release (label and
# /opt/cicd/VERSION, the last layer of images/Dockerfile). FROM and COPY --link
# run nothing, so both platforms come from any runner without emulation, and
# the registry already has every layer of the development image.
promote_image() {
  local image="$1" toolchain="$2" repo prefix t
  local -a tags=() tag_args=()
  image_ref "$image" "$toolchain"
  for t in "${tags[@]}"; do tag_args+=(--tag "$t"); done
  local source="${repo}:${prefix}${promote}"
  echo "==> Publishing ${tags[*]} from ${source}"
  docker buildx build --progress plain --platform "$platforms" --push \
    --build-arg "SOURCE=${source}" --build-arg "TOOLKIT_VERSION=${version}" \
    --label "org.opencontainers.image.version=${version}" \
    --label "org.opencontainers.image.revision=${revision}" \
    "${tag_args[@]}" - <<'DOCKERFILE'
# syntax=docker/dockerfile:1
ARG SOURCE
FROM ${SOURCE}
ARG TOOLKIT_VERSION
COPY --link <<EOF /opt/cicd/VERSION
${TOOLKIT_VERSION}
EOF
DOCKERFILE
  docker buildx imagetools inspect "${tags[0]}"
}

declare -a names=() lines=()
while read -r image toolchain rest; do
  [[ -z "${image:-}" || "$image" == \#* ]] && continue
  selected "$image" "$toolchain" || continue
  # The name of the log: image-toolchain, or just the image without toolchain (base).
  if [[ "$toolchain" == "-" ]]; then names+=("$image"); else names+=("${image}-${toolchain}"); fi
  lines+=("$image $toolchain $rest")
done < images/matrix.txt
(( ${#names[@]} > 0 )) || { echo "No image matched filter '${filter}'" >&2; exit 2; }

log_dir="${CICD_IMAGES_LOG_DIR:-build/images}"
mkdir -p "$log_dir"
if [[ -n "$merge_dir" ]]; then
  echo "Publishing ${#names[@]} image(s) for ${platforms} from ${merge_dir}/ (version: ${version}, channel: ${channel}); logs in ${log_dir}/"
elif [[ -n "$promote" ]]; then
  echo "Publishing ${#names[@]} image(s) for ${platforms} from ${promote}, ${jobs} at a time (version: ${version}, channel: ${channel}); logs in ${log_dir}/"
else
  echo "Building ${#names[@]} image(s), ${jobs} at a time (version: ${version}, channel: ${channel}, push: ${push}, cache: ${cache_registry:-local}); logs in ${log_dir}/"
fi

declare -A running=() started=()
declare -a failed=()
passed=0 beat_pid=""
# One line per running build: how long it has run and the last step it started.
progress() {
  local pid name elapsed phase step
  for pid in "${!running[@]}"; do
    name="${running[$pid]}"
    elapsed=$(( SECONDS - started[$name] ))
    phase="$(sed -n 's/^==> \([A-Za-z]*\).*/\1/p' "${log_dir}/${name}.log" | tail -n 1)"
    step="$(sed -n '/^#[0-9]* \[/p' "${log_dir}/${name}.log" | tail -n 1)"
    printf '  RUNNING %-24s %4dm%02ds  %s\n' "$name" $((elapsed / 60)) $((elapsed % 60)) \
      "$(cut -c1-110 <<< "${phase:-Starting}: ${step:-…}")"
  done
}
# Waits for one build to finish and reports it; meanwhile, the progress every
# $beat seconds.
reap() {
  local pid status name elapsed
  while :; do
    if (( beat > 0 )) && [[ -z "$beat_pid" ]]; then sleep "$beat" & beat_pid=$!; fi
    status=0
    wait -n -p pid "${!running[@]}" ${beat_pid:+"$beat_pid"} || status=$?
    [[ "$pid" == "$beat_pid" ]] || break
    beat_pid=""
    progress
  done
  name="${running[$pid]}"; unset "running[$pid]"
  elapsed=$(( SECONDS - started[$name] ))
  if (( status == 0 )); then
    passed=$((passed + 1))
    printf '  PASSED  %-24s %4dm%02ds\n' "$name" $((elapsed / 60)) $((elapsed % 60))
  else
    failed+=("$name")
    printf '  FAILED  %-24s %4dm%02ds  %s\n' "$name" $((elapsed / 60)) $((elapsed % 60)) "${log_dir}/${name}.log"
  fi
}

for i in "${!names[@]}"; do
  (( ${#running[@]} < jobs )) || reap
  name="${names[$i]}"
  read -r image toolchain rest <<<"${lines[$i]}"
  started[$name]=$SECONDS
  if [[ -n "$merge_dir" ]]; then
    merge_image "$image" "$toolchain" "$name" >"${log_dir}/${name}.log" 2>&1 &
  elif [[ -n "$promote" ]]; then
    promote_image "$image" "$toolchain" >"${log_dir}/${name}.log" 2>&1 &
  else
    build_image "$image" "$toolchain" "$rest" "$name" >"${log_dir}/${name}.log" 2>&1 &
  fi
  running[$!]="$name"
done
while (( ${#running[@]} > 0 )); do reap; done
[[ -z "$beat_pid" ]] || kill "$beat_pid" 2>/dev/null || true

for name in "${failed[@]}"; do
  if [[ -n "${GITHUB_ACTIONS:-}" ]]; then
    echo "::group::Log of ${name}"; cat "${log_dir}/${name}.log"; echo "::endgroup::"
    echo "::error title=Image ${name} failed::see the log of ${name} above"
  else
    echo; echo "---- last lines of ${log_dir}/${name}.log"; tail -n 40 "${log_dir}/${name}.log"
  fi
done
(( ${#failed[@]} == 0 )) || { echo "${#failed[@]} image(s) failed: ${failed[*]}" >&2; exit 1; }
if [[ -n "$merge_dir" || -n "$promote" ]]; then
  echo "Published ${passed} image(s) (version: ${version}, channel: ${channel}${promote:+, from ${promote}})"
else
  echo "Built ${passed} image(s) (version: ${version}, channel: ${channel}, push: ${push})"
fi
