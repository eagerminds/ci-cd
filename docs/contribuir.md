# Contribuir y mantener

## Entorno de desarrollo

Solo hace falta Docker. El contenedor de desarrollo ([`dev.Dockerfile`](../dev.Dockerfile),
[`compose.yaml`](../compose.yaml)) trae bash 5, git, jq, make, shellcheck, Helm, actionlint y la
CLI de Docker con buildx (usa el socket de la máquina para construir imágenes). En la máquina,
`make <target>` ejecuta el target en ese contenedor (`docker compose run --rm dev make <target>`),
y lo reconstruye si cambia `dev.Dockerfile`:

```bash
make check                           # lint, tests, chart y actionlint
make test FILTER=deploy              # un fichero o test concreto
make images FILTER=java JOBS=4       # imágenes runner en local (ghcr.io/eagerminds/cicd-…:<toolchain>-dev)
make images FILTER=php:8.5,node:26   # solo esos toolchains
docker compose run --rm dev          # shell interactiva
```

`make images` construye varias imágenes a la vez (`JOBS`, 4 por defecto): cada una tiene su propia
imagen base, así que son independientes. Cada build deja su log en `build/images/<imagen>.log`; un
fallo no detiene las demás y al final se muestran las últimas líneas de su log. En CI, el workflow
`images` lanza un job por tecnología de `images/matrix.txt` y, dentro de cada uno, sus toolchains
en paralelo.

Lo que cuesta una imagen nueva y cómo lo evita la caché:

- **Herramientas comunes** (Docker CLI, buildx, AWS CLI, kubectl, Helm, SonarScanner): las descarga
  una vez por arquitectura la etapa `tools` del Dockerfile ([`download-tools.sh`](../images/common/download-tools.sh)),
  que no depende de la imagen base, así que todas las imágenes la comparten. Se ejecuta en la
  plataforma del builder: en un build multiplataforma no se emula. Cada imagen copia lo que
  necesita ([`install-tools.sh`](../images/common/install-tools.sh)) e instala sus paquetes del sistema.
- **Capas separadas**: herramientas comunes, las de cada tecnología y, al final, el toolkit y su
  versión. Cambiar el toolkit solo reconstruye las últimas capas, y cambiar el script de una
  tecnología no reconstruye las imágenes de las demás.
- **En local**, la caché de BuildKit. Docker Desktop la limita (*Settings → Docker Engine*,
  `builder.gc.defaultKeepStorage`, 20 GB por defecto) y la matriz completa ocupa más: al construir
  todas, se borra la caché de las primeras y la siguiente vez se reconstruyen. Para trabajar con
  toda la matriz, sube ese límite (p. ej. a `"100GB"`); si no, construye solo las que necesites
  (`FILTER`).
- **En CI**, cada ejecución empieza sin caché: con `--push`, las imágenes publicadas por la
  ejecución anterior (`<toolchain>-dev`) son la caché de la siguiente. Llevan los metadatos de la
  caché (*inline cache*), así que una capa que no cambia ni se reconstruye ni se vuelve a subir, sin
  almacenamiento adicional (`CICD_IMAGES_REGISTRY_CACHE=false` lo desactiva). Una imagen base
  nueva (`maven:3.9-eclipse-temurin-21` se actualiza a menudo) reconstruye las capas de esa imagen,
  como debe ser.
- **Ni descargar ni cargar lo que no cambia**: con `--push`, cada imagen va directa al registro, sin
  cargarla en Docker (eso descargaría y descomprimiría todas sus capas, más de 1 GB en swift). La
  prueba de humo (`cicd --version`) es un `RUN` del Dockerfile, antes de la versión; el toolkit y la
  versión van en capas propias (`COPY --link`), que no necesitan las de debajo. Así, un commit que
  no toca `images/` ni `toolkit/` solo sube la capa de la versión, y uno que toca el toolkit repite
  la prueba de humo (que sí descarga las capas) sin cargar la imagen en Docker. Por eso, después de
  `ARG TOOLKIT_VERSION` no puede ir ningún `RUN` ni nada que cree ficheros (`WORKDIR`): se
  repetiría con cada versión y descargaría todas las capas. Sin `--push` (`make
  images`), la imagen se carga en Docker y se prueba con `docker run`.
- **Cada plataforma en su runner**: `images.yml` construye cada imagen en un runner amd64
  (`ubuntu-latest`) y en otro arm64 (`ubuntu-26.04-arm`), sin emular nada. Con QEMU, arm64 iba unas
  diez veces más lento: compilar las extensiones de PHP llevaba más de hora y media. Cada job publica
  sus imágenes por digest, sin tags (`build-images.sh --push --platforms linux/arm64 --digests DIR`),
  y el job `publish` publica los tags de las dos plataformas (`build-images.sh --merge DIR`). Si una
  toolchain falla, se publican las demás y `publish` falla por ella.
- **Una release no se recompila**: el tag de una release cuyo contenido ya construyó `main` (solo
  cambian `VERSION`, `CHANGELOG.md`, `README.md`, `SECURITY.md` o `docs/` desde el último tag `vX.Y.Z-dev.N`, que
  solo existe si se publicaron todas sus imágenes) no lanza la matriz: `publish` promueve las
  imágenes de esa versión de desarrollo (`build-images.sh --promote X.Y.Z-dev.N`). Cada imagen de
  la release es la de desarrollo más una capa con su versión (`/opt/cicd/VERSION`) y la etiqueta
  `org.opencontainers.image.version`: `FROM` y `COPY --link` no ejecutan nada, así que las dos
  plataformas salen de un solo runner en segundos y el registro ya tiene el resto de capas. Para
  construirlas de cero (p. ej. si se borraron las de desarrollo), lanza `images` a mano sobre el tag
  con `rebuild`.
- **Commits que no cambian las imágenes**: un push a `main` que solo toca esos mismos ficheros (el
  commit de versión de `cicd release`, documentación) no lanza `ci.yml` ni `images.yml`
  (`paths-ignore`, igual en los dos): no hay versión de desarrollo nueva con el mismo contenido que
  la anterior. GitHub no evalúa los filtros de rutas en los tags, así que las releases siempre se
  publican. Las PRs lanzan `ci.yml` siempre, para que los checks obligatorios informen.
- **Seguimiento en CI**: el log de cada build va a un fichero, así que el paso escribe cada 5 minutos
  en qué paso va cada build (`CICD_IMAGES_PROGRESS`), sube los logs completos como artefacto del run
  (`logs-<imagen>-<arquitectura>`, también si se cancela) y cada job tiene un límite de 60 minutos.
- **Disco en CI**: un runner deja unos 20 GB libres, y cada job construye varias toolchains a la
  vez. `images.yml` borra SDKs del runner que no usa, mueve Docker al disco temporal (`/mnt`) si
  tiene más espacio libre, construye swift de dos en dos y recorta la caché de build tras cada
  imagen (`CICD_IMAGES_PRUNE_TO`). El borrado va en segundo plano: tarda hasta 3 minutos en amd64,
  y los builds solo llenan el disco cuando reconstruyen capas, después de descargar sus imágenes
  base; con todo en caché, casi no lo usan.
- **La CI de este repositorio** (`ci.yml`) también parte de caché: el contenedor de desarrollo sale de
  la caché de GitHub Actions ([`.github/actions/dev-container`](../.github/actions/dev-container/action.yml);
  es pequeño, así que cabe de sobra en sus 10 GB), y la imagen `base` que construye para probar la
  action usa como caché la publicada en GHCR (`--cache-registry ghcr.io/eagerminds`): solo se
  construyen las capas que cambia el commit. Sin acceso a GHCR (una PR desde un fork) se construye
  entera.

## Estructura

```
actions/cicd/action.yml     action que usan los proyectos: resuelve la imagen y ejecuta cicd
toolkit/
  bin/cicd                  dispatcher: opciones globales, carga, trazas, informe
  ops/<operación>.sh        usage() + op_main(): parámetros y orquestación
  lib/core.sh               logging, errores, máscaras, run/run_mut, retry, poll
  lib/cli.sh                parser de opciones y validadores
  lib/context.sh            interfaz de proveedor, cabecera, informes, estado .cicd/
  lib/providers/*.sh        adaptadores de proveedor de CI: github, local
  lib/version.sh            aritmética de versiones y modelo de versiones
  lib/aws.sh, codeartifact.sh, git.sh, sonar.sh
  lib/tech.sh + tech/*.sh   detección y adaptadores por tecnología
  lib/deploy-params.sh      parámetros de destinos (deploy y rollback)
  lib/targets/*.sh          images (ecr, ghcr), github-packages, codeartifact, s3-artifact, eks, ecs, ec2, s3-static
images/                     Dockerfile único, matriz, versiones, scripts de instalación
charts/app                  chart Helm corporativo
examples/                   workflows de GitHub Actions por tipo de proyecto
tests/                      harness + tests (tests/unit/*.test.sh)
.github/workflows/          ci (comprobaciones), images (GHCR) y release
```

## Convenciones de código

- El toolkit solo se ejecuta en sus imágenes (bash 5, `set -Eeuo pipefail`). Código, ayuda y logs
  en inglés; documentación en español.
- Todo comando externo con `run` (se imprime enmascarado); si cambia estado externo, `run_mut`
  (respeta `--dry-run`).
- Parámetros: `cli_init "<spec>" "$@"` + `opt nombre VARIABLE defecto` + validadores. Cada
  parámetro nuevo debe tener variable `CICD_*` equivalente y aparecer en `usage()` y en
  [operaciones.md](operaciones.md).
- Errores con `die_usage` (2), `die_pre` (3) o `die` (1) y un mensaje que diga cómo resolverlo.
- Secretos: `mask "$valor"` en cuanto se obtienen; nunca en argumentos si la herramienta acepta
  variable de entorno o stdin; nunca escritos en el workspace.
- Información de trazabilidad relevante con `report_set clave valor`.
- Nada específico de una aplicación: si hace falta, es un parámetro con un valor por defecto sensato.
- Nada específico de un proveedor de CI fuera de `lib/providers/`: las operaciones solo leen `CTX_*`.

## Añadir una tecnología

1. `toolkit/lib/tech/<t>.sh` implementando la interfaz (ver [arquitectura.md](arquitectura.md#adaptadores-de-tecnología)).
2. Añadirla a `CICD_TECHS` en `lib/tech.sh` en el orden de detección adecuado.
3. `images/tech/<t>.sh` + líneas en `images/matrix.txt` y la tecnología en la matriz de `images.yml`.
4. Tests en `tests/unit/tech.test.sh` (detección, versión, comandos con mocks).
5. Documentación y ejemplo.

## Añadir un destino de despliegue

1. `SPEC` y `<destino>_params` en `lib/deploy-params.sh`, y el destino en `DEPLOY_TARGETS`.
2. `lib/targets/<destino>.sh` con `<destino>_deploy` y `<destino>_rollback`.
3. Casos en `ops/deploy.sh` y `ops/rollback.sh` + `usage()`.
4. Tests con `mock aws …` en `tests/unit/deploy.test.sh`.

## Añadir un proveedor de CI

1. `toolkit/lib/providers/<p>.sh` con `provider_<p>_detect`, `_context` (rellena los `CTX_*`),
   `_oidc_token AUDIENCIA`, `_oidc_hint` y `_summary` (ver [ADR-0004](adr/0004-github-primero.md)).
2. Añadirlo a `CICD_PROVIDERS` en `lib/context.sh`, antes de `local`.
3. La pieza de integración del proveedor (equivalente a la action) fuera del toolkit.
4. Tests como `tests/unit/github.test.sh`.

## Tests

Cada test corre en un sandbox (repo git temporal, PATH con mocks, sin variables de CI). Helpers:
`mock`, `github_env`, `github_branch`, `github_tag`, `github_pr`, `aws_env`, `run_cicd`,
`assert_*` (ver `tests/lib/harness.sh`). Las herramientas externas (aws, helm, kubectl, docker,
mvn, npm, curl…) siempre se simulan. `tests/unit/action.test.sh` prueba la resolución de imagen de
la action.

## Checklist de PR

- [ ] `make check` en verde (lint, tests, chart, actionlint)
- [ ] Parámetros nuevos documentados (usage + docs) y con variable `CICD_*`
- [ ] Sin cambios incompatibles en una MINOR/PATCH
- [ ] Entrada en `CHANGELOG.md`
