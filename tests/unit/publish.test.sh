# shellcheck shell=bash
# Packaging (docker/zip), publishing and security behaviors.

_mock_docker() {
  mock docker '
case "$1" in
  info) exit 0 ;;
  image) [[ "$2" == inspect && "$3" == --format ]] && echo "123456789012.dkr.ecr.eu-west-1.amazonaws.com/demo-app@sha256:abc" ; exit 0 ;;
  login) cat >/dev/null ;;
esac'
}

_mock_aws_ecr() {
  mock aws '
case "$1 $2" in
  "sts get-caller-identity") echo "arn:aws:sts::123456789012:assumed-role/ci/s" ;;
  "ecr get-login-password") echo "SECRET-ECR-PASSWORD" ;;
  "codeartifact get-authorization-token") echo "SECRET-CA-TOKEN-123" ;;
  "codeartifact get-repository-endpoint") echo "https://eagerminds-123456789012.d.codeartifact.eu-west-1.amazonaws.com/${10}/libs/" ;;
esac'
}

test_package_docker_tags_and_labels() {
  echo "FROM scratch" > Dockerfile
  echo "1.0.0-SNAPSHOT" > VERSION
  commit_all
  github_env 9
  _mock_docker
  run_cicd package docker --build-arg FOO=bar --tag edge
  assert_status 0
  local sha="${GITHUB_SHA:0:7}"
  assert_called "docker build --file Dockerfile --tag demo-app:1.0.0-dev.9 --tag demo-app:sha-${sha} --tag demo-app:edge --tag demo-app:dev"
  assert_called "--label org.opencontainers.image.revision=${GITHUB_SHA}"
  assert_called "--build-arg APP_VERSION=1.0.0-dev.9"
  assert_called "--build-arg FOO=bar"
  assert_contains "$(cat .cicd/image.env)" "IMAGE_NAME=demo-app"
}

test_package_docker_static_site_without_dockerfile() {
  echo "1.0.0" > VERSION
  commit_all
  github_env 9
  mkdir -p .cicd/artifacts/static/contracts && echo "<html>" > .cicd/artifacts/static/index.html
  mock docker '
case "$1" in
  info) exit 0 ;;
  build) ctx="${!#}"; cp -R "$ctx" "$TEST_TMP/context" ;;
esac'
  run_cicd package docker --static --name orders-docs
  assert_status 0
  assert_called "/Dockerfile --tag orders-docs:1.0.1-dev.9"
  local ctx="$TEST_TMP/context"
  assert_file "$ctx/site/index.html"
  assert_file "$ctx/site/contracts"
  assert_contains "$(cat "$ctx/Dockerfile")" "FROM nginxinc/nginx-unprivileged:1.30.6-alpine@sha256:"
  assert_contains "$(cat "$ctx/Dockerfile")" "COPY site/ /usr/share/nginx/html/"
  assert_contains "$(cat "$ctx/nginx.conf")" "listen 8080;"
  assert_contains "$(cat "$ctx/nginx.conf")" "location = /health {"
  assert_contains "$(cat "$ctx/nginx.conf")" 'try_files $uri $uri/ =404;'
  assert_contains "$(cat "$ctx/nginx.conf")" '"~*\.(?:css|js|mjs|map|png|jpe?g|gif|svg|ico|webp|avif|woff2?|ttf)$" "public, max-age=3600";'
  rm -rf "$ctx"
  CICD_DOCKER_STATIC_BASE_IMAGE=registry.eagerminds.tech/web/nginx:1 run_cicd package docker --static --spa --source .cicd/artifacts/static
  assert_status 0
  assert_contains "$(cat "$ctx/Dockerfile")" "FROM registry.eagerminds.tech/web/nginx:1"
  assert_contains "$(cat "$ctx/nginx.conf")" 'try_files $uri $uri/ /index.html;'
  run_cicd package docker --static --source missing
  assert_status 3
}

test_package_docker_requires_docker_service() {
  echo "FROM scratch" > Dockerfile
  mock docker 'exit 1'
  run_cicd package docker
  assert_status 3
  assert_contains "$ERR" "/var/run/docker.sock"
}

test_publish_ecr_pushes_all_tags_and_masks_password() {
  echo "FROM scratch" > Dockerfile
  echo "1.0.0" > VERSION
  commit_all
  github_env 9
  aws_env
  _mock_docker
  _mock_aws_ecr
  run_cicd package docker
  run_cicd publish ecr
  assert_status 0
  local sha="${GITHUB_SHA:0:7}" reg=123456789012.dkr.ecr.eu-west-1.amazonaws.com
  assert_called "docker push ${reg}/demo-app:1.0.1-dev.9"
  assert_called "docker push ${reg}/demo-app:sha-${sha}"
  assert_called "docker login --username AWS --password-stdin ${reg}"
  assert_not_contains "$ERR" "SECRET-ECR-PASSWORD"
  assert_contains "$(cat .cicd/publish-ecr.env)" "IMAGE_REPOSITORY=${reg}/demo-app"
}

test_publish_blocked_in_pull_requests() {
  echo "1.0.0" > VERSION
  github_env
  github_pr 12
  run_cicd publish ecr
  assert_status 3
  assert_contains "$ERR" "pull request"
}

test_publish_codeartifact_maven_refuses_final_outside_release() {
  echo '<project><version>1.0.0</version></project>' > pom.xml
  commit_all
  github_env
  aws_env
  _mock_aws_ecr
  mock mvn
  export CICD_CODEARTIFACT_DOMAIN=eagerminds CICD_CODEARTIFACT_REPOSITORY=libs
  run_cicd publish codeartifact
  assert_status 3
  assert_contains "$ERR" "Refusing to publish final version"
  assert_not_called "mvn"
}

test_publish_codeartifact_maven_snapshot_token_masked() {
  echo '<project><version>1.0.0-SNAPSHOT</version></project>' > pom.xml
  commit_all
  github_env
  aws_env
  _mock_aws_ecr
  mock mvn 'cat "$4" > "$TEST_TMP/settings.xml"'
  export CICD_CODEARTIFACT_DOMAIN=eagerminds CICD_CODEARTIFACT_REPOSITORY=libs
  run_cicd publish codeartifact
  assert_status 0
  assert_called "-DaltDeploymentRepository=codeartifact::default::https://eagerminds-123456789012.d.codeartifact.eu-west-1.amazonaws.com/maven/libs/ deploy"
  assert_not_contains "$ERR" "SECRET-CA-TOKEN-123" "token printed by the toolkit"
  assert_contains "$(cat "$TEST_TMP/settings.xml")" '${env.CODEARTIFACT_AUTH_TOKEN}'
  assert_not_contains "$(cat "$TEST_TMP/settings.xml")" "SECRET-CA-TOKEN-123" "token written to disk"
}

test_publish_codeartifact_npm_prerelease_tag() {
  echo '{"name":"@eagerminds/ui","version":"1.0.0"}' > package.json
  echo '{}' > package-lock.json
  commit_all
  github_env 5
  aws_env
  _mock_aws_ecr
  mock node
  mock npm 'if [[ "$1" == version ]]; then jq --arg v "$2" ".version=\$v" package.json > p && mv p package.json; fi'
  export CICD_CODEARTIFACT_DOMAIN=eagerminds CICD_CODEARTIFACT_REPOSITORY=npm-libs
  run_cicd publish codeartifact
  assert_status 0
  assert_called "npm version 1.0.1-dev.5 --no-git-tag-version"
  assert_called "npm publish --registry https://eagerminds-123456789012.d.codeartifact.eu-west-1.amazonaws.com/npm/libs/ --tag dev"
}

test_package_zip_with_includes_and_excludes() {
  echo "1.0.0" > VERSION
  mkdir -p scripts target
  echo "x" > appspec.yml
  echo "s" > scripts/start.sh
  echo "j" > target/app.jar
  echo "l" > target/app.log
  echo "no" > README.md
  run_cicd package zip --include appspec.yml --include 'scripts' --include 'target/*' --exclude '*.log' --name bundle
  assert_status 0
  local zip
  zip="$(ls .cicd/artifacts/bundle-*.zip)"
  local listing
  listing="$(unzip -l "$zip")"
  assert_contains "$listing" "appspec.yml"
  assert_contains "$listing" "scripts/start.sh"
  assert_contains "$listing" "target/app.jar"
  assert_not_contains "$listing" "app.log"
  assert_not_contains "$listing" "README.md"
}

test_sonar_requires_token_and_masks_it() {
  echo '{"name":"web","version":"1.0.0"}' > package.json
  mkdir -p coverage && touch coverage/lcov.info
  run_cicd sonar
  assert_status 2
  assert_contains "$ERR" "SONAR_HOST_URL"
  export SONAR_HOST_URL=https://sonarcloud.io SONAR_TOKEN=squ_supersecret_token
  mock sonar-scanner
  run_cicd sonar --organization eagerminds --property sonar.exclusions=legacy/**
  assert_status 0
  assert_called "-Dsonar.projectKey=project"
  assert_called "-Dsonar.organization=eagerminds"
  assert_called "-Dsonar.qualitygate.wait=true"
  assert_called "-Dsonar.javascript.lcov.reportPaths=coverage/lcov.info"
  assert_called "-Dsonar.exclusions=legacy/**"
  assert_not_contains "$ERR" "squ_supersecret_token"
}

test_sonar_rejects_token_property() {
  echo '{"name":"web","version":"1.0.0"}' > package.json
  export SONAR_HOST_URL=https://sonar.example.com SONAR_TOKEN=abcd1234
  run_cicd sonar --property sonar.token=abcd1234
  assert_status 2
}

test_report_is_valid_json_with_traceability() {
  echo "1.0.0" > VERSION
  commit_all
  github_env 77
  export GITHUB_TRIGGERING_ACTOR=release-bot
  run_cicd build
  assert_status 0
  local r
  r="$(ls .cicd/reports/*-build.json)"
  jq -e . "$r" >/dev/null || fail "invalid JSON report"
  assert_eq "$(jq -r .build_number "$r")" "77"
  assert_eq "$(jq -r .commit "$r")" "$GITHUB_SHA"
  assert_eq "$(jq -r .triggered_by "$r")" "release-bot"
  assert_eq "$(jq -r .provider "$r")" "github"
  assert_eq "$(jq -r .run_id "$r")" "9077"
  assert_eq "$(jq -r .pipeline_url "$r")" "https://github.com/eagerminds/demo-app/actions/runs/9077"
}

test_monorepo_project_dir() {
  mkdir -p services/api
  echo '{"name":"api","version":"3.0.0"}' > services/api/package.json
  echo "9.9.9" > VERSION
  run_cicd version --project-dir services/api --field project
  assert_eq "$OUT" "3.0.0"
  run_cicd -C services/api version --field project
  assert_eq "$OUT" "3.0.0"
}

# --- GitHub Packages, npmjs and GHCR -----------------------------------------

test_publish_github_maven_snapshot() {
  echo '<project><version>1.0.0-SNAPSHOT</version></project>' > pom.xml
  commit_all
  github_env 6
  export GITHUB_TOKEN=ghs_PACKAGES-TOKEN
  mock mvn 'cat "$4" > "$TEST_TMP/settings.xml"'
  run_cicd publish github
  assert_status 0
  assert_called "-DaltDeploymentRepository=github::default::https://maven.pkg.github.com/eagerminds/demo-app deploy"
  assert_contains "$(cat "$TEST_TMP/settings.xml")" '<id>github</id><username>octocat</username><password>${env.GITHUB_PACKAGES_TOKEN}</password>'
  assert_not_contains "$(cat "$TEST_TMP/settings.xml")" "ghs_PACKAGES-TOKEN" "token written to disk"
  assert_not_contains "$ERR" "ghs_PACKAGES-TOKEN"
}

test_publish_github_prefers_the_packages_token() {
  echo '<project><version>1.0.0-SNAPSHOT</version></project>' > pom.xml
  commit_all
  github_env 6
  export GITHUB_TOKEN=ghs_JOB-TOKEN CICD_GITHUB_PACKAGES_TOKEN=ghs_PACKAGES-TOKEN
  mock mvn 'printf "%s" "$GITHUB_PACKAGES_TOKEN" > "$TEST_TMP/token"'
  run_cicd publish github
  assert_status 0
  assert_eq "$(cat "$TEST_TMP/token")" "ghs_PACKAGES-TOKEN"
}

test_publish_github_requires_a_token() {
  echo '<project><version>1.0.0-SNAPSHOT</version></project>' > pom.xml
  commit_all
  github_env
  run_cicd publish github
  assert_status 2
  assert_contains "$ERR" "GITHUB_TOKEN"
}

test_publish_github_npm_needs_the_owner_scope() {
  echo '{"name":"ui-kit","version":"1.0.0"}' > package.json
  echo '{}' > package-lock.json
  commit_all
  github_env
  export GITHUB_TOKEN=ghs_PACKAGES-TOKEN
  mock node
  mock npm
  run_cicd publish github
  assert_status 3
  assert_contains "$ERR" "@eagerminds/<name>"
  assert_not_called "npm publish"
}

test_publish_github_npm_prerelease() {
  echo '{"name":"@eagerminds/ui-kit","version":"1.0.0"}' > package.json
  echo '{}' > package-lock.json
  commit_all
  github_env 5
  export GITHUB_TOKEN=ghs_PACKAGES-TOKEN
  mock node
  mock npm 'if [[ "$1" == version ]]; then jq --arg v "$2" ".version=\$v" package.json > p && mv p package.json; fi
if [[ "$1" == publish ]]; then cat "$NPM_CONFIG_USERCONFIG" > "$TEST_TMP/npmrc"; fi'
  run_cicd publish github
  assert_status 0
  assert_called "npm publish --registry https://npm.pkg.github.com/ --tag dev"
  assert_contains "$(cat "$TEST_TMP/npmrc")" '//npm.pkg.github.com/:_authToken=${GITHUB_PACKAGES_TOKEN}'
}

test_publish_npm_directory_built_by_the_project() {
  echo '{"name":"@eagerminds/orders-angular","version":"1.0.0","scripts":{"build":"ng-packagr"}}' > package.json
  echo '{}' > package-lock.json
  commit_all
  github_env 5
  export GITHUB_TOKEN=ghs_PACKAGES-TOKEN CICD_NODE_PUBLISH_DIR=dist CICD_VERSION=1.1.0-dev.5
  mock node
  mock npm 'case "$1" in
  version) jq --arg v "$2" ".version=\$v" package.json > p && mv p package.json ;;
  run) mkdir -p dist && jq ".scripts={}" package.json > dist/package.json ;;
esac'
  run_cicd publish github
  assert_status 0
  assert_called "npm run build"
  assert_called "npm publish ./dist --registry https://npm.pkg.github.com/ --tag dev"
  assert_eq "$(jq -r .version dist/package.json)" "1.1.0-dev.5"
  CICD_NODE_PUBLISH_DIR=../outside run_cicd publish github
  assert_status 2
}

test_publish_npmjs_provenance_is_left_out_in_a_private_repository() {
  echo '{"name":"@eagerminds/ui-kit","version":"2.0.0"}' > package.json
  echo '{}' > package-lock.json
  commit_all
  github_env 9
  github_tag v2.0.0
  echo '{"repository":{"private":true}}' > "$TEST_TMP/event.json"
  export NPM_TOKEN=npm_SECRET-TOKEN GITHUB_EVENT_PATH="$TEST_TMP/event.json"
  mock node
  mock npm
  run_cicd publish npmjs --provenance
  assert_status 0
  assert_called "npm publish --registry https://registry.npmjs.org/ --access public"
  assert_not_called "--provenance"
  assert_contains "$ERR" "Private repository: publishing without --provenance"
}

test_publish_npmjs_release_with_provenance() {
  echo '{"name":"@eagerminds/ui-kit","version":"2.0.0"}' > package.json
  echo '{}' > package-lock.json
  commit_all
  github_env 9
  github_tag v2.0.0
  export NPM_TOKEN=npm_SECRET-TOKEN
  mock node
  mock npm
  run_cicd publish npmjs --provenance
  assert_status 0
  assert_called "npm publish --registry https://registry.npmjs.org/ --access public --provenance"
  assert_not_called "--tag snapshot"
  assert_not_contains "$ERR" "npm_SECRET-TOKEN"
}

test_publish_npmjs_requires_the_token() {
  echo '{"name":"@eagerminds/ui-kit","version":"2.0.0"}' > package.json
  commit_all
  github_env
  run_cicd publish npmjs
  assert_status 2
  assert_contains "$ERR" "NPM_TOKEN"
}

test_publish_npmjs_prerelease_of_a_tag_gets_next() {
  echo '{"name":"@eagerminds/ui-kit","version":"2.0.0-rc.1"}' > package.json
  echo '{}' > package-lock.json
  commit_all
  github_env 9
  github_tag v2.0.0-rc.1
  export NPM_TOKEN=npm_SECRET-TOKEN
  mock node
  mock npm
  run_cicd publish npmjs
  assert_status 0
  assert_called "npm publish --registry https://registry.npmjs.org/ --tag next --access public"
}

test_publish_npm_skips_a_version_already_published() {
  echo '{"name":"@eagerminds/ui-kit","version":"2.0.0"}' > package.json
  echo '{}' > package-lock.json
  commit_all
  github_env 9
  github_tag v2.0.0
  export NPM_TOKEN=npm_SECRET-TOKEN
  mock node
  mock npm 'if [[ "$1" == view ]]; then echo 2.0.0; fi'
  run_cicd publish npmjs
  assert_status 0
  assert_called "npm view @eagerminds/ui-kit@2.0.0 version --registry https://registry.npmjs.org/"
  assert_not_called "npm publish"
  assert_contains "$ERR" "@eagerminds/ui-kit@2.0.0 is already in https://registry.npmjs.org/"
}

test_publish_npmjs_sbom() {
  echo '{"name":"@eagerminds/ui-kit","version":"2.0.0"}' > package.json
  echo '{}' > package-lock.json
  commit_all
  github_env 9
  github_tag v2.0.0
  export NPM_TOKEN=npm_SECRET-TOKEN
  mock node
  mock npm 'if [[ "$1" == sbom ]]; then echo "{\"bomFormat\":\"CycloneDX\"}"; fi'
  run_cicd publish npmjs --sbom
  assert_status 0
  assert_called "npm sbom --sbom-format cyclonedx --omit dev --package-lock-only"
  assert_eq "$(jq -r .bomFormat .cicd/artifacts/eagerminds-ui-kit-2.0.0.cdx.json)" CycloneDX
  assert_contains "$(cat .cicd/artifacts/MANIFEST)" "sbom"
  assert_called "npm publish --registry https://registry.npmjs.org/ --access public"
}

test_node_package_below_a_workspace_that_does_not_list_it_installs_by_itself() {
  echo '{"name":"root","private":true,"workspaces":["packages/*"]}' > package.json
  echo '{}' > package-lock.json
  mkdir -p packages/ui build/generated/client
  echo '{"name":"@eagerminds/ui","version":"1.0.0"}' > packages/ui/package.json
  echo '{"name":"@eagerminds/client","version":"1.0.0","scripts":{"build":"tsc"}}' > build/generated/client/package.json
  commit_all
  mock node
  mock npm 'printf "npm-at %s %s\n" "${PWD##*/}" "$*" >> "$MOCK_LOG"'
  run_cicd build --project-dir build/generated/client
  assert_status 0
  assert_not_called "npm-at project ci"
  assert_called "npm-at client install --no-audit --no-fund"
  assert_not_contains "$ERR" "Package of the workspace"
}

test_node_package_of_a_workspace_installs_from_the_root_lockfile() {
  echo '{"name":"root","private":true,"workspaces":["packages/*"]}' > package.json
  echo '{}' > package-lock.json
  mkdir -p packages/ui
  echo '{"name":"@eagerminds/ui","version":"1.0.0","scripts":{"build":"tsc"}}' > packages/ui/package.json
  commit_all
  mock node
  mock npm 'printf "npm-at %s %s\n" "${PWD##*/}" "$*" >> "$MOCK_LOG"'
  run_cicd build --project-dir packages/ui
  assert_status 0
  assert_called "npm-at project ci --no-audit --no-fund"
  assert_called "npm-at ui run build"
  assert_file .cicd
  : > "$MOCK_LOG"
  run_cicd build --project-dir packages/ui
  assert_status 0
  assert_not_called "npm-at project ci"
  assert_contains "$ERR" "Dependencies already installed"
}

test_publish_ghcr_pushes_all_tags() {
  echo "FROM scratch" > Dockerfile
  echo "1.0.0" > VERSION
  commit_all
  github_env 9
  export GITHUB_TOKEN=ghs_PACKAGES-TOKEN
  _mock_docker
  run_cicd package docker
  run_cicd publish ghcr
  assert_status 0
  local sha="${GITHUB_SHA:0:7}"
  assert_called "docker login ghcr.io --username octocat --password-stdin"
  assert_called "docker push ghcr.io/eagerminds/demo-app:1.0.1-dev.9"
  assert_called "docker push ghcr.io/eagerminds/demo-app:sha-${sha}"
  assert_contains "$(cat .cicd/publish-ghcr.env)" "IMAGE_REPOSITORY=ghcr.io/eagerminds/demo-app"
  assert_not_contains "$ERR" "ghs_PACKAGES-TOKEN"
}

test_package_docker_labels_the_source() {
  echo "FROM scratch" > Dockerfile
  echo "1.0.0" > VERSION
  commit_all
  github_env 9
  _mock_docker
  run_cicd package docker
  assert_status 0
  assert_called "--label org.opencontainers.image.source=https://github.com/eagerminds/demo-app"
}

# --- GitHub Releases (publish github without a GitHub Packages registry) -------

# _mock_github_api [STATE] : REST API of GitHub for the release of the tag being
# built (GITHUB_REF_NAME) in eagerminds/demo-app. STATE: none (default), draft
# or published; assets already in the release: $TEST_TMP/gh-assets, one name per
# line. MOCK_CREATE_STATUS forces the status of the creation of the release.
_mock_github_api() {
  echo "${1:-none}" > "$TEST_TMP/gh-state"
  touch "$TEST_TMP/gh-assets"
  mock curl '
out="" method=GET url="" file="" data=""
while (($#)); do
  case "$1" in
    -o) out="$2"; shift ;;
    -X) method="$2"; shift ;;
    --upload-file) file="$2"; shift ;;
    --data-binary) data="${2#@}"; shift ;;
    -H) [[ "$2" == @* ]] && cp "${2#@}" "$TEST_TMP/gh-auth"; shift ;;
    -w) shift ;;
    -*) ;;
    *) url="$1" ;;
  esac
  shift
done
tag="$GITHUB_REF_NAME" state="$(cat "$TEST_TMP/gh-state")"
api=https://api.github.com/repos/eagerminds/demo-app
release() {
  local draft=false html="https://github.com/eagerminds/demo-app/releases/tag/$tag"
  [[ "$state" == draft ]] && draft=true html=https://github.com/eagerminds/demo-app/releases/tag/untagged-1
  jq -n --argjson draft "$draft" --arg html "$html" --arg tag "$tag" --rawfile names "$TEST_TMP/gh-assets" \
    "{id: 7, tag_name: \$tag, draft: \$draft, html_url: \$html,
      upload_url: \"https://uploads.github.com/repos/eagerminds/demo-app/releases/7/assets{?name,label}\",
      assets: [\$names | split(\"\n\") | map(select(. != \"\")) | to_entries[] | {id: (100 + .key), name: .value}]}"
}
reply() { printf "%s" "$2" > "$out"; printf "%s" "$1"; }
case "$method $url" in
  "GET $api/releases/tags/$tag")
    if [[ "$state" == published ]]; then reply 200 "$(release)"; else reply 404 "{\"message\":\"Not Found\"}"; fi ;;
  "GET $api/releases?per_page=100")
    if [[ "$state" == draft ]]; then reply 200 "[{\"id\":3,\"tag_name\":\"v0.9.0\",\"draft\":true},$(release)]"; else reply 200 "[]"; fi ;;
  "POST $api/releases")
    cp "$data" "$TEST_TMP/gh-create.json"
    if [[ -n "${MOCK_CREATE_STATUS:-}" ]]; then
      reply "$MOCK_CREATE_STATUS" "{\"message\":\"Resource not accessible by integration\"}"
    else
      echo draft > "$TEST_TMP/gh-state"; state=draft; reply 201 "$(release)"
    fi ;;
  "POST https://uploads.github.com/repos/eagerminds/demo-app/releases/7/assets?name="*)
    name="${url##*name=}"; cp "$file" "$TEST_TMP/uploaded-$name"; echo "$name" >> "$TEST_TMP/gh-uploads"
    reply 201 "{\"name\":\"$name\",\"browser_download_url\":\"https://github.com/eagerminds/demo-app/releases/download/$tag/$name\"}" ;;
  "DELETE $api/releases/assets/"*) reply 204 "" ;;
  "PATCH $api/releases/7")
    cp "$data" "$TEST_TMP/gh-patch.json"; echo published > "$TEST_TMP/gh-state"; state=published; reply 200 "$(release)" ;;
  *) reply 500 "{\"message\":\"unexpected $method $url\"}" ;;
esac'
}

# _release_project [VERSION] : generic project in the tag pipeline of VERSION
# (default 1.2.0), with a zip and a static site in .cicd/artifacts/.
_release_project() {
  local v="${1:-1.2.0}"
  echo "$v" > VERSION
  commit_all
  github_env 12
  github_tag "v${v}"
  export GITHUB_TOKEN=ghs_RELEASES-TOKEN
  mkdir -p .cicd/artifacts/static
  echo demo > ".cicd/artifacts/demo-app-${v}.zip"
  echo '<h1>demo</h1>' > .cicd/artifacts/static/index.html
  printf 'zip\t.cicd/artifacts/demo-app-%s.zip\t-\n' "$v" > .cicd/artifacts/MANIFEST
}

test_publish_github_release_creates_uploads_and_publishes() {
  _release_project
  _mock_github_api
  run_cicd publish github
  assert_status 0
  assert_eq "$(jq -c . "$TEST_TMP/gh-create.json")" \
    '{"tag_name":"v1.2.0","name":"v1.2.0","draft":true,"prerelease":false,"generate_release_notes":true}'
  assert_eq "$(cat "$TEST_TMP/gh-uploads")" "demo-app-1.2.0.zip
demo-app-1.2.0-static.zip" "artifacts uploaded, MANIFEST excluded, directory zipped"
  assert_eq "$(unzip -Z1 "$TEST_TMP/uploaded-demo-app-1.2.0-static.zip" | tr '\n' ' ')" "static/ static/index.html "
  assert_eq "$(jq -c . "$TEST_TMP/gh-patch.json")" '{"draft":false}' "published after the uploads"
  assert_eq "$(cat "$TEST_TMP/gh-auth")" "Authorization: Bearer ghs_RELEASES-TOKEN"
  assert_not_called "ghs_RELEASES-TOKEN"
  assert_not_contains "$ERR" "ghs_RELEASES-TOKEN"
  assert_contains "$ERR" "Published the release v1.2.0: https://github.com/eagerminds/demo-app/releases/tag/v1.2.0"
  assert_contains "$(cat .cicd/publish-github.env)" "RELEASE_URL=https://github.com/eagerminds/demo-app/releases/tag/v1.2.0"
  assert_contains "$(cat .cicd/publish-github.env)" "RELEASE_DRAFT=false"
}

test_publish_github_release_needs_a_tag_pipeline() {
  echo 1.2.0 > VERSION
  commit_all
  github_env
  export GITHUB_TOKEN=ghs_RELEASES-TOKEN
  _mock_github_api
  run_cicd publish github
  assert_status 3
  assert_contains "$ERR" "tag pipelines"
  assert_not_called "curl"
}

test_publish_github_release_adds_to_a_published_release() {
  _release_project
  _mock_github_api published
  echo demo-app-1.2.0.zip > "$TEST_TMP/gh-assets"
  run_cicd publish github --file .cicd/artifacts/demo-app-1.2.0.zip
  assert_status 0
  assert_called "-X DELETE"
  assert_called "https://api.github.com/repos/eagerminds/demo-app/releases/assets/100"
  assert_contains "$ERR" "Replacing the asset demo-app-1.2.0.zip"
  assert_eq "$(cat "$TEST_TMP/gh-uploads")" "demo-app-1.2.0.zip" "only the --file"
  assert_no_file "$TEST_TMP/gh-create.json"
  assert_no_file "$TEST_TMP/gh-patch.json"
}

test_publish_github_release_resumes_the_draft_of_a_previous_attempt() {
  _release_project
  _mock_github_api draft
  run_cicd publish github
  assert_status 0
  assert_contains "$ERR" "Resuming the draft release v1.2.0"
  assert_no_file "$TEST_TMP/gh-create.json"
  assert_eq "$(jq -c . "$TEST_TMP/gh-patch.json")" '{"draft":false}'
}

test_publish_github_release_draft_for_review() {
  _release_project
  _mock_github_api
  run_cicd publish github --draft
  assert_status 0
  assert_no_file "$TEST_TMP/gh-patch.json"
  assert_contains "$ERR" "Draft release v1.2.0 ready for review"
  assert_contains "$(cat .cicd/publish-github.env)" "RELEASE_DRAFT=true"
}

test_publish_github_release_of_a_prerelease_tag() {
  _release_project 1.3.0-rc.1
  _mock_github_api
  run_cicd publish github
  assert_status 0
  assert_eq "$(jq -r .prerelease "$TEST_TMP/gh-create.json")" true
  assert_contains "$(cat "$TEST_TMP/gh-uploads")" "demo-app-1.3.0-rc.1-static.zip"
}

test_publish_github_release_shows_the_api_error() {
  _release_project
  _mock_github_api
  export MOCK_CREATE_STATUS=403
  run_cicd publish github
  [[ "$STATUS" != 0 ]] || fail "expected a failure"
  assert_contains "$ERR" "Creating the release v1.2.0 in eagerminds/demo-app failed (HTTP 403): Resource not accessible by integration"
  assert_contains "$ERR" "contents: write"
  assert_no_file "$TEST_TMP/gh-uploads"
}

test_publish_github_release_dry_run() {
  _release_project
  _mock_github_api
  run_cicd publish github --dry-run
  assert_status 0
  assert_contains "$ERR" "demo-app-1.2.0-static.zip"
  assert_not_called "curl"
}

test_publish_github_release_needs_unique_names() {
  _release_project
  mkdir -p other
  echo x > other/demo-app-1.2.0.zip
  _mock_github_api
  run_cicd publish github --file .cicd/artifacts/demo-app-1.2.0.zip --file other/demo-app-1.2.0.zip
  assert_status 2
  assert_contains "$ERR" "unique names"
  assert_not_called "curl"
}

test_publish_github_swift_app_goes_to_the_release() {
  echo '// swift-tools-version:6.0' > Package.swift
  commit_all
  git tag v1.2.0
  github_env 12
  github_tag v1.2.0
  export GITHUB_TOKEN=ghs_RELEASES-TOKEN
  mkdir -p .cicd/artifacts
  echo dmg > .cicd/artifacts/Demo-1.2.0.dmg
  _mock_github_api
  run_cicd publish github
  assert_status 0
  assert_contains "$ERR" "Technology: swift | GitHub Release of eagerminds/demo-app"
  assert_eq "$(cat "$TEST_TMP/gh-uploads")" "Demo-1.2.0.dmg"
}

test_publish_github_release_option_for_a_registry_technology() {
  echo '<project><version>1.2.0</version></project>' > pom.xml
  commit_all
  github_env 12
  github_tag v1.2.0
  export GITHUB_TOKEN=ghs_RELEASES-TOKEN
  mock mvn
  mkdir -p target
  echo jar > target/demo-app-1.2.0.jar
  _mock_github_api
  run_cicd publish github --release --file target/demo-app-1.2.0.jar
  assert_status 0
  assert_not_called "deploy"
  assert_eq "$(cat "$TEST_TMP/gh-uploads")" "demo-app-1.2.0.jar"
}

_docker_channel_project() {
  echo "FROM scratch" > Dockerfile
  echo "${1:-1.0.0}" > VERSION
  commit_all
  _mock_docker
}

test_package_docker_channel_latest_in_a_release() {
  _docker_channel_project 1.1.0
  git tag v1.0.0
  github_env 9
  github_tag v1.1.0
  run_cicd package docker
  assert_status 0
  assert_called "--tag demo-app:1.1.0 --tag demo-app:sha-${GITHUB_SHA:0:7} --tag demo-app:latest"
  assert_contains "$(cat .cicd/image.env)" "IMAGE_CHANNELS=latest"
}

test_package_docker_hotfix_of_an_older_line_keeps_latest() {
  _docker_channel_project 1.0.1
  git tag v1.1.0
  github_env 9
  github_tag v1.0.1
  run_cicd package docker
  assert_status 0
  assert_not_called "demo-app:latest"
  assert_contains "$ERR" "older than the latest release"
}

test_package_docker_channel_dev_only_on_the_default_branch() {
  _docker_channel_project
  github_env 9 feature/x
  run_cicd package docker
  assert_not_called "demo-app:dev"
  github_env 9
  github_pr 12
  rm -rf .cicd
  run_cicd package docker
  assert_not_called "demo-app:dev"
  github_env 9 develop
  echo '{"repository":{"default_branch":"develop"}}' > "$TEST_TMP/event.json"
  export GITHUB_EVENT_PATH="$TEST_TMP/event.json"
  rm -rf .cicd
  run_cicd package docker
  assert_called "--tag demo-app:dev"
  run_cicd package docker --channel none
  assert_contains "$(cat .cicd/image.env)" "IMAGE_CHANNELS="
  assert_not_contains "$(cat .cicd/image.env)" "IMAGE_CHANNELS=dev"
}

test_package_docker_no_channel_outside_ci() {
  _docker_channel_project
  run_cicd package docker
  assert_status 0
  assert_not_called "demo-app:dev"
}

test_publish_ecr_warns_when_the_channel_cannot_move() {
  _docker_channel_project
  github_env 9
  aws_env
  _mock_aws_ecr
  mock sleep
  mock docker '
case "$1" in
  info) exit 0 ;;
  push) [[ "$2" == *:dev ]] && { echo "tag invalid: cannot be overwritten because the repository is immutable" >&2; exit 1; } ; exit 0 ;;
  login) cat >/dev/null ;;
esac'
  run_cicd package docker
  run_cicd publish ecr
  assert_status 0
  local reg=123456789012.dkr.ecr.eu-west-1.amazonaws.com
  assert_called "docker push ${reg}/demo-app:1.0.1-dev.9"
  assert_called "docker push ${reg}/demo-app:dev"
  assert_contains "$ERR" "Could not move the channel tag dev"
}

test_publish_npm_hotfix_release_keeps_latest() {
  echo '{"name":"@eagerminds/ui","version":"1.0.1"}' > package.json
  echo '{}' > package-lock.json
  commit_all
  git tag v1.1.0
  github_env 5
  github_tag v1.0.1
  aws_env
  _mock_aws_ecr
  mock node
  mock npm
  export CICD_CODEARTIFACT_DOMAIN=eagerminds CICD_CODEARTIFACT_REPOSITORY=npm-libs
  run_cicd publish codeartifact
  assert_status 0
  assert_called "npm publish --registry https://eagerminds-123456789012.d.codeartifact.eu-west-1.amazonaws.com/npm/libs/ --tag release-1.0"
  git tag v1.0.1
  git tag -d v1.1.0 >/dev/null
  rm -rf .cicd "$MOCK_LOG"
  run_cicd publish codeartifact
  assert_status 0
  assert_called "npm publish --registry"
  assert_not_called "--tag"
}

# --- destination of the ecosystem (CICD_PUBLISH_<ECOSYSTEM>) ------------------

test_publish_without_target_defaults_to_github_for_maven() {
  echo '<project><version>1.0.0-SNAPSHOT</version></project>' > pom.xml
  commit_all
  github_env 6
  export GITHUB_TOKEN=ghs_PACKAGES-TOKEN
  mock mvn
  run_cicd publish
  assert_status 0
  assert_contains "$ERR" "Destination of maven: github (default)"
  assert_called "-DaltDeploymentRepository=github::default::https://maven.pkg.github.com/eagerminds/demo-app deploy"
}

test_publish_auto_follows_the_variable_of_the_ecosystem_with_the_options() {
  echo '{"name":"@eagerminds/ui-kit","version":"2.0.0"}' > package.json
  echo '{}' > package-lock.json
  commit_all
  github_env 9
  github_tag v2.0.0
  export NPM_TOKEN=npm_SECRET-TOKEN CICD_PUBLISH_NPM="npmjs --access public"
  mock node
  mock npm
  run_cicd publish auto --provenance
  assert_status 0
  assert_contains "$ERR" "Destination of node: npmjs --access public (CICD_PUBLISH_NPM)"
  assert_called "npm publish --registry https://registry.npmjs.org/ --access public --provenance"
}

test_publish_auto_without_destination_is_skipped() {
  printf '{"name":"eagerminds/orders-client","version":"1.0.0"}\n' > composer.json
  commit_all
  github_env 6
  run_cicd publish
  assert_status 0
  assert_contains "$ERR" "Not published: no destination for php (set CICD_PUBLISH_COMPOSER"
  CICD_PUBLISH_MAVEN=none CICD_PUBLISH_COMPOSER=none run_cicd publish
  assert_status 0
  assert_contains "$ERR" "Not published (CICD_PUBLISH_COMPOSER=none)."
}

test_publish_auto_skips_a_private_npm_package() {
  echo '{"name":"orders-docs","version":"1.0.0","private":true}' > package.json
  echo '{}' > package-lock.json
  commit_all
  github_env 6
  mock npm
  run_cicd publish
  assert_status 0
  assert_contains "$ERR" "Not published: private npm package"
  assert_not_called "npm publish"
}

test_publish_auto_of_a_project_directory() {
  mkdir -p libs/client
  echo '<project><version>1.0.0-SNAPSHOT</version></project>' > libs/client/pom.xml
  echo '{"name":"site","version":"1.0.0","private":true}' > package.json
  commit_all
  github_env 6
  export GITHUB_TOKEN=ghs_PACKAGES-TOKEN CICD_PUBLISH_MAVEN="codeartifact --repository libs"
  mock mvn
  run_cicd publish --project-dir libs/client --dry-run
  assert_contains "$ERR" "Destination of maven: codeartifact --repository libs (CICD_PUBLISH_MAVEN)"
}

test_publish_auto_rejects_an_unknown_target() {
  echo '<project><version>1.0.0-SNAPSHOT</version></project>' > pom.xml
  commit_all
  github_env 6
  CICD_PUBLISH_MAVEN="nexus --url x" run_cicd publish
  assert_status 2
  assert_contains "$ERR" "Invalid CICD_PUBLISH_MAVEN 'nexus --url x'"
}

# --- npm workspaces ------------------------------------------------------------

test_publish_npm_workspace_publishes_every_public_package_in_dependency_order() {
  echo '{"name":"tools","private":true,"version":"3.0.0","workspaces":["packages/*"]}' > package.json
  echo '{}' > package-lock.json
  mkdir -p packages/a-java packages/b-core packages/c-e2e
  echo '{"name":"@eagerminds/java","version":"3.0.0","dependencies":{"@eagerminds/core":"^3.0.0"}}' > packages/a-java/package.json
  echo '{"name":"@eagerminds/core","version":"3.0.0"}' > packages/b-core/package.json
  echo '{"name":"e2e","private":true,"version":"3.0.0"}' > packages/c-e2e/package.json
  commit_all
  github_env 9
  github_tag v3.0.0
  export NPM_TOKEN=npm_SECRET-TOKEN
  mock node
  mock npm 'if [[ "$1" == view && "$2" == @eagerminds/core@3.0.0 ]]; then echo 3.0.0; fi'
  run_cicd publish npmjs --provenance
  assert_status 0
  assert_contains "$ERR" "@eagerminds/core@3.0.0 is already in"
  assert_called "npm publish ./packages/a-java --registry https://registry.npmjs.org/ --access public --provenance"
  assert_not_called "npm publish ./packages/b-core"
  assert_not_called "npm publish ./packages/c-e2e"
  assert_contains "$ERR" "packages/c-e2e: private, not published"
  # core is checked before java, which depends on it
  assert_eq "$(grep -n 'npm view' "$MOCK_LOG" | head -1 | grep -c core)" "1"
}

test_publish_npm_workspace_development_version_is_exact() {
  echo '{"name":"tools","private":true,"version":"3.0.1","workspaces":{"packages":["packages/*"]}}' > package.json
  echo '{}' > package-lock.json
  mkdir -p packages/core packages/java
  echo '{"name":"@eagerminds/core","version":"3.0.1"}' > packages/core/package.json
  echo '{"name":"@eagerminds/java","version":"3.0.1","dependencies":{"@eagerminds/core":"^3.0.1"}}' > packages/java/package.json
  commit_all
  github_env 7
  export GITHUB_TOKEN=ghs_PACKAGES-TOKEN
  mock node
  mock npm
  run_cicd publish github
  assert_status 0
  assert_eq "$(jq -r .version packages/java/package.json)" "3.0.2-dev.7"
  assert_eq "$(jq -r '.dependencies["@eagerminds/core"]' packages/java/package.json)" "3.0.2-dev.7"
  assert_called "npm publish ./packages/core --registry https://npm.pkg.github.com/ --tag dev"
  assert_called "npm publish ./packages/java --registry https://npm.pkg.github.com/ --tag dev"
}

test_publish_npm_workspace_github_needs_the_owner_scope() {
  echo '{"name":"tools","private":true,"version":"1.0.0","workspaces":["libs/core"]}' > package.json
  echo '{}' > package-lock.json
  mkdir -p libs/core
  echo '{"name":"core-lib","version":"1.0.0"}' > libs/core/package.json
  commit_all
  github_env 7
  export GITHUB_TOKEN=ghs_PACKAGES-TOKEN
  mock node
  mock npm
  run_cicd publish github
  assert_status 3
  assert_contains "$ERR" "rename 'core-lib' to '@eagerminds/<name>' in libs/core/package.json"
}

test_publish_auto_at_the_root_of_a_workspace() {
  echo '{"name":"tools","private":true,"version":"1.0.0","workspaces":["packages/*"]}' > package.json
  echo '{}' > package-lock.json
  mkdir -p packages/core
  echo '{"name":"@eagerminds/core","version":"1.0.0"}' > packages/core/package.json
  commit_all
  github_env 7
  export GITHUB_TOKEN=ghs_PACKAGES-TOKEN
  mock node
  mock npm
  run_cicd publish
  assert_status 0
  assert_called "npm publish ./packages/core --registry https://npm.pkg.github.com/ --tag dev"
}
