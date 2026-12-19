# Changelog

Formato basado en [Keep a Changelog](https://keepachangelog.com/es-ES/1.1.0/). El proyecto sigue
[SemVer](https://semver.org/lang/es/): ver [docs/actualizacion.md](docs/actualizacion.md).

## [1.0.0] - 2026-12-18

Primera versión del CI/CD reutilizable por todos los proyectos de Eager Minds: el toolkit `cicd`,
que hace las mismas operaciones en GitHub Actions y en local, y las imágenes runner que lo llevan
junto con el toolchain de cada tecnología.

### Añadido

- **Action `eagerminds/ci-cd/actions/cicd`**: ejecuta una operación del toolkit (`run: build`) en
  la imagen runner elegida, con el workspace, el socket de Docker, OIDC y el contexto del workflow.
  La referencia de la action fija la versión del toolkit y de las imágenes (`@v1`, `@vX.Y.Z`,
  `@vX.Y.Z-dev.N`); `toolkit-ref` la elige cuando no se usa por un tag de versión. La salida
  `version` devuelve la versión calculada.
  - `image`: `base`, `<tecnología>:<toolchain>` (`java:25`, `node:26-browsers`…), una referencia
    completa, `auto` o `native`.
  - `image: auto`: el toolchain del `.tool-versions` del proyecto (`java 25` → `java:25`,
    `nodejs 26` → `node:26`; también PHP, Python, Swift y .NET). Si el fichero tiene varias
    herramientas, decide el descriptor del proyecto. Sin `.tool-versions`, `base` para los proyectos
    sin descriptor conocido (make, genéricos); los demás fallan y piden añadirlo.
  - `image: native` ([ADR-0005](docs/adr/0005-modo-nativo.md)): el toolkit en el propio runner, sin
    contenedor, para Xcode en los runners macOS (instala bash ≥ 4.4 con Homebrew si falta).
  - Caché de dependencias entre ejecuciones: Maven, Gradle, npm, Composer, NuGet, pip, uv, Poetry,
    SwiftPM y Sonar.
  - Descarga las imágenes de GHCR sin credenciales y, si GHCR lo rechaza, con el token del job, en
    una configuración de Docker temporal: pueden ser públicas o privadas.
  - El contenedor recibe el contexto del workflow, la configuración del toolkit (`CICD_*`, `AWS_*`,
    `SONAR_*`…), el `GITHUB_TOKEN` del job y las variables que se nombren en `CICD_FORWARD_ENV`.
    `github-packages-token` (`CICD_GITHUB_PACKAGES_TOKEN`) solo se usa para `publish github` y
    `publish ghcr`.
- **Workflows reutilizables** ([ADR-0008](docs/adr/0008-workflows-reutilizables.md)), una capa
  opcional sobre la action que usa el toolkit y las imágenes de la versión con la que se les llama:
  - `project.yml`: el pipeline de un proyecto de cualquier tecnología. Siempre `test` y `package`,
    y `sonar` si se pide. En cualquier ejecución de la rama por defecto o de un tag `v*` que no sea
    de una pull request (push, manual, programada o `repository_dispatch`), `publish` y, con
    `deploy`, un job de despliegue en su environment. Imagen `auto` por defecto y destino de
    publicación de las variables `CICD_PUBLISH_<ECOSISTEMA>` del repositorio o de la organización.
  - `projects.yml`: repositorios con varios proyectos (librerías generadas o monorepos). Un comando
    del proyecto deja el manifiesto `.cicd/projects.json` y cada proyecto pasa por `project.yml` en
    paralelo, en su imagen y en un job con su nombre. En las pull requests mantiene un comentario
    con el informe y comprueba las aprobaciones requeridas.
  - `release.yml`: release manual con `cicd release`, con el token de la GitHub App si existe.
  - Declaran como opcionales sus secretos (`SONAR_TOKEN`, `NPM_TOKEN`, `CICD_APPROVALS_TOKEN`,
    `RELEASE_APP_*`): desde la organización de cicd llegan con `secrets: inherit` y desde otra se
    pasan por nombre.
- **Toolkit `cicd`** con las operaciones `info`, `version`, `build`, `test`, `sonar`, `package`,
  `install`, `publish`, `deploy`, `rollback`, `release` y `pr`. Adaptadores de proveedor para GitHub
  Actions (con el resumen de cada operación en el job) y local. Enmascarado de secretos en logs e
  informes, validación de parámetros, `--dry-run`, informes JSON de trazabilidad en
  `.cicd/reports/` y ficheros temporales en un directorio privado de cada ejecución.
  - `test` deja informes JUnit (en .NET, convertidos desde TRX) y la cobertura.
  - `sonar` analiza con el scanner de cada tecnología y, por defecto, falla si no pasa el quality
    gate.
  - `version` imprime la versión calculada (`--format plain|env|json`).
- **Tecnologías**: Maven, Gradle, Node (npm, yarn y pnpm; Angular, React, Vue), PHP (Composer),
  .NET, Python, Swift, Make y proyectos genéricos.
  - Node: los workspaces de npm van en *lockstep*: `release` lleva la versión de la raíz a todos
    los paquetes y a los rangos entre ellos y regenera el lockfile, y `publish` publica cada paquete
    no privado en el orden de sus dependencias. `CICD_NODE_PUBLISH_DIR` empaqueta y publica un
    directorio construido (el `dist` de una librería Angular).
  - Python (`pyproject.toml`, `setup.py`, `setup.cfg` o `requirements.txt`) con pip, uv o Poetry:
    dependencias en `.venv`, pytest con JUnit y cobertura, wheel + sdist o zip de aplicación con sus
    dependencias (Lambda) y versiones PEP 440 (`<siguiente>.dev<build>`).
  - Swift: aplicaciones de escritorio macOS (Xcode) y paquetes SwiftPM. Build y test con
    `xcodebuild` (JUnit con xcbeautify, `.xcresult`, cobertura) o `swift build/test`. La versión va
    en `MARKETING_VERSION` (`cicd release` la actualiza en todos los targets) o, en un paquete, en
    un fichero `VERSION` junto a `Package.swift`. `package` archiva la app con
    `CURRENT_PROJECT_VERSION` = número de ejecución y genera el zip de la `.app` y de los dSYMs,
    deja el archivo fuente de las librerías y construye ejecutables SwiftPM (universales con
    `CICD_SWIFT_ARCHS`). Los paquetes SwiftPM funcionan también en Linux; los proyectos de Xcode
    necesitan un runner macOS con `image: native`.
  - **Firma y notarización de apps macOS** ([ADR-0006](docs/adr/0006-firma-macos.md)): con los
    secretos de Apple, `package` firma con *Developer ID* y *hardened runtime* en un keychain
    temporal, exporta (`developer-id`), notariza con `notarytool` (clave de API de App Store Connect
    o Apple ID) y graba el ticket. Genera zip y/o DMG firmado (`CICD_XCODE_PACKAGE_FORMATS`),
    instala los perfiles de aprovisionamiento y admite firma automática del proyecto con la clave de
    API. Al salir no queda nada en el runner.
  - Make: ejecuta los targets `build`, `test` y `package` del `Makefile` (configurables) y recoge
    los artefactos que genera.
  - Genéricos: versión del fichero `VERSION` o de los tags de git; zip, o sitio estático si hay un
    `index.html`.
- **Modelo de versiones** ([ADR-0002](docs/adr/0002-modelo-versiones.md),
  [versionado](docs/versionado.md)): las builds que no son de un tag generan una pre-release única,
  `<siguiente>-dev.<build>` (p. ej. `1.4.1-dev.57`, que SemVer ordena por el número de build), y
  las releases salen de los tags `v*`. La versión del proyecto sale del descriptor (con `-SNAPSHOT`
  en Maven y Gradle) o, en PHP, Python, Swift y genéricos sin versión declarada, del último tag.
  Una versión final del descriptor aún no publicada genera `X.Y.Z-dev.N` de esa misma versión, la
  que publicaría `cicd release`.
- **`cicd release`**: fija la versión final en el descriptor, hace el commit
  `chore(release): X.Y.Z` y el tag anotado `vX.Y.Z`, pone la siguiente versión de desarrollo cuando
  la tecnología la usa (`-SNAPSHOT`) y lo sube todo en un push atómico, solo desde las ramas
  permitidas (por defecto `main`, `master`, `release/*` y `hotfix/*`). Hace push con el token de
  una GitHub App (`CICD_GIT_TOKEN`), para que el tag lance el pipeline que publica la release. Con
  `--changelog`, exige en `CHANGELOG.md` una sección de la versión que se publica.
- **Empaquetado** en `.cicd/artifacts/`, con un `MANIFEST` de sha256: nativo de cada tecnología
  (JAR/WAR, paquete npm, NuGet, wheel, zip de aplicación, sitio estático…), `zip` (p. ej. un bundle
  de CodeDeploy) y `docker`.
  - `package docker`: etiquetas `<versión>` y `sha-<commit>`, `APP_VERSION` como build arg y
    etiquetas OCI de trazabilidad. En CI añade el canal móvil `latest` en las releases (salvo en el
    hotfix de una línea anterior) y `dev` en la rama por defecto (`--channel none` lo desactiva);
    los despliegues usan siempre la versión, nunca el canal.
  - `package docker --static`: imagen de un sitio estático sin Dockerfile, con nginx sin root fijado
    por digest, puerto 8080, `/health`, cabeceras de seguridad y caché por tipo de fichero (`--spa`
    para aplicaciones de una página), lista para `deploy eks|ecs|ec2`.
- **Publicación** en `github`, `npmjs`, `codeartifact`, `s3`, `ghcr` y `ecr`. Las releases publican
  versiones finales y el resto de builds, versiones de desarrollo únicas; desde una pull request no
  se publica salvo con `CICD_PUBLISH_ALLOW_PR=true`.
  - Sin destino, `cicd publish` usa el de `CICD_PUBLISH_MAVEN`, `_NPM`, `_NUGET`, `_COMPOSER`,
    `_PYTHON`, `_SWIFT` o `_GENERIC` (un destino con sus opciones, o `none`). Por defecto, Maven,
    npm y NuGet van a GitHub Packages y el resto no se publica. Los paquetes npm privados
    (aplicaciones, frontends) no se publican.
  - `github`: GitHub Packages para Maven, Gradle, npm y NuGet. Las demás tecnologías suben sus
    artefactos a la GitHub Release del tag, que se crea como borrador con notas generadas por GitHub
    y se publica tras subirlos (compatible con releases inmutables); repetir el job retoma el
    borrador. `--draft` la deja para revisión, `--file` elige los artefactos y `--release` la usa
    también en las tecnologías con registro.
  - npm: dist-tag `dev` para las versiones de desarrollo (`CICD_NPM_PRERELEASE_TAG`), `next` para
    las pre-releases de un tag y `release-<major>.<minor>` para el hotfix de una línea anterior; las
    versiones ya publicadas se omiten. `--provenance` (npmjs solo la verifica en repositorios
    públicos: desde uno privado avisa y publica sin ella) y `--sbom` (CycloneDX).
  - `codeartifact`: con la herramienta de cada ecosistema (Maven, Gradle, npm, NuGet, twine y el
    registro Swift SE-0292, con `CICD_SWIFT_REGISTRY_SCOPE` y `CICD_SWIFT_REGISTRY_NAME`); PHP, make
    y genéricos, como paquete genérico.
  - `s3`: almacén de artefactos por versión. Para PHP, un repositorio Composer estático
    (`--composer-url`: `packages.json` y zips) con escrituras concurrentes seguras.
  - `ghcr` y `ecr`: la imagen de `package docker`. Si un repositorio con tags inmutables rechaza
    mover un canal, avisa y continúa.
- **`cicd install`**: instala la librería en el repositorio local de su ecosistema para usarla en la
  máquina antes de publicarla. Maven y Gradle, en el repositorio local de Maven; npm, PHP
  (repositorio Composer de tipo *artifact*), Python, NuGet, Swift y genéricos, en
  `~/.cicd/repository`. En un contenedor como root, los ficheros quedan del dueño del repositorio.
- **Despliegue y rollback** en `eks`, `ecs`, `ec2`, `s3`, `lambda` y `github-pages`, en un job con
  su environment de GitHub. Los entornos protegidos (`CICD_PROTECTED_ENVIRONMENTS`; por defecto
  `prod`, `production`, `pro` y `prd`) solo aceptan versiones finales.
  - `eks`: Helm con el chart corporativo (u otro), `deploy/values.yaml` y
    `deploy/values-<entorno>.yaml`, y vuelta atrás automática si el despliegue falla.
  - `ecs`: nueva revisión de la task definition con la imagen y actualización del servicio.
  - `ec2`: CodeDeploy con un bundle con `appspec.yml` o con una imagen Docker (`--image` /
    `--docker`: el toolkit genera el bundle que hace login en ECR, sustituye el contenedor y
    comprueba `--health-path`).
  - `s3`: sitio estático con invalidación de CloudFront; `--releases-uri` guarda cada versión para
    poder volver a ella.
  - `lambda`: código zip/jar o imagen, versión publicada con la versión de la aplicación y alias
    (por defecto `live`); compatible con SnapStart.
  - `github-pages`: el sitio en la rama de Pages (por defecto `gh-pages`), un commit por despliegue,
    con `--prefix` para varios sitios en una rama y `--cname`.
  - `cicd rollback` vuelve al despliegue anterior del entorno, o al que se indique con `--to`.
- **Pull requests**: `cicd pr comment` escribe el comentario del pipeline en la pull request y lo
  actualiza en cada ejecución (`--marker` distingue varios). `cicd pr approvals` falla si un usuario
  o equipo (`org/team`, con `CICD_APPROVALS_TOKEN`) obligatorio no ha aprobado la pull request; los
  revisores salen de `--require` o de un JSON de un paso anterior (`--require-file`).
- **AWS** ([ADR-0003](docs/adr/0003-oidc.md)): autenticación con el OIDC de GitHub, sin claves, y
  resolución de dependencias privadas desde CodeArtifact (Maven, Gradle, npm, NuGet y Python).
- **Imágenes runner** ([ADR-0001](docs/adr/0001-imagenes-runner.md)) multiarquitectura (amd64 y
  arm64) en GHCR: `cicd-base`, `cicd-java` (8, 11, 17, 21, 25), `cicd-node` (18, 20, 22, 24, 26, y
  `22-browsers`, `24-browsers` y `26-browsers` con Chromium), `cicd-php` (8.1–8.5), `cicd-python`
  (3.11–3.15), `cicd-swift` (6.0–6.4) y `cicd-dotnet` (6.0, 8.0, 9.0, 10.0).
  - Todas llevan el toolkit, git, jq, make, zip, la CLI de Docker con buildx, la AWS CLI v2 y
    sonar-scanner; `base`, además, kubectl y Helm. Cada imagen trae las herramientas de su
    ecosistema: Maven (Gradle, con el wrapper del proyecto), Corepack (yarn y pnpm), Composer con
    pcov, uv, Poetry y twine, o el SonarScanner de .NET. Las versiones de las herramientas comunes
    están fijadas en `images/versions.env`.
  - Etiquetas `<toolchain>-X.Y.Z` y las móviles `<toolchain>-X.Y` y `<toolchain>-X` (`base`, sin
    toolchain, solo con la versión). Cada merge a `main` publica `<toolchain>-X.Y.Z-dev.N`, el
    canal `<toolchain>-dev` y el tag git `vX.Y.Z-dev.N`: la action usada con ese tag selecciona
    esas imágenes, así que una prueba con un piloto es reproducible.
  - El tag mayor de la action (`v1`) se mueve cuando la release ha publicado todas sus imágenes, y
    solo a la última release de esa major: `@v1` nunca apunta a imágenes que aún no existen.
  - Incluyen `LICENSE` y `NOTICE`; las herramientas de terceros conservan sus licencias.
- **Chart Helm** `charts/app` para servicios HTTP sin estado en EKS (el de `cicd deploy eks`):
  Deployment, Service, Ingress (ALB), HPA, PodDisruptionBudget y ServiceAccount (IRSA), sondas en
  `/health`, ejecución sin root y anotaciones de trazabilidad del despliegue.
- **Visibilidad** ([ADR-0007](docs/adr/0007-visibilidad.md)): cicd y sus imágenes son públicos, así
  que cualquier repositorio, público o privado, de cualquier organización, los usa sin configurar
  accesos ni `packages: read`. La visibilidad de cada proyecto es independiente, y la documentación
  de seguridad recoge las medidas para los repositorios públicos, empezando por el propio cicd.
- **Licencia** [Apache 2.0](LICENSE), con los avisos de [NOTICE](NOTICE).
- **Documentación** (guía rápida, configuración, operaciones, versionado, actualización,
  arquitectura, seguridad, resolución de problemas, contribución y ADRs) y **ejemplos** de
  workflows en `examples/` con las últimas LTS (Java 25, Node 26, .NET 10 y PHP 8.5): Java en EKS,
  ECS Fargate y Lambda, .NET en ECS, PHP en EC2 con CodeDeploy, React y Angular en S3 con
  CloudFront, apps macOS, librerías, monorepos y los workflows reutilizables.
- **Desarrollo del repositorio** solo con Docker: `docker compose run --rm dev make check`
  (shellcheck, tests del toolkit, Helm lint y actionlint), o `make <target>` en la máquina, que lo
  ejecuta en el contenedor de desarrollo. Workflows `ci`, `images` y `release`: las imágenes se
  construyen en un runner de cada arquitectura, una release promueve las de la última versión de
  desarrollo en lugar de recompilarlas, y los commits que solo cambian la versión o la
  documentación no publican una versión de desarrollo nueva. Dependabot actualiza las actions.
