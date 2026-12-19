# Referencia de operaciones

```
cicd [opciones globales] <operación> [destino] [opciones]
```

- Cada parámetro admite **flag** (máxima prioridad), **variable de entorno** (variables de
  GitHub de organización, repositorio o entorno, pasadas a la action con `env:`) o **valor por defecto**.
- Booleanos: `--wait` / `--wait=false`; en variables, `true`/`false`.
- Parámetros repetibles (`--set`, `--values`, `--build-arg`…): repite el flag; en variables,
  valores separados por espacios.
- `cicd <operación> --help` muestra siempre la referencia de la versión que estás usando.

**Opciones comunes a todas las operaciones**

| Flag | Variable | Descripción |
|---|---|---|
| `--project-dir DIR` (global: `-C DIR`) | `CICD_PROJECT_DIR` | Subdirectorio del proyecto (monorepos) |
| `--tech NAME` | `CICD_TECH` | Fuerza tecnología: `maven`, `gradle`, `dotnet`, `swift`, `node`, `php`, `python`, `make`, `generic` |
| `--dry-run` | `CICD_DRY_RUN` | Muestra los cambios externos (push, publish, deploy, tag…) sin aplicarlos |
| `--debug` | `CICD_DEBUG` | Logs de depuración (nunca imprime secretos) |

Detección automática (en este orden): `pom.xml` → maven · `build.gradle[.kts]`/`settings.gradle[.kts]`
→ gradle · `*.sln`/`*.csproj` → dotnet · `*.xcworkspace`/`*.xcodeproj`/`Package.swift` → swift ·
`package.json` → node · `composer.json` → php ·
`pyproject.toml`/`setup.py`/`setup.cfg`/`requirements.txt` → python · `Makefile` → make · resto →
generic.

**Python**: herramienta según el proyecto: `uv.lock` → uv, `poetry.lock` o `[tool.poetry]` → Poetry,
si no pip. Las dependencias se instalan en `.venv` dentro del proyecto, y los siguientes pasos del
job las reutilizan. Versión: `[project].version` (o `[tool.poetry].version`); con versión dinámica
(setuptools-scm, hatch-vcs…) o sin versión, los tags de git. Las builds que no son release generan
la versión PEP 440 `<siguiente>.dev<build>` (p. ej. `1.4.1.dev57`). Imágenes: `python:<3.11…3.15>`.

**Swift**: aplicaciones de escritorio macOS (proyecto o workspace de Xcode) y paquetes SwiftPM
(`Package.swift`).

- **Xcode** solo existe en macOS: se usa la action con `image: native` en un runner macOS
  ([ADR-0005](adr/0005-modo-nativo.md)), y `CICD_XCODE_VERSION` fija la versión de Xcode. Fuera
  de macOS, `build`, `test` y `package` de un proyecto de Xcode fallan con un mensaje claro
  (código 3). El esquema se detecta (único esquema compartido, o el que se llama como el
  proyecto) o se fija con `CICD_XCODE_SCHEME`. Versión: `MARKETING_VERSION` de los `.xcconfig` o
  de `project.pbxproj` (si los targets difieren, la mayor: los de tests suelen quedarse en
  `1.0`). `build` y `test` firman *ad hoc* (sin certificados); `package` firma con *Developer ID*
  y notariza cuando tiene los secretos de Apple ([ADR-0006](adr/0006-firma-macos.md)); si no,
  también *ad hoc*.
- **Paquetes SwiftPM** se construyen y prueban donde haya un toolchain de Swift: las imágenes
  `swift:<6.0…6.4>` (Linux) o un Mac. Versión: el fichero `VERSION` junto a `Package.swift` si
  existe (los paquetes generados, que SwiftPM no tiene campo de versión); si no, los tags de git.
- `publish github` sube el DMG y los zips a la GitHub Release del tag; `publish s3` los guarda en
  S3; `publish codeartifact` publica las librerías SwiftPM en el **registro Swift** del
  repositorio de CodeArtifact (SE-0292: archivo fuente y `PUT /<scope>/<nombre>/<versión>`; una
  versión que ya está se omite) y el resto, como paquete *generic*. Identidad en el registro:
  `CICD_SWIFT_REGISTRY_SCOPE` (por defecto, el propietario del repositorio en minúsculas) y
  `CICD_SWIFT_REGISTRY_NAME` (por defecto, el nombre de `Package.swift`). Los consumidores la usan
  con `.package(id: "<scope>.<nombre>", from: "1.0.0")`.

**Make**: para proyectos cuyo build lo define un `Makefile` (C/C++, Go, Rust, documentación,
infraestructura…) y que no tienen otro descriptor (si lo tienen, `--tech make`). El toolkit ejecuta
sus targets y se encarga de versiones, artefactos, informes y publicación. `make` está en todas
las imágenes.

**PHP**: versión de `composer.json` (`version`) o de los tags (convención de Composer).
CodeArtifact no tiene formato Composer: `publish codeartifact` sube un paquete *generic* con el zip;
para que otros proyectos instalen una librería con `composer require`, `publish s3 --composer-url`
la añade a un **repositorio Composer estático en S3** ([publish s3](#cicd-publish-s3)).

**Generic**: el resto (webs estáticas, scripts…). No compila ni ejecuta tests por sí solo: usa
`--command`. Versión del fichero `VERSION` o de los tags; `package` hace un zip (o web estática si
hay `index.html`).

---

## build

Compila el proyecto.

| Tecnología | Comando |
|---|---|
| maven | `mvn -B -ntp -DskipTests test-compile` |
| gradle | `./gradlew classes testClasses` |
| node | `npm ci` / `yarn install --frozen-lockfile` / `pnpm install --frozen-lockfile` + `run build` (si existe) |
| php | `composer install` + `composer validate` + script `build` (si existe) |
| dotnet | `dotnet restore` + `dotnet build -c Release` |
| swift | Xcode: `xcodebuild build` (Release, `generic/platform=macOS`, firma ad hoc). SwiftPM: `swift build` |
| python | instala dependencias (`uv sync --frozen` / `poetry install` / `pip install -r requirements*.txt -e .[dev,test]` en `.venv`) + `python -m compileall` |
| make | `make build` (`CICD_MAKE_BUILD_TARGET`); si no existe el target, aviso |
| generic | sin acción (usa `--command`) |

| Flag | Variable | Descripción |
|---|---|---|
| `--args "ARGS"` | `CICD_BUILD_ARGS` | Argumentos extra para la herramienta (p. ej. `-Pprod`) |
| `--command "CMD"` | `CICD_BUILD_COMMAND` | Sustituye el comando por defecto |

Dependencias privadas: si existen `CICD_CODEARTIFACT_DOMAIN` y `CICD_CODEARTIFACT_REPOSITORY`,
Maven/Gradle/npm/NuGet/pip/uv resuelven desde CodeArtifact (requiere `id-token: write` y `aws-role-arn`;
con Poetry, declara en `pyproject.toml` una fuente llamada `codeartifact`).
Desactivar: `CICD_CODEARTIFACT_RESOLVE=false`.

## test

Ejecuta los tests y deja los informes JUnit en las rutas habituales de cada herramienta (súbelos con
`actions/upload-artifact` o publícalos con la action de informes que prefiera el proyecto).

| Tecnología | Comando | Informes |
|---|---|---|
| maven | `mvn verify` | `target/surefire-reports`, `failsafe-reports`; JaCoCo si está configurado |
| gradle | `./gradlew check` | `build/test-results` |
| node | `run test:ci` (o `test`) con `CI=true` | los del framework (p. ej. `jest-junit`) |
| php | `composer test` o `vendor/bin/phpunit --log-junit test-results/phpunit/junit.xml` | + `coverage/clover.xml` con `CICD_PHP_COVERAGE=true` |
| dotnet | `dotnet test` con TRX y cobertura opencover/cobertura | `test-results/dotnet` (TRX convertido a JUnit) |
| swift | Xcode: `xcodebuild test` (`platform=macOS`, `-enableCodeCoverage YES`) con salida de xcbeautify; SwiftPM: `swift test --parallel --enable-code-coverage` | `test-results/junit.xml`, `test-results/<esquema>.xcresult`, `test-results/coverage.json` (xccov) |
| python | `python -m pytest` (+ `--cov` si está pytest-cov; `CICD_PYTHON_COVERAGE=false` lo desactiva); sin pytest, `unittest discover` | `test-results/junit.xml`, `coverage.xml` |
| make | `make test` (`CICD_MAKE_TEST_TARGET`) | los que genere el Makefile |

| Flag | Variable | Descripción |
|---|---|---|
| `--args "ARGS"` | `CICD_TEST_ARGS` | Argumentos extra |
| `--command "CMD"` | `CICD_TEST_COMMAND` | Sustituye el comando |
| | `CICD_NODE_TEST_SCRIPT` | Script npm de test |

## sonar

Análisis SonarQube/SonarCloud y **quality gate obligatorio** (la operación falla si no se supera).
Ejecútalo en el mismo job que `build`/`test` (clases compiladas e informes de cobertura) y con
el historial completo (`actions/checkout` con `fetch-depth: 0`). La rama y la PR se pasan desde el
contexto de GitHub Actions.

| Tecnología | Scanner |
|---|---|
| maven | `sonar-maven-plugin` (ejecuta `verify` antes si no hay clases compiladas) |
| gradle | plugin `org.sonarqube` (se inyecta por init-script si el build no lo aplica) |
| dotnet | SonarScanner for .NET (`begin` → build → test con cobertura → `end`) |
| node, php, python, swift, make, generic | `sonar-scanner` CLI (`sonar-project.properties` si existe; si no, valores por defecto). Python añade versión, cobertura (`coverage.xml`) y JUnit. Swift solo lo analizan las ediciones comerciales de SonarQube |

| Flag | Variable | Por defecto |
|---|---|---|
| — | `SONAR_HOST_URL` (obligatoria, organización) | — |
| — | `SONAR_TOKEN` (obligatoria, secreto) | — |
| `--project-key` | `CICD_SONAR_PROJECT_KEY` | slug del repositorio |
| `--project-name` | `CICD_SONAR_PROJECT_NAME` | — |
| `--organization` | `CICD_SONAR_ORGANIZATION` | — (SonarCloud) |
| `--wait-quality-gate` | `CICD_SONAR_WAIT_QUALITY_GATE` | `true` |
| `--quality-gate-timeout` | `CICD_SONAR_QUALITY_GATE_TIMEOUT` | `300` s |
| `--property k=v` (repetible) | `CICD_SONAR_PROPERTIES` | — |
| `--args` | `CICD_SONAR_ARGS` | — |
| `--skip` | `CICD_SONAR_SKIP` | `false` (queda registrado) |

## pr

Ayudas para los pipelines de pull request (GitHub). Fuera de una pull request no hacen nada y lo
dicen. Llaman a la API de GitHub con el `GITHUB_TOKEN` del job, que la action pasa al contenedor.

**`cicd pr comment`** escribe el comentario del pipeline en la pull request y lo actualiza en las
siguientes ejecuciones, en lugar de añadir otro (`permissions: pull-requests: write`).

| Flag | Variable | Por defecto |
|---|---|---|
| `--file PATH` | `CICD_PR_COMMENT_FILE` | obligatorio (Markdown) |
| `--marker NAME` | `CICD_PR_COMMENT_MARKER` | `cicd`: distingue este comentario de los otros del pipeline |

**`cicd pr approvals`** falla si algún revisor obligatorio no ha aprobado la pull request
(`permissions: pull-requests: read`). Cuenta la última review de cada usuario; un equipo
(`organización/equipo`) queda satisfecho con la aprobación de cualquiera de sus miembros. Para que
vuelva a comprobarse al aprobar, el workflow escucha también `pull_request_review`.

| Flag | Variable | Descripción |
|---|---|---|
| `--require LIST` | `CICD_PR_APPROVERS` | Usuarios y equipos, separados por comas o espacios |
| `--require-file PATH` | `CICD_PR_APPROVERS_FILE` | JSON de un paso anterior: `{"required": true, "approvers": ["alice", "org/team"], "reason": "…"}`. Con `required: false` no hay nada que comprobar; sin `approvers`, basta una aprobación de cualquiera |
| | `CICD_APPROVALS_TOKEN` | Token con `read:org` para leer los equipos (el `GITHUB_TOKEN` no puede) |
| | `CICD_APPROVED_BY` | Usuarios o equipos que sustituyen a las reviews, para probar una política en local |

## package

Construye el artefacto y lo deja en `.cicd/artifacts/` con un `MANIFEST` (tipo, ruta, sha256).

### `cicd package` — artefacto nativo

| Tecnología | Resultado |
|---|---|
| maven / gradle | JAR/WAR (excluye sources, javadoc, tests, `-plain`) |
| node | web estática en `.cicd/artifacts/static/` (detecta `dist/<app>/browser`, `dist/<app>`, `dist`, `build`, `out`); `--kind library` → `npm pack` |
| dotnet | `dotnet publish` + zip; `--kind library` → `dotnet pack` (.nupkg con la versión calculada) |
| php | `composer install --no-dev -o` + zip del proyecto (sin tests ni ficheros de desarrollo) |
| python | `--kind library` (por defecto si hay `[build-system]` o `setup.py`): wheel + sdist con `uv build` / `poetry build` / `pyproject-build`. `--kind app`: zip con el código y las dependencias de ejecución en la raíz (listo para Lambda o CodeDeploy); `--args` va a pip (p. ej. `--platform manylinux2014_aarch64 --only-binary=:all:`); con layout `src/`, `CICD_PACKAGE_SOURCE=src` deja los módulos en la raíz del zip |
| swift | Xcode: `xcodebuild archive` con `MARKETING_VERSION=<N.N.N>` y `CURRENT_PROJECT_VERSION=<número de ejecución>` (`CICD_XCODE_BUILD_NUMBER`); con `CICD_APPLE_CERTIFICATE_P12`, firma *Developer ID* con *hardened runtime*, exportación `developer-id`, notarización (`notarytool`) y *staple*; zip de cada `.app` (`ditto`) y/o DMG firmado y notarizado (`CICD_XCODE_PACKAGE_FORMATS`), y zip de los dSYMs. Una notarización rechazada falla y muestra el log de Apple. SwiftPM: build release de los ejecutables (`CICD_SWIFT_ARCHS="arm64 x86_64"` → binario universal) en un zip, y el archivo fuente de las librerías para un registro Swift (`<nombre>-<versión>.zip`) |
| make | `make package` (`CICD_MAKE_PACKAGE_TARGET`) y recoge `CICD_MAKE_ARTIFACTS` (defecto `dist/*`); el target recibe `CICD_ARTIFACT_VERSION`. Sin target, como generic |
| generic | web estática si hay `index.html`, si no zip de `CICD_PACKAGE_SOURCE` |

| Flag | Variable | Descripción |
|---|---|---|
| `--kind` | `CICD_PACKAGE_KIND` | `auto` (defecto), `app`, `library`, `static` |
| `--args` / `--command` | `CICD_PACKAGE_ARGS` / `CICD_PACKAGE_COMMAND` | Extra / sustitución |
| | `CICD_STATIC_DIR` | Directorio de salida estático (node) |
| | `CICD_PACKAGE_EXCLUDES` | Exclusiones extra del zip PHP |
| | `CICD_DOTNET_PROJECT`, `CICD_DOTNET_CONFIGURATION` | Proyecto y configuración .NET |

### `cicd package docker` — imagen Docker (socket de Docker montado; la action lo hace)

Tags: `<versión-artefacto>` y `sha-<commit>`, y en CI un [canal](versionado.md#canales): `latest`
en las releases (salvo el hotfix de una línea anterior) y `dev` en las builds de la rama por
defecto; ninguno en PRs ni en otras ramas. Los despliegues usan siempre la versión, nunca el canal.
Etiquetas OCI: revision, source, version, created, número de build, URL del pipeline y versión del
toolkit. Build-arg `APP_VERSION` siempre.

| Flag | Variable | Por defecto |
|---|---|---|
| `--name` | `CICD_IMAGE_NAME` | slug del repositorio |
| `--dockerfile` | `CICD_DOCKERFILE` | `Dockerfile` |
| `--context` | `CICD_DOCKER_CONTEXT` | `.` |
| `--build-arg K=V` | `CICD_DOCKER_BUILD_ARGS` | — |
| `--target` | `CICD_DOCKER_TARGET` | — |
| `--platform` | `CICD_DOCKER_PLATFORM` | — |
| `--tag` | `CICD_IMAGE_EXTRA_TAGS` | — |
| `--channel` | `CICD_IMAGE_CHANNEL` | `auto` (`auto` o `none`) |
| `--save` | `CICD_DOCKER_SAVE` | `false` (guarda `.cicd/image.tar` para publicar en otro job) |
| `--ecr-login` | `CICD_DOCKER_ECR_LOGIN` | `false` (imágenes base privadas en ECR) |
| `--static` | `CICD_DOCKER_STATIC` | `false`: imagen de un sitio estático sin Dockerfile (ver abajo) |
| `--source DIR` | `CICD_DOCKER_STATIC_SOURCE` | sitio de `--static`: `.cicd/artifacts/static` o `dist` |
| `--spa` | `CICD_DOCKER_STATIC_SPA` | `false`: con `--static`, las rutas desconocidas sirven `index.html` (aplicaciones de una página) |
| | `CICD_DOCKER_STATIC_BASE_IMAGE` | `nginxinc/nginx-unprivileged` fijada por digest |

**Sitio estático sin Dockerfile** (`--static`): genera el Dockerfile y la configuración de nginx
sin root (usuario 101), con el sitio en `/usr/share/nginx/html`, puerto 8080 y `/health`, que es
lo que espera el [chart corporativo](../charts/app). Los HTML y `catalog.json` van con `no-cache` y
el resto de ficheros con una hora de caché; añade `X-Content-Type-Options: nosniff` y
`Referrer-Policy: no-referrer`, oculta la versión de nginx y sirve los `.yaml` como
`application/yaml`. Después, `publish ecr|ghcr` y `deploy eks|ecs|ec2` como cualquier imagen.

### `cicd package zip` — bundle zip (p. ej. CodeDeploy)

| Flag | Variable | Por defecto |
|---|---|---|
| `--source` | `CICD_PACKAGE_SOURCE` | `.` |
| `--include GLOB` | `CICD_PACKAGE_INCLUDES` | todo |
| `--exclude GLOB` | `CICD_PACKAGE_EXCLUDES` | — |
| `--name` | `CICD_PACKAGE_NAME` | slug del repositorio |

## install

`cicd install` instala la librería del proyecto en el repositorio local de su ecosistema, para
que los proyectos de la máquina (y su IDE) la usen antes de publicarla. Instala la versión del
descriptor (`CICD_VERSION` la cambia) y no ejecuta los tests.

| Tecnología | Qué instala | Cómo se usa |
|---|---|---|
| maven | `mvn install` en el repositorio local de Maven | la dependencia, sin añadir repositorios |
| gradle | `gradle publishToMavenLocal` (plugin `maven-publish`) | `mavenLocal()` |
| node | `npm pack` en `<repositorio>/npm`; en la raíz de un workspace, cada paquete no privado | `npm install <tarball>` |
| php | zip de la librería con su versión en `composer.json`, en `<repositorio>/composer` | repositorio Composer `{"type": "artifact", "url": "<repositorio>/composer"}` |
| python | wheel y sdist en `<repositorio>/python` | `pip install --find-links <repositorio>/python` |
| dotnet | paquete NuGet en `<repositorio>/nuget` | `dotnet nuget add source <repositorio>/nuget` |
| swift | el paquete en `<repositorio>/swift/<nombre>/<versión>/<nombre>` (SwiftPM identifica un paquete local por el último componente de su ruta) | `.package(path: "…")` |
| make, generic | los artefactos de `cicd package` en `<repositorio>/generic/<nombre>/<versión>` | — |

| Flag | Variable | Por defecto |
|---|---|---|
| `--repository` | `CICD_LOCAL_REPOSITORY` | `~/.cicd/repository` |
| `--maven-repository` | `CICD_MAVEN_REPOSITORY` | el de Maven (`~/.m2/repository`) |
| `--args` | `CICD_INSTALL_ARGS` | — |

En un contenedor que corre como root (las imágenes runner con los repositorios de la máquina
montados), los ficheros que escribe pasan al dueño del repositorio, o al del proyecto si el
repositorio es de root (un punto de montaje que creó Docker).

## publish

Las builds de release (tag) publican versiones finales; el resto, versiones únicas de desarrollo.
Bloqueado en pull requests salvo `CICD_PUBLISH_ALLOW_PR=true`.

Sin destino (o `cicd publish auto`), publica en el de su ecosistema, configurado en las variables
`CICD_PUBLISH_<ECOSISTEMA>` de la organización o del repositorio
([configuración](configuracion.md#destino-de-publicación-por-ecosistema)): `github` para Maven, npm
y NuGet por defecto; el resto no se publica. Los paquetes npm privados (aplicaciones, frontends)
tampoco. Las opciones de la llamada van detrás de las de la variable
(`cicd publish --provenance`).

| Destino | Credenciales |
|---|---|
| `github`, `ghcr` | `GITHUB_TOKEN` del job (la action lo pasa) con `permissions: packages: write` (GitHub Packages, GHCR) o `contents: write` (GitHub Releases) |
| `npmjs` | secreto `NPM_TOKEN` (`id-token: write` además para `--provenance`) |
| `codeartifact`, `s3`, `ecr` | OIDC: `id-token: write`, `aws-role-arn` y `aws-region` |

### `cicd publish github` — GitHub Packages o GitHub Releases

Publica en GitHub con el formato de la tecnología, igual que `codeartifact` en AWS: las
librerías con registro en GitHub Packages van allí; el resto sube sus artefactos a la
GitHub Release del tag.

| Tecnología | Mecanismo | Destino |
|---|---|---|
| maven | `mvn deploy` (altDeploymentRepository, server `github`) | `https://maven.pkg.github.com/<owner>/<repo>` |
| gradle | `publishAllPublicationsToGithubRepository` (init-script) | ídem |
| node | `npm publish` (versión de desarrollo con dist-tag `dev`) | `https://npm.pkg.github.com` (el paquete debe llamarse `@<owner>/<nombre>`) |
| dotnet | `dotnet nuget push` de `.cicd/artifacts/nuget/*.nupkg` | `https://nuget.pkg.github.com/<owner>/index.json` |
| swift, python, php, make, generic | API de GitHub: artefactos de `.cicd/artifacts/` como assets de la release | release del tag en `<owner>/<repo>` |

**GitHub Releases:**

- Solo en pipelines de tag (`on: push: tags: ['v*']`): una release pertenece a un tag, que
  crea `cicd release`. En las demás builds falla (código 3); deja sus artefactos en el
  workflow (`actions/upload-artifact`).
- Si la release no existe, la crea como borrador con las notas que genera GitHub (PR desde
  la release anterior), sube los artefactos y la publica. Así nadie ve una release a medias,
  y funciona con las releases inmutables de GitHub. Un tag con sufijo (`v1.3.0-rc.1`) crea
  una pre-release. Si ya existe (creada a mano, por ejemplo), añade los artefactos.
- Repetir el job no duplica nada: retoma el borrador del intento anterior y reemplaza los
  assets con el mismo nombre.
- Sube todos los artefactos de `cicd package` (sin el `MANIFEST`), o solo los `--file`.
  Los directorios (sitios estáticos) se suben como `<repo>-<versión>-<directorio>.zip`.
- El token necesita `permissions: contents: write`. Con el `GITHUB_TOKEN` del job, la
  release no dispara otros workflows (`on: release`); pasa el token de una GitHub App en
  `github-packages-token` si los necesitas.
- `--release` fuerza la release en una tecnología con registro (el jar de una aplicación
  Java, el binario de un CLI de Node).

| Flag | Variable | Por defecto |
|---|---|---|
| `--owner` | `CICD_GITHUB_OWNER` | propietario del repositorio (GitHub Packages) |
| `--repository` | `CICD_GITHUB_REPOSITORY` | repositorio actual (Maven/Gradle y releases) |
| `--args` | `CICD_PUBLISH_ARGS` | — |
| `--release` | `CICD_GITHUB_RELEASE` | `false` (solo las tecnologías sin registro) |
| `--draft` | `CICD_GITHUB_RELEASE_DRAFT` | `false`: deja la release en borrador para revisarla y publicarla a mano |
| `--file PATH` (repetible) | — | todos los artefactos de `.cicd/artifacts/` |
| | `CICD_GITHUB_PACKAGES_TOKEN` → `GITHUB_TOKEN` | el de la action |

### `cicd publish npmjs`

`npm publish` en `https://registry.npmjs.org`. Releases con dist-tag `latest` (o
`release-<major>.<minor>` si la versión es menor que la última release, para no mover `latest`);
las pre-releases de un tag (`1.2.0-rc.1`), `next`; el resto, versión de desarrollo con dist-tag
`dev` ([canales](versionado.md#canales)). Una versión que ya está en el registro se omite, así que
repetir el job de una release no falla. Estas reglas valen para cualquier destino npm (GitHub
Packages y CodeArtifact incluidos).

| Flag | Variable | Por defecto |
|---|---|---|
| `--access` | `CICD_NPM_ACCESS` | `public` (`public` o `restricted`) |
| `--provenance` | `CICD_NPM_PROVENANCE` | `false` (requiere `id-token: write`) |
| `--sbom` | `CICD_NPM_SBOM` | `false`: SBOM CycloneDX de las dependencias de ejecución en `.cicd/artifacts/<nombre>-<versión>.cdx.json` (cualquier destino npm) |
| `--args` | `CICD_PUBLISH_ARGS` | — |
| | `CICD_NODE_PUBLISH_DIR` | `.`: directorio que se publica en lugar del proyecto, construido con el script `build` si falta (el `dist` de una librería Angular hecha con ng-packagr); recibe la misma versión |
| | `NPM_TOKEN` (secreto, obligatorio) | — |

En un monorepo, un paquete del workspace sin lockfile propio instala con el lockfile de la raíz
del workspace.

**Workspaces.** En la raíz de un workspace (`workspaces` en `package.json`, o
`pnpm-workspace.yaml`), el `package.json` raíz es privado y lleva la versión de todos los
paquetes (*lockstep*):
- `publish` (a cualquier destino npm) publica cada paquete no privado del workspace en el orden de
  sus dependencias, con la misma versión, y salta los que ya están en el registro, así que repetir
  el job de una release no falla. `--provenance` y `--sbom` se aplican a cada paquete.
- Fijar la versión (`release`, o las versiones de desarrollo de `publish`) la lleva al
  `package.json` raíz, a cada paquete y a los rangos entre ellos: una versión final conserva el
  operador (`^2.0.0` → `^3.0.0`) y una pre-release es exacta; `workspace:`, `file:` y `link:` no
  se tocan. En `release`, el lockfile se regenera (npm y pnpm; con yarn hay que actualizarlo).
- Los patrones de `workspaces` admiten directorios y `dir/*`.

### `cicd publish ghcr`

Sube la imagen construida por `cicd package docker` (todas sus etiquetas, el canal el último) a
GitHub Container Registry y guarda el digest en `.cicd/publish-ghcr.env`.

| Flag | Variable | Por defecto |
|---|---|---|
| `--repository` | `CICD_GHCR_REPOSITORY` | `<owner>/<slug>` en minúsculas |
| `--tag` | `CICD_GHCR_EXTRA_TAGS` | — |

### `cicd publish ecr`

Sube la imagen construida por `cicd package docker` (todas sus etiquetas, el canal el último) y
guarda el digest. Si el repositorio tiene tags inmutables y rechaza mover el canal (`dev`,
`latest`), avisa y continúa: excluye esos tags de la inmutabilidad o usa `package docker --channel
none`.

| Flag | Variable | Por defecto |
|---|---|---|
| `--repository` | `CICD_ECR_REPOSITORY` | slug del repositorio |
| `--registry` | `CICD_ECR_REGISTRY` | `<cuenta>.dkr.ecr.<región>.amazonaws.com` |
| `--tag` | `CICD_ECR_EXTRA_TAGS` | — |

### `cicd publish codeartifact`

| Tecnología | Mecanismo | Versión publicada |
|---|---|---|
| maven | `mvn deploy` (altDeploymentRepository) | descriptor (`-SNAPSHOT` fuera de release; rechaza versiones finales fuera de tags) |
| gradle | `publishAllPublicationsToCodeartifactRepository` (init-script) | ídem |
| node | `npm publish` | release: versión final (`latest`; `release-<major>.<minor>` si es menor que la última release); resto: versión de desarrollo con dist-tag `dev` |
| dotnet | `dotnet nuget push` de `.cicd/artifacts/nuget/*.nupkg` | la del paquete (`cicd package --kind library`) |
| python | `twine upload` de los wheel/sdist de `cicd package` | release: versión final; resto: `<siguiente>.dev<build>` |
| swift | librerías SwiftPM: registro Swift (SE-0292) con el archivo fuente; apps y ejecutables: paquete *generic* | versión de artefacto (una que ya está se omite) |
| php, generic | paquete *generic* con el zip de `cicd package` | versión de artefacto |
| make | paquete *generic* con el artefacto de `cicd package` (o un zip si hay varios) | versión de artefacto |

| Flag | Variable | Descripción |
|---|---|---|
| `--repository` | `CICD_CODEARTIFACT_PUBLISH_REPOSITORY` → `CICD_CODEARTIFACT_REPOSITORY` | Repositorio destino |
| `--args` | `CICD_PUBLISH_ARGS` | Extra para la herramienta |
| | `CICD_CODEARTIFACT_DOMAIN` (obligatoria), `CICD_CODEARTIFACT_DOMAIN_OWNER` | Dominio |
| | `CICD_CODEARTIFACT_NAMESPACE` | Namespace generic (defecto: propietario del repositorio) |
| | `CICD_NPM_PRERELEASE_TAG` | dist-tag npm de desarrollo (defecto `dev`) |

### `cicd publish s3`

Sube artefactos a `<destino>/<versión>/` con metadatos de commit, build y versión.

| Flag | Variable | Por defecto |
|---|---|---|
| `--destination` | `CICD_S3_ARTIFACTS_URI` | obligatorio |
| `--file` (repetible) | — | todo `.cicd/artifacts/` |
| `--flat` | `CICD_S3_FLAT` | `false` |
| `--composer-url URL` | `CICD_COMPOSER_REPOSITORY_URL` | — (librerías PHP, ver abajo) |

**Repositorio Composer en S3** (`--composer-url`, librerías PHP): guarda en `<destino>` un
repositorio Composer estático, `dist/<vendor>/<paquete>/<versión>.zip` (las fuentes, sin `vendor/`
ni tests) y `packages.json` con todas las versiones de todas las librerías, y lo sirve en `URL`
(CloudFront o el endpoint web del bucket). Los proyectos lo usan con
`"repositories": [{"type": "composer", "url": "<URL>"}]`. Las builds de desarrollo comparten
`X.Y.Z-dev` (gana la más reciente) y las pre-releases pasan a la notación de Composer (`-RC1`,
`-beta2`). Varias librerías pueden publicar a la vez: `packages.json` se escribe con las
escrituras condicionales de S3 y se vuelve a leer y combinar si otro lo cambió.

## deploy

Debe ejecutarse en un job con `environment: <entorno>` (GitHub aplica las variables y reglas de
protección del entorno y registra el despliegue) y el mismo nombre en la entrada `environment` de
la action. Los **entornos protegidos** (`CICD_PROTECTED_ENVIRONMENTS`,
por defecto `^(prod|production|pro|prd)$`) solo aceptan versiones finales.

**Comunes**

| Flag | Variable | Por defecto |
|---|---|---|
| `--environment` | `CICD_ENVIRONMENT` | entrada `environment` de la action (obligatorio) |
| `--version` | `CICD_VERSION` | versión construida en este workflow (`.cicd/version.env`) |
| `--allow-prerelease` | `CICD_ALLOW_PRERELEASE` | `false` |
| `--timeout` | `CICD_DEPLOY_TIMEOUT` | `10m` |
| `--wait` | `CICD_DEPLOY_WAIT` | `true` |

### `cicd deploy eks` — Helm

`helm upgrade --install` con el [chart corporativo](../charts/app) (o el de la app), espera a que
el rollout termine y **revierte automáticamente** si falla (`--atomic` / `--rollback-on-failure`).
Valores: `deploy/values.yaml` + `deploy/values-<entorno>.yaml` + `--values` + `--set`, y siempre
`image.repository`, `image.tag` y metadatos `cicd.*` (versión, commit, build, URL) como anotaciones.

| Flag | Variable | Por defecto |
|---|---|---|
| `--cluster` | `CICD_EKS_CLUSTER` | obligatorio |
| `--namespace` | `CICD_EKS_NAMESPACE` | slug |
| `--release` | `CICD_HELM_RELEASE` | slug |
| `--chart` / `--chart-version` | `CICD_HELM_CHART` / `CICD_HELM_CHART_VERSION` | chart corporativo |
| `--values FILE` | `CICD_HELM_VALUES` | ver arriba |
| `--set k=v` | `CICD_HELM_SET` | — |
| `--create-namespace` | `CICD_EKS_CREATE_NAMESPACE` | `false` |
| `--image URI` | `CICD_DEPLOY_IMAGE` | `<ECR>/<CICD_ECR_REPOSITORY o slug>:<versión>` |
| | `CICD_EKS_ROLE_ARN` | rol para acceder al clúster (opcional) |
| | `CICD_HELM_VALUES_DIR` | `deploy` |
| | `CICD_HELM_IMAGE_REPOSITORY_KEY` / `_TAG_KEY` | `image.repository` / `image.tag` (charts propios) |

### `cicd deploy ecs`

Registra una nueva revisión de la task definition actual cambiando **solo** la imagen del
contenedor, actualiza el servicio y espera a `COMPLETED` (detecta el rollback del circuit breaker).

| Flag | Variable | Por defecto |
|---|---|---|
| `--cluster` | `CICD_ECS_CLUSTER` | obligatorio |
| `--service` | `CICD_ECS_SERVICE` | slug |
| `--container` | `CICD_ECS_CONTAINER` | único contenedor o nombre del servicio |
| `--image URI` | `CICD_DEPLOY_IMAGE` | `<ECR>/<repo>:<versión>` |

Para **Fargate** no hace falta nada más: la nueva revisión conserva `requiresCompatibilities`,
`networkMode: awsvpc`, `cpu`/`memory`, roles y `runtimePlatform` (ARM64) de la actual. Ver
[java-ecs-fargate.yml](../examples/java-ecs-fargate.yml).

### `cicd deploy lambda`

Actualiza el código de la función, publica una **versión inmutable** con la descripción
`<versión> build <n> commit <sha>`, espera a que esté activa (p. ej. el snapshot de SnapStart) y
mueve el **alias** a ella. Quien invoca la función debe usar el alias, nunca `$LATEST`. El tipo de
paquete se lee de la función: zip/jar (`cicd package`) o imagen de contenedor (`publish ecr`).
Ver [java-lambda.yml](../examples/java-lambda.yml).

| Flag | Variable | Por defecto |
|---|---|---|
| `--function` | `CICD_LAMBDA_FUNCTION` | slug (nombre o ARN) |
| `--alias` | `CICD_LAMBDA_ALIAS` | `live` (se crea si no existe) |
| `--package FILE` | `CICD_LAMBDA_PACKAGE` | primer zip de `.cicd/artifacts/`, si no el único jar |
| `--image URI` | `CICD_DEPLOY_IMAGE` | `<ECR>/<repo>:<versión>` (funciones de imagen) |
| `--s3-bucket` / `--s3-prefix` | `CICD_LAMBDA_S3_BUCKET` / `CICD_LAMBDA_S3_PREFIX` | sube por S3 (obligatorio > 50 MB) / `lambda/<slug>` |

La configuración de la función (runtime, handler, memoria, rol, SnapStart) es de la infraestructura;
el despliegue solo cambia el código.

### `cicd deploy ec2` — CodeDeploy

Sube el bundle a S3 (`<bucket>/<prefijo>/<aplicación>/<versión>/`) y crea el despliegue. El bundle
es el de la aplicación (un zip con su `appspec.yml`) o, con `--image` / `--docker`, uno que genera
el toolkit para ejecutar una **imagen Docker**: en cada instancia hace login en ECR, descarga la
imagen, sustituye el contenedor (`--restart unless-stopped`, etiqueta con la versión) y comprueba
`--health-path` (hasta 100 intentos cada 5 s; si falla, muestra los logs del contenedor y
CodeDeploy marca el despliegue como fallido).

| Flag | Variable | Por defecto |
|---|---|---|
| `--application` | `CICD_CODEDEPLOY_APPLICATION` | slug |
| `--deployment-group` | `CICD_CODEDEPLOY_GROUP` | nombre del entorno |
| `--bundle` | `CICD_CODEDEPLOY_BUNDLE` | primer zip/tgz de `.cicd/artifacts/` |
| `--s3-bucket` / `--s3-prefix` | `CICD_CODEDEPLOY_BUCKET` / `CICD_CODEDEPLOY_PREFIX` | bucket obligatorio si se sube bundle |
| `--s3-location` | `CICD_CODEDEPLOY_S3_LOCATION` | despliega un bundle ya subido (no con Docker) |
| `--deployment-config` | `CICD_CODEDEPLOY_CONFIG` | el del grupo |
| `--image URI` | `CICD_DEPLOY_IMAGE` | — (implica `--docker`) |
| `--docker` | `CICD_EC2_DOCKER` | `false`: la imagen de este pipeline (`publish ecr`) o `<ECR>/<repo>:<versión>` |
| `--port HOST:CONTENEDOR` | `CICD_EC2_PORT` | `80:8080` |
| `--health-path` | `CICD_EC2_HEALTH_PATH` | `/health` (vacío: sin comprobación) |
| `--container` | `CICD_EC2_CONTAINER` | slug |
| `--env-file` | `CICD_EC2_ENV_FILE` | `/etc/<contenedor>.env`, si existe en la instancia |

Con Docker, las instancias necesitan Docker, la AWS CLI y el agente de CodeDeploy, y un rol de
instancia que pueda descargar de ECR. Los secretos de la aplicación van en el `--env-file` de cada
instancia, nunca en el bundle.

### `cicd deploy s3` — web estática + CloudFront

Sube primero los assets (cache larga, inmutable) y después los HTML (`no-cache`), elimina lo que
ya no existe, invalida CloudFront y, si se configura `--releases-uri`, guarda cada versión y su
historial para poder hacer rollback.

| Flag | Variable | Por defecto |
|---|---|---|
| `--bucket` | `CICD_S3_BUCKET` | obligatorio |
| `--prefix` | `CICD_S3_PREFIX` | — |
| `--source` | `CICD_S3_SOURCE` | `.cicd/artifacts/static` o `dist` |
| `--distribution-id` | `CICD_CLOUDFRONT_DISTRIBUTION_ID` | — |
| `--invalidation-paths` | `CICD_CLOUDFRONT_INVALIDATION_PATHS` | `/*` |
| `--releases-uri` | `CICD_S3_RELEASES_URI` | — (necesario para rollback) |
| `--delete` | `CICD_S3_DELETE` | `true` |
| `--cache-control-assets` / `--cache-control-html` | `CICD_S3_CACHE_CONTROL_ASSETS` / `_HTML` | `public, max-age=31536000, immutable` / `no-cache, no-store, must-revalidate` |
| `--wait-invalidation` | `CICD_CLOUDFRONT_WAIT` | `false` |

### `cicd deploy github-pages` — sitio estático en GitHub Pages

Publica el sitio en la rama de GitHub Pages con un commit por despliegue, que sustituye su
contenido (o solo el de `--prefix`, para varios sitios en una rama). Pages debe publicar esa rama
(*Settings → Pages → Deploy from a branch*). El job necesita `permissions: contents: write` y las
credenciales de `actions/checkout`, o `CICD_GIT_TOKEN`. Los sitios de Pages son **públicos**,
también los de repositorios privados, salvo con GitHub Enterprise Cloud
([seguridad](seguridad.md)).

| Flag | Variable | Por defecto |
|---|---|---|
| `--source` | `CICD_PAGES_SOURCE` | `.cicd/artifacts/static` o `dist` |
| `--branch` | `CICD_PAGES_BRANCH` | `gh-pages` |
| `--prefix` | `CICD_PAGES_PREFIX` | — (toda la rama) |
| `--cname` | `CICD_PAGES_CNAME` | — (dominio propio: fichero `CNAME`) |

## rollback

Mismos parámetros que `deploy <destino>` más `--to` (`CICD_ROLLBACK_TO`). Úsalo en un workflow
manual (`workflow_dispatch`) con el mismo `environment:` que el despliegue.

| Destino | Por defecto | `--to` |
|---|---|---|
| eks | revisión Helm anterior | número de revisión |
| ecs | revisión ACTIVE anterior de la task definition | revisión o ARN |
| ec2 | último despliegue correcto con revisión distinta a la actual | deployment ID |
| s3 | versión anterior del `HISTORY` (requiere `--releases-uri`) | versión |
| lambda | versión publicada anterior a la del alias | número de versión Lambda o versión de la aplicación (la más reciente con esa descripción) |

## release

Ver [versionado.md](versionado.md#release). En un workspace de npm, la versión va en *lockstep*
([publish npmjs](#cicd-publish-npmjs)). El workflow reutilizable
[release.yml](../.github/workflows/release.yml) la lanza con el token de la GitHub App.

| Flag | Variable | Por defecto |
|---|---|---|
| `--increment` | `CICD_RELEASE_INCREMENT` | `patch` |
| `--release-version` | `CICD_RELEASE_VERSION` | calculada |
| `--next-version` | `CICD_NEXT_VERSION` | calculada |
| `--next-increment` | `CICD_NEXT_INCREMENT` | `patch` |
| `--dev-suffix` | `CICD_DEV_SUFFIX` | `-SNAPSHOT` (Maven/Gradle), vacío en el resto (Python incluido) |
| `--branches` | `CICD_RELEASE_BRANCHES` | `^(main\|master\|release/.+\|hotfix/.+)$` |
| `--tag-prefix` | `CICD_TAG_PREFIX` | `v` |
| `--push` | `CICD_RELEASE_PUSH` | `true` |
| `--changelog` | `CICD_RELEASE_CHANGELOG` | `false`: exige en `CHANGELOG.md` una sección de la versión (`## 1.4.0`, `## [1.4.0] - 2026-01-31`) |
| | `CICD_RELEASE_COMMIT_PREFIX` | `chore(release):` |
| | `CICD_GIT_USER_NAME` / `CICD_GIT_USER_EMAIL` | `github-actions[bot]` |
| | `CICD_GIT_TOKEN` | token con el que se empuja (GitHub App; ver [versionado.md](versionado.md#requisitos-en-github)) |

## version · info

- `cicd version [--format plain|env|json] [--field artifact|project|release]` imprime la versión
  calculada por stdout (`source <(cicd version --format env)` exporta `CICD_*`).
- `cicd info` muestra proveedor (`github` o `local`, forzable con `CICD_PROVIDER`), contexto, tecnología, versiones, herramientas de la imagen y variables `CICD_*`
  (los valores sensibles se ocultan).
