# Configuración y variables

Las particularidades de cada aplicación y entorno se configuran **sin modificar el toolkit**:

1. **Flags** en la entrada `run` de la action (`run: deploy eks --namespace pagos`) — explícito y
   versionado con el workflow.
2. **Variables y secretos de GitHub** — lo que cambia por entorno o es sensible. Se pasan a la
   action con `env:` (o sus entradas `environment`, `aws-role-arn`, `aws-region`).
3. **Valores por defecto** — convenciones corporativas (slug del repositorio como nombre de servicio,
   namespace, release…).

Precedencia: flag > variable > defecto. GitHub aplica a su vez entorno > repositorio > organización
en `vars.*` y `secrets.*`.

La action pasa al contenedor del toolkit, por nombre, las variables `CICD_*`, `AWS_*`, `SONAR_*`,
`CODEARTIFACT_*`, `NPM_TOKEN`, `GITHUB_*`, `RUNNER_*` y las del token OIDC: basta con definirlas en el
`env:` del step, del job o del workflow. El contenedor recibe también `GITHUB_TOKEN`, el token del
job, para las operaciones que llaman a la API de GitHub (`pr`, `publish github`). Otras variables que necesite un comando del proyecto (`--command`) se pasan nombrándolas,
separadas por espacios, en `CICD_FORWARD_ENV`.

## Dónde va cada variable

| Nivel | Quién | Variables típicas |
|---|---|---|
| **Organización** | Plataforma | `CICD_AWS_REGION`, `SONAR_HOST_URL`, `SONAR_TOKEN` *(secreto)*, `CICD_CODEARTIFACT_DOMAIN`, `CICD_CODEARTIFACT_DOMAIN_OWNER`, `CICD_PROTECTED_ENVIRONMENTS`, `CICD_PUBLISH_<ECOSISTEMA>` (destino de publicación), `RELEASE_APP_ID` y `RELEASE_APP_PRIVATE_KEY` *(secretos de la GitHub App de las releases)* |
| **Repositorio** | Proyecto (+plataforma para roles) | `CICD_BUILD_ROLE_ARN` (rol de build), `CICD_PUBLISH_<ECOSISTEMA>` (si cambia el de la organización), `CICD_ECR_REPOSITORY`, `CICD_CODEARTIFACT_REPOSITORY`, `CICD_SONAR_PROJECT_KEY`, `CICD_DOTNET_PROJECT`, `CICD_TECH`, `CICD_COMPOSER_REPOSITORY_URL`, `NPM_TOKEN` *(secreto)*, `CICD_APPROVALS_TOKEN` *(secreto, `read:org`; mejor en la organización)* |
| **Entorno** (uno por destino) | Proyecto (+plataforma para roles) | `CICD_AWS_ROLE_ARN` (rol de deploy del entorno), `CICD_EKS_CLUSTER`, `CICD_EKS_NAMESPACE`, `CICD_ECS_CLUSTER`, `CICD_ECS_SERVICE`, `CICD_S3_BUCKET`, `CICD_CLOUDFRONT_DISTRIBUTION_ID`, `CICD_S3_RELEASES_URI`, `CICD_CODEDEPLOY_BUCKET`, `CICD_CODEDEPLOY_GROUP`, `CICD_LAMBDA_FUNCTION`, `CICD_LAMBDA_ALIAS`, `CICD_PAGES_BRANCH` |
| **Flags en el workflow** | Proyecto | Todo lo que no es secreto ni depende del entorno |

### Secretos de firma de Apple (apps macOS)

En un entorno de GitHub dedicado (p. ej. `apple-signing`, limitado a `main` y a los tags `v*`;
ver [ADR-0006](adr/0006-firma-macos.md)):

| Secreto | Contenido |
|---|---|
| `CICD_APPLE_CERTIFICATE_P12` | `base64 -i developer-id.p12`: certificado *Developer ID Application* con su clave privada (Keychain Access → Exportar) |
| `CICD_APPLE_CERTIFICATE_PASSWORD` | Contraseña del `.p12` |
| `CICD_APPLE_API_KEY` | Clave de API de App Store Connect (contenido del `.p8` o su base64), rol *Developer* |
| `CICD_APPLE_API_KEY_ID`, `CICD_APPLE_API_ISSUER_ID` | Id de la clave e *issuer* (App Store Connect → Usuarios y acceso → Integraciones) |
| `CICD_APPLE_PROVISIONING_PROFILES` | Solo apps con *capabilities* que exigen perfil: base64 de cada `.provisionprofile`, separados por comas |
| `CICD_APPLE_ID`, `CICD_APPLE_APP_PASSWORD` | Alternativa a la clave de API para notarizar: Apple ID y contraseña de aplicación (con `CICD_APPLE_TEAM_ID`) |

> Guarda como **secreto** cualquier valor sensible. GitHub lo enmascara en los logs y el toolkit
> además enmascara los tokens que obtiene en tiempo de ejecución (OIDC, CodeArtifact, ECR, STS,
> GitHub Packages).

## Entradas de la action

| Entrada | Descripción | Defecto |
|---|---|---|
| `image` | Imagen runner: `base`, `java:25`, `node:26`, `php:8.5`, `swift:6.4`, `dotnet:10.0`… o una referencia completa; `auto`, la toolchain del `.tool-versions` del proyecto (ver abajo); `native` ejecuta el toolkit en el propio runner, sin contenedor (Xcode en macOS) | `base` |
| `toolkit-ref` | Versión del toolkit y de sus imágenes (`v1`, `v1.4.2`, `v1.4.3-dev.57`, o una referencia de workflow `…@refs/tags/v1.4.2`) cuando la action no se usa por un tag de versión; los workflows reutilizables pasan la suya | la referencia de la action |
| `run` | Operación y argumentos de `cicd` | — (obligatoria) |
| `project-dir` | Subdirectorio del proyecto (monorepos); también `CICD_PROJECT_DIR` | raíz |
| `environment` | Entorno de `deploy`/`rollback`; también `CICD_ENVIRONMENT` | — |
| `aws-role-arn` | Rol IAM asumido con OIDC; también `CICD_AWS_ROLE_ARN` | — |
| `aws-region` | Región AWS; también `CICD_AWS_REGION` | — |
| `github-packages-token` | Token para `publish github` y `publish ghcr` (`packages: write`; `contents: write` para las GitHub Releases). La imagen runner siempre se descarga con el token del job | `github.token` |
| `cache` | Caché de dependencias (Maven, Gradle, npm, Composer, NuGet, pip, uv, Poetry, SwiftPM, Sonar) con `actions/cache` | `true` |
| `docker` | Monta el socket de Docker del runner | `true` |

Salida `version`: la versión de los artefactos calculada por el toolkit.

### `image: auto`

La imagen sale del `.tool-versions` del proyecto (formato de asdf y mise: `herramienta versión`):

| `.tool-versions` | Imagen |
|---|---|
| `java 25`, `java temurin-25.0.1+8`, `java corretto-8.452.09.1` | `java:25`, `java:8` (versión mayor) |
| `nodejs 26.13.1` (o `node`) | `node:26` |
| `php 8.5.1`, `python 3.13.2`, `swift 6.4`, `dotnet 10.0.100` | `php:8.5`, `python:3.13`, `swift:6.4`, `dotnet:10.0` |
| sin `.tool-versions` | `base` (proyectos `generic` y `make`) |

Con varias herramientas, decide el descriptor del proyecto: `pom.xml` o Gradle → java, `*.csproj`
→ dotnet, `Package.swift` → swift, `package.json` → node, `composer.json` → php, `pyproject.toml` →
python. Un proyecto con descriptor y sin versión de su herramienta falla con un mensaje que dice qué
añadir; una versión sin imagen, con las disponibles.

## Workflows reutilizables

Se usan con `uses: eagerminds/ci-cd/.github/workflows/<workflow>.yml@v1` y `secrets: inherit`. Los
permisos los da el workflow que llama. Ejemplos: [project.yml](../examples/project.yml) y
[projects.yml](../examples/projects.yml).

Los secretos son opcionales y cada workflow declara los que usa: `project.yml`, `SONAR_TOKEN` y
`NPM_TOKEN`; `projects.yml`, esos dos y `CICD_APPROVALS_TOKEN`; `release.yml`, `RELEASE_APP_ID` y
`RELEASE_APP_PRIVATE_KEY`. `secrets: inherit` solo funciona desde un repositorio de la misma
organización (o empresa) que cicd. Desde otra, se pasan por nombre, con su propia GitHub App para
las releases:

```yaml
jobs:
  pipeline:
    uses: eagerminds/ci-cd/.github/workflows/project.yml@v1
    secrets:
      SONAR_TOKEN: ${{ secrets.SONAR_TOKEN }}
      NPM_TOKEN: ${{ secrets.NPM_TOKEN }}
```

**`project.yml`**, un proyecto:

| Entrada | Descripción | Defecto |
|---|---|---|
| `project-dir`, `image` | Directorio e imagen del proyecto | `.`, `auto` |
| `test-command` | Comando en lugar de los tests de la tecnología | — |
| `sonar` | Análisis con SonarQube (`vars.SONAR_HOST_URL`, `secrets.SONAR_TOKEN`) | `false` |
| `publish`, `publish-args` | Publicar en la rama por defecto y en los tags `v*` (push, ejecución manual, `schedule` o `repository_dispatch`; nunca en una pull request), con estas opciones (`--provenance --sbom`) | `true`, — |
| `deploy`, `environment`, `deploy-image` | Destino de `cicd deploy` con sus opciones (`github-pages`, `s3 --bucket b`), su environment y su imagen | —, —, `base` |
| `version`, `env` | `CICD_VERSION` y más variables del toolkit (objeto JSON) | — |
| `name`, `source-artifact`, `runs-on`, `docker` | Nombre de los jobs, artefacto con las fuentes (lo usa `projects.yml`), runner, socket de Docker | repositorio, —, `ubuntu-latest`, `false` |

**`projects.yml`**, varios proyectos de un repositorio:

| Entrada | Descripción | Defecto |
|---|---|---|
| `prepare` | Comando que deja los proyectos y el manifiesto | — (obligatoria) |
| `check` | Comando que comprueba el repositorio antes (no en las revisiones de PR) | — |
| `manifest`, `image` | Manifiesto e imagen de `check` y `prepare` | `.cicd/projects.json`, `auto` |
| `pr-comment-file`, `approvals-file` | En las PR: Markdown que se mantiene como comentario (también si `check` o `prepare` fallan) y JSON de aprobaciones requeridas (`cicd pr`) que deja `prepare` | — |
| `publish-args` | Opciones de `publish` de todos los proyectos | — |
| `deploy`, `deploy-environment` | Despliegues, uno por línea (`<proyecto>: <destino y opciones>`), y su environment | — |

El manifiesto lista los proyectos con `name` y `dir` y, opcionales, `version`, `image` (defecto
`auto`), `env` y `publish` (defecto `true`). Ver la cabecera de
[projects.yml](../.github/workflows/projects.yml).

**`release.yml`**: `increment` (`patch`), `project-dir`, `image` (`auto`), `args` (más opciones de
`cicd release`, p. ej. `--changelog`) y `runs-on`. Empuja con el token de la GitHub App de
`RELEASE_APP_ID` y `RELEASE_APP_PRIVATE_KEY` si existen; si no, con el `GITHUB_TOKEN`
(`contents: write`).

## Destino de publicación por ecosistema

`cicd publish` sin destino (lo que hacen los workflows reutilizables) usa la variable de su
ecosistema: un destino de `cicd publish` con sus opciones, o `none`. Las opciones de la llamada van
detrás de las de la variable.

| Variable | Tecnologías | Defecto |
|---|---|---|
| `CICD_PUBLISH_MAVEN` | maven, gradle | `github` |
| `CICD_PUBLISH_NPM` | node (los paquetes privados no se publican) | `github` |
| `CICD_PUBLISH_NUGET` | dotnet | `github` |
| `CICD_PUBLISH_COMPOSER` | php | no se publica |
| `CICD_PUBLISH_PYTHON` | python | no se publica |
| `CICD_PUBLISH_SWIFT` | swift | no se publica |
| `CICD_PUBLISH_GENERIC` | make, generic | no se publica |

Ejemplos: `npmjs --access public`, `codeartifact`, `s3 --destination s3://php-libs --composer-url
https://php.eagerminds.tech`, `github --release`.

## Variables globales

| Variable | Descripción | Defecto |
|---|---|---|
| `CICD_AWS_REGION` | Región AWS (también acepta `AWS_REGION`) | — |
| `CICD_AWS_ROLE_ARN` | Rol IAM asumido con OIDC | — |
| `CICD_AWS_ACCOUNT_ID` | Evita la llamada a STS para calcular la cuenta | — |
| `CICD_PROJECT_DIR` | Subdirectorio del proyecto (monorepos) | raíz |
| `CICD_PROVIDER` | Fuerza el proveedor de CI: `github` o `local` | autodetección |
| `CICD_TECH` | Fuerza la tecnología | autodetección |
| `CICD_VERSION` | Fuerza la versión de artefacto/despliegue | calculada |
| `CICD_TAG_PREFIX` | Prefijo de tags de release | `v` |
| `CICD_DEV_SUFFIX` | Sufijo de desarrollo del descriptor tras `release` (la versión de los artefactos es siempre `<siguiente>-dev.<build>`) | `-SNAPSHOT` Maven/Gradle; vacío resto |
| `CICD_SKIP_VERSION_CHECK` | No validar tag vs descriptor en builds de release | `false` |
| `CICD_PROTECTED_ENVIRONMENTS` | Regex de entornos que solo aceptan releases | `^(prod\|production\|pro\|prd)$` |
| `CICD_PUBLISH_ALLOW_PR` | Permite publicar desde pull requests | `false` |
| `CICD_IMAGE_CHANNEL` | Canal Docker de `package docker`: `auto` (`latest` en releases, `dev` en la rama por defecto) o `none` | `auto` |
| `CICD_NPM_PRERELEASE_TAG` | dist-tag npm de las versiones de desarrollo | `dev` |
| `CICD_GITHUB_PACKAGES_TOKEN` / `GITHUB_TOKEN` | Token para GitHub Packages y GHCR (`packages: write`) y GitHub Releases (`contents: write`) | el de la action |
| `CICD_GITHUB_RELEASE` | `publish github` sube los artefactos a la GitHub Release también en las tecnologías con registro en GitHub Packages | `false` |
| `CICD_GITHUB_RELEASE_DRAFT` | `publish github` deja la GitHub Release en borrador | `false` |
| `CICD_GIT_TOKEN` | Token con el que `release` empuja (GitHub App) | el del checkout |
| `CICD_CODEARTIFACT_DOMAIN` / `_DOMAIN_OWNER` / `_REPOSITORY` | CodeArtifact (resolución y publicación) | — |
| `CICD_CODEARTIFACT_RESOLVE` | Resolver dependencias desde CodeArtifact | `true` si hay dominio y repo |
| `CICD_CODEARTIFACT_NPM_SCOPE` | Limita el registry de CodeArtifact a un scope npm (`@eagerminds`) | — |
| `CICD_PYTHON_COVERAGE` | Cobertura con pytest-cov (`coverage.xml`) si está instalado | `true` |
| `CICD_XCODE_VERSION` | Versión de Xcode (`/Applications/Xcode_<versión>.app` del runner macOS) | la del runner |
| `CICD_XCODE_WORKSPACE` / `CICD_XCODE_PROJECT` | Workspace o proyecto de Xcode | el único en el directorio |
| `CICD_XCODE_SCHEME` | Esquema (compartido) | el único, o el que se llama como el proyecto |
| `CICD_XCODE_CONFIGURATION` | Configuración de build y package | `Release` |
| `CICD_XCODE_DESTINATION` / `CICD_XCODE_TEST_DESTINATION` | Destino de build/package y de test | `generic/platform=macOS` / `platform=macOS` |
| `CICD_XCODE_TEST_PLAN` | Test plan de `test` | el del esquema |
| `CICD_XCODE_SIGNING` | `adhoc` (sin certificados), `developer-id` (certificado *Developer ID Application* y *hardened runtime*), `project` (ajustes del proyecto: perfiles propios o firma automática con la clave de API) o `none` (`CODE_SIGNING_ALLOWED=NO`) | `developer-id` en `package` con `CICD_APPLE_CERTIFICATE_P12`; si no, `adhoc` |
| `CICD_XCODE_EXPORT_METHOD` | Exportación de `package`: `developer-id` o `none` (la app del archive) | `developer-id` si se firma con `developer-id` o `project` |
| `CICD_XCODE_EXPORT_OPTIONS` | `ExportOptions.plist` propio | generado |
| `CICD_XCODE_PACKAGE_FORMATS` | `zip` y/o `dmg`, separados por espacios | `zip` |
| `CICD_XCODE_DMG_VOLUME_NAME` | Nombre del volumen del DMG | el de la app |
| `CICD_APPLE_NOTARIZE` | `auto` (si hay credenciales), `true` (obligatoria) o `false` | `auto` |
| `CICD_APPLE_NOTARY_TIMEOUT` | Espera máxima de la notarización | `30m` |
| `CICD_APPLE_TEAM_ID` | Equipo de Apple | el del certificado |
| `CICD_XCODE_BUILD_NUMBER` | `CURRENT_PROJECT_VERSION` (CFBundleVersion) de `package` | número de ejecución |
| `CICD_SWIFT_MODE` | `xcode` o `spm` | autodetectado |
| `CICD_SWIFT_ARCHS` | Arquitecturas del package SwiftPM (`arm64 x86_64` = universal) | la del runner |
| `CICD_SWIFT_COVERAGE` | Cobertura de código en `test` | `true` |
| `CICD_SWIFT_REGISTRY_SCOPE` / `_NAME` | Identidad de la librería SwiftPM en un registro Swift (`publish codeartifact`) | propietario del repositorio en minúsculas / nombre de `Package.swift` |
| `CICD_NODE_PUBLISH_DIR` | Directorio npm que se publica en lugar del proyecto (el `dist` de una librería Angular) | `.` |
| `CICD_NPM_SBOM` | SBOM CycloneDX del paquete npm al publicar | `false` |
| `CICD_COMPOSER_REPOSITORY_URL` | URL del repositorio Composer en S3 de `publish s3` (librerías PHP) | — |
| `CICD_APPROVALS_TOKEN` | Token con `read:org` con el que `pr approvals` lee los equipos | — |
| `CICD_FORWARD_ENV` | Nombres de variables extra que la action pasa al contenedor | — |
| `CICD_MAKE_BUILD_TARGET` / `_TEST_TARGET` / `_PACKAGE_TARGET` | Targets de `make` de build, test y package | `build` / `test` / `package` |
| `CICD_MAKE_ARTIFACTS` | Ficheros que genera el target de package (globs separados por espacios) | `dist/*` |
| `CICD_MAVEN_SETTINGS` | `settings.xml` propio (debe definir los servers `codeartifact`/`github` si se publica) | generado |
| `CICD_COLOR` | `auto`, `always`, `never` (`NO_COLOR` también se respeta) | `auto` (color en GitHub Actions) |
| `CICD_DEBUG`, `CICD_DRY_RUN` | Depuración / simulación | `false` |

El resto de variables están en la tabla de cada operación en [operaciones.md](operaciones.md).

## Ficheros de configuración de la aplicación

No son código CI/CD, sino descriptores que pertenecen a la aplicación:

| Fichero | Uso |
|---|---|
| `Dockerfile` | Definición de la imagen (`cicd package docker`) |
| `deploy/values.yaml`, `deploy/values-<entorno>.yaml` | Valores del chart en EKS |
| `appspec.yml` | Despliegue CodeDeploy en EC2 |
| `sonar-project.properties` | Opcional, para afinar Sonar en node/php/python/make/generic |
| `Makefile` | Targets `build`, `test` y `package` (tecnología make) |
| `Directory.Build.props`, `gradle.properties`, `package.json`, `pyproject.toml`, `VERSION`… | Versión del proyecto |

## Caché de dependencias

La action guarda con `actions/cache` las dependencias de Maven (`~/.m2`), Gradle, npm, Composer,
NuGet, pip, uv, Poetry y la caché de Sonar, montadas en el contenedor; con `image: native`, los
paquetes de SwiftPM. La clave depende de la toolchain de la imagen (no de la versión del toolkit), del
`project-dir` y de los ficheros de bloqueo (`pom.xml`, `package-lock.json`, `composer.lock`,
`uv.lock`, `poetry.lock`, `requirements*.txt`, `Package.resolved`…).
Desactívala con `cache: 'false'` en los pasos que no la necesiten (publicar, desplegar).
