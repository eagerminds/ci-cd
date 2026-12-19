# Versionado y releases

## Versión del proyecto por tecnología

La versión del proyecto vive donde dicta su tecnología. Entre releases, algunas tecnologías la
declaran con un sufijo de desarrollo (`-SNAPSHOT`); las demás guardan la última versión final. En
ambos casos, cada build tiene además su propia [versión de artefacto](#versión-de-los-artefactos).

| Tecnología | Dónde vive | Sufijo en el descriptor entre releases | `cicd release` modifica |
|---|---|---|---|
| Maven | `<version>` del `pom.xml` | `-SNAPSHOT` (`1.4.0-SNAPSHOT`) | todos los `pom.xml` (`versions:set`) |
| Gradle | `version=` en `gradle.properties` | `-SNAPSHOT` | `gradle.properties` |
| Node | `version` de `package.json` | ninguno (convención npm) | `package.json` (+ lockfile) |
| .NET | `<Version>` o `<VersionPrefix>/<VersionSuffix>` en `Directory.Build.props`/`.csproj` | ninguno | ese fichero |
| Python | `[project].version` (o `[tool.poetry].version`) de `pyproject.toml`; con versión dinámica (setuptools-scm, hatch-vcs…) o sin ella, los tags git | ninguno | `pyproject.toml` o nada (solo tag) |
| Swift | `MARKETING_VERSION` del proyecto Xcode o de un `.xcconfig`; paquetes SwiftPM, los tags git | ninguno | ese fichero o nada (solo tag) |
| PHP | tags git (o `version` en `composer.json`) | ninguno | nada (solo tag) o `composer.json` |
| Make, genérico | fichero `VERSION` o tags git | ninguno | `VERSION` o nada (solo tag) |

`CICD_DEV_SUFFIX` / `--dev-suffix` activa un sufijo de desarrollo en cualquier tecnología (p. ej.
`-dev` en .NET → `4.0.1-dev` en el descriptor tras la release). No cambia la versión de los
artefactos.

## Versión de los artefactos

Toda build tiene una versión única, también las de Make y genérico, aunque su descriptor no tenga
sufijo: es la que llevan sus imágenes y paquetes, la que se despliega y la que se usa para probar
una build concreta.

| Ejecución | Versión de artefacto | Ejemplo |
|---|---|---|
| Tag `v1.4.0` (release) | la del tag (y se valida contra el descriptor) | `1.4.0` |
| Cualquier otra (rama, PR, manual) | `<siguiente>-dev.<build>` (`<build>` = `GITHUB_RUN_NUMBER`) | `1.4.1-dev.57` |
| `CICD_VERSION` / `--version` | la indicada | `2.0.0` |

`<siguiente>` es la release que prepara la build:

- descriptor con sufijo de desarrollo → la versión sin sufijo (`1.4.1-SNAPSHOT` → `1.4.1`);
- descriptor con una versión final **no publicada** (no existe su tag en `origin`) → esa versión
  (`1.0.0` antes de la primera release → `1.0.0-dev.57`);
- versión ya publicada, o proyecto versionado por tags → el siguiente *patch* (`1.4.0` → `1.4.1`).
  Si `origin` no responde, la versión cuenta como publicada.

Así las versiones de desarrollo ordenan antes que la release que preparan y, entre ellas, por su
número de build: en SemVer, `dev.100` va después de `dev.57` porque el número es un identificador
numérico. El commit no forma parte de la versión: está en el tag de imagen `sha-<commit>`, en las
etiquetas OCI y en la anotación de los tags git.

`<build>` es único dentro de cada workflow y se conserva al relanzarlo: publica cada artefacto desde
un solo workflow, para que dos workflows no generen la misma versión.

| Ecosistema | Versión de desarrollo | Release |
|---|---|---|
| Maven, Gradle | su `X.Y.Z-SNAPSHOT` nativo (el repositorio añade fecha y número a cada subida); publicar una versión final fuera de un tag se rechaza | `X.Y.Z` |
| npm | `X.Y.Z-dev.N` | `X.Y.Z` |
| Python | `X.Y.Z.devN` (PEP 440) | `X.Y.Z` |
| NuGet | `X.Y.Z-dev.N` (SemVer 2) | `X.Y.Z` |
| Docker | `X.Y.Z-dev.N` y `sha-<commit>` | `X.Y.Z` y `sha-<commit>` |
| Swift | artefactos `<nombre>-X.Y.Z-dev.N.*`; la app lleva `MARKETING_VERSION=X.Y.Z` y `CFBundleVersion` = número de build | `<nombre>-X.Y.Z.*` |
| Make, genérico, zip, S3, CodeArtifact genérico | `X.Y.Z-dev.N` | `X.Y.Z` |

`cicd version` muestra los valores calculados; todos los jobs del mismo workflow usan la misma
versión si comparten `.cicd/` (se guarda en `.cicd/version.env`). La action la expone además como
salida `version`.

## Canales

Un canal es una etiqueta que se mueve a la última versión de un tipo. Sirve para consumir "lo
último" en desarrollo o en pruebas locales; **los despliegues usan siempre la versión fija** (o el
digest), nunca un canal.

| Ecosistema | Desarrollo | Release |
|---|---|---|
| npm (dist-tags) | `dev` (`CICD_NPM_PRERELEASE_TAG`) | `latest`. Una release menor que la última (hotfix de una línea anterior, p. ej. `1.4.1` tras `1.5.0`) usa `release-<major>.<minor>` y no mueve `latest` |
| Docker (`package docker`, `--channel auto`) | `dev`, solo en las builds de la rama por defecto (no en PRs ni en otras ramas) | `latest`, salvo en el hotfix de una línea anterior |
| Maven, Gradle | `X.Y.Z-SNAPSHOT` (lo resuelve el repositorio) | — |
| NuGet, Python | sin canal: rangos (`1.4.*-*`) o `pip install --pre` | — |
| cicd | `@main` (imágenes `<toolchain>-dev`) | `@vX` (imágenes `<toolchain>-X`) |

Los canales Docker solo se generan en CI. `--channel none` / `CICD_IMAGE_CHANNEL=none` los
desactiva. Un repositorio ECR con tags inmutables rechaza mover `dev` y `latest`: la publicación
avisa y sigue (la versión fija sí se sube); excluye esos tags de la inmutabilidad o usa
`--channel none`.

## Release

`cicd release` se ejecuta desde un workflow manual (`workflow_dispatch`) sobre una rama permitida
(`main`, `master`, `release/*`, `hotfix/*` por defecto):

1. Comprueba: rama permitida, no es una ejecución de tag/PR, árbol limpio, la rama no ha avanzado en
   el remoto, el tag no existe y la versión es mayor que la última release.
2. Calcula la versión de release:
   - versión con sufijo de desarrollo → se quita (`1.4.0-SNAPSHOT` → `1.4.0`);
   - versión final aún no publicada (sin tag) → se publica tal cual;
   - versión final ya publicada o proyecto versionado por tags → se incrementa con `--increment`
     (`patch` por defecto);
   - `--release-version` fuerza un valor.
3. Commit `chore(release): 1.4.0` con la versión en el descriptor y tag anotado `v1.4.0`
   (incluye build, commit, URL de la ejecución y quién la lanzó).
4. Si la tecnología usa versión de desarrollo: commit `chore(release): prepare next development
   version 1.4.1-SNAPSHOT [skip ci]` (`--next-increment`, `--next-version`).
5. `git push --atomic` de la rama y el tag (con `CICD_GIT_TOKEN` si se da). El tag dispara el
   workflow con `on: push: tags: ['v*']`.

`--dry-run` imprime el plan sin tocar ficheros, commits ni tags.

### Requisitos en GitHub

- **Token de la GitHub App**: un push hecho con el `GITHUB_TOKEN` no dispara otros workflows, así
  que el tag no lanzaría la build de release. El workflow de release obtiene un token de la GitHub
  App corporativa (`actions/create-github-app-token`) y lo pasa como `CICD_GIT_TOKEN`; también hay
  que pasarlo a `actions/checkout` (`token:`) para que el push use esa identidad.
- **Protección de rama**: si `main` exige PR (ruleset o branch protection), la GitHub App debe
  estar en la lista de *bypass* para empujar el commit de release.
- El workflow de tags (`on: push: tags: ['v*']`) construye y publica el artefacto final (ver
  [ejemplos](../examples)).

### Ejemplos

| Antes | Comando | Tag | Después en la rama |
|---|---|---|---|
| Maven `2.3.0-SNAPSHOT` | `cicd release` | `v2.3.0` | `2.3.1-SNAPSHOT` |
| Maven `2.3.0-SNAPSHOT` | `cicd release --next-increment minor` | `v2.3.0` | `2.4.0-SNAPSHOT` |
| npm `1.2.0` (tag `v1.2.0` existe) | `cicd release --increment minor` | `v1.3.0` | `1.3.0` |
| npm `1.0.0` (sin tags) | `cicd release` | `v1.0.0` | `1.0.0` |
| PHP, último tag `v0.3.0` | `cicd release` | `v0.3.1` | sin cambios |
| .NET `4.0.0` | `cicd release --dev-suffix=-dev` | `v4.0.0`* | `4.0.1-dev` |

\* Si `4.0.0` no estaba publicada.

## Hotfixes

1. Crea `hotfix/1.4.1` desde el tag `v1.4.0`, aplica el fix.
2. Ejecuta `cicd release` en esa rama (permitida por defecto) → `v1.4.1`.
3. Mergea la rama a `main`.
