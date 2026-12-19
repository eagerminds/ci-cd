# Versionado del toolkit y procedimiento de actualización

## Versiones, action e imágenes

El toolkit sigue **SemVer** y el mismo [modelo de versiones](versionado.md) que los proyectos
(versión en `VERSION`, tecnología genérica). Cada release `vX.Y.Z` de este repositorio publica
todas las imágenes en GHCR (amd64 y arm64) y, cuando están todas publicadas, mueve el tag mayor
`vX` de la action. Cada merge a
`main` publica una versión de desarrollo `X.Y.Z-dev.N`, donde `X.Y.Z` es la release que prepara y
`N` el número de ejecución de `images.yml`:

| Pieza | Tags |
|---|---|
| Action `eagerminds/ci-cd/actions/cicd` | `vX.Y.Z` y `vX` (se mueve en cada release de esa major) |
| `ghcr.io/eagerminds/cicd-base` | `X.Y.Z`, `X.Y`, `X` |
| `ghcr.io/eagerminds/cicd-<tecnología>` | `<toolchain>-X.Y.Z`, `<toolchain>-X.Y`, `<toolchain>-X` (p. ej. `cicd-java:25-1.4.2`, `25-1.4`, `25-1`) |
| Builds de `main` | Tag git `vX.Y.Z-dev.N` (p. ej. `v1.4.3-dev.57`, creado cuando todas las imágenes están publicadas); imágenes `<toolchain>-X.Y.Z-dev.N` y el canal `<toolchain>-dev` (`dev` en `cicd-base`), que se mueve en cada merge. Solo validación, nunca en producción |

La versión de la action fija la de las imágenes: `@v1` usa `<toolchain>-1`, `@v1.4` usa
`<toolchain>-1.4`, `@v1.4.2` usa `<toolchain>-1.4.2`, `@v1.4.3-dev.57` usa `<toolchain>-1.4.3-dev.57`;
una rama o un SHA usan el canal `<toolchain>-dev`, que cambia con cada merge (una prueba con
`@<sha>` no fija las imágenes: usa `@vX.Y.Z-dev.N`).

| Política de pin en proyectos | Referencia | Recibe |
|---|---|---|
| **Recomendada** | `eagerminds/ci-cd/actions/cicd@v1` | nuevas MINOR y PATCH, compatibles |
| Estricta (regulado/crítico) | `@v1.4.2` | nada hasta que el equipo actualiza |
| Validación de una versión de desarrollo (rama de prueba de un piloto) | `@v1.4.3-dev.57` | esa build exacta de `main` |
| No permitida | `@main`, una rama o un SHA (canal `dev`, cambia con cada merge) | — |

Dependabot (`package-ecosystem: github-actions`) propone las subidas cuando el proyecto fija una
versión exacta.

Compatibilidad garantizada:

- **PATCH**: correcciones y parches de seguridad de imagen. Mismos parámetros y comportamiento.
- **MINOR**: nuevas operaciones, parámetros, tecnologías o destinos, compatibles hacia atrás. Lo
  nuevo es opt-in.
- **MAJOR**: cambios incompatibles (parámetros eliminados, comportamientos por defecto distintos).
  Se anuncian en el [CHANGELOG](../CHANGELOG.md) con guía de migración y se mantiene la major
  anterior con parches de seguridad al menos 6 meses.

El tag `X.Y.Z` de una imagen no se reescribe nunca.

## Actualizar un proyecto

1. Lee el [CHANGELOG](../CHANGELOG.md) entre tu versión y la nueva.
2. Cambia la referencia de la action en tus workflows (todas a la vez).
3. Abre una PR: el workflow de PR valida build, test y Sonar con la nueva versión.
4. Valida los jobs de despliegue en un entorno no productivo (`workflow_dispatch` o `main`).
5. Mergea.

Si algo falla, volver atrás es revertir el cambio de referencia.

## Publicar una nueva versión del toolkit (mantenimiento)

1. Cambios por PR con tests (`make check`) y entrada en
   `CHANGELOG.md` (sección *Unreleased*). El workflow [`ci.yml`](../.github/workflows/ci.yml) lo
   comprueba y prueba la action con una imagen construida en el propio job.
2. Merge a `main` → [`images.yml`](../.github/workflows/images.yml) publica las imágenes
   `<toolchain>-X.Y.Z-dev.N` y `<toolchain>-dev`, y crea el tag `vX.Y.Z-dev.N` (con el
   `GITHUB_TOKEN`: no dispara otros workflows). Para validarla con un proyecto piloto, usa
   `eagerminds/ci-cd/actions/cicd@vX.Y.Z-dev.N` en una rama de prueba: la versión aparece en el
   resumen del workflow y en los tags del repositorio.
3. Lanza el workflow [**release**](../.github/workflows/release.yml) eligiendo
   `patch`/`minor`/`major`: crea el tag `vX.Y.Z` con `cicd release` (dogfooding).
4. El tag dispara `images.yml`, que publica las imágenes `X.Y.Z` y mueve `X.Y` y `X`: si `main`
   ya construyó ese contenido (el commit de versión solo cambia `VERSION` y `CHANGELOG.md`),
   promueve las imágenes de su última versión de desarrollo en vez de recompilarlas (segundos en
   lugar de la matriz completa); el commit de versión no publica otra versión de desarrollo.
   Cuando están todas publicadas, mueve el tag `vX` de la action a la release: `@vX` nunca apunta a una
   versión cuyas imágenes aún no existen. Si no es la última release de esa major (reconstruir un
   tag anterior), `vX` no se mueve.
5. Comunica la versión con el resumen del CHANGELOG. Para majors, abre PRs de actualización en los
   repositorios consumidores o acompaña a los equipos.

### Configuración única del repositorio

- Secretos `RELEASE_APP_ID` y `RELEASE_APP_PRIVATE_KEY` de la GitHub App de releases (el tag
  empujado con su token dispara `images.yml`; con el `GITHUB_TOKEN` no lo haría).
- La visibilidad de las imágenes (públicas): ver [Visibilidad del repositorio y de las imágenes](#visibilidad-del-repositorio-y-de-las-imágenes).
- Para la primera publicación sin GitHub App, desde el commit de `main` cuyo `VERSION` sea `1.0.0`, sube el tag anotado `v1.0.0`: el workflow `images` de ese tag publica las imágenes (promueve las de desarrollo de ese commit si ya existen) y crea `v1`. Después, haz públicos los paquetes `cicd-*` y prueba `eagerminds/ci-cd/actions/cicd@v1` con `run: version` desde otro repositorio antes de incorporar despliegues.

### Visibilidad del repositorio y de las imágenes

El repositorio `eagerminds/ci-cd` y las imágenes `cicd-*` son **públicos**
([ADR-0007](adr/0007-visibilidad.md)): cualquier repositorio, público o privado, de cualquier
organización, usa la action, los workflows y las imágenes sin configurar accesos ni
`packages: read`, y en local las imágenes se descargan sin `docker login`. Los runners estándar de
GitHub son gratuitos para los workflows de cicd. La visibilidad de cada proyecto es suya.

GHCR crea cada paquete nuevo como privado. Tras la primera publicación de cada imagen (todas al
arrancar el repositorio, y después cada línea nueva de [`images/matrix.txt`](../images/matrix.txt)):

1. Si la organización no lo permite, habilita los paquetes públicos en **Organization settings →
   Packages → Package creation**.
2. En el paquete `cicd-*`: **Package settings → Danger Zone → Change visibility → Public**.

> **Irreversible**: GitHub no permite volver a hacer privado un paquete público. Las imágenes y el
> código no deben contener nada interno: los valores de cada organización van en las variables y
> los secretos de los proyectos. cicd aplica las medidas de
> [seguridad para repositorios públicos](seguridad.md#github).

La action también descarga imágenes privadas (con el `GITHUB_TOKEN` del job, `packages: read` y
acceso de lectura del repositorio en **Package settings → Manage Actions access**), por ejemplo las
de una copia de cicd en otra cuenta.

## Actualizar toolchains y herramientas

- Nueva versión de toolchain (Java 25, Node 24…): una línea en [`images/matrix.txt`](../images/matrix.txt) → release MINOR.
- Herramientas (kubectl, Helm, Docker, buildx, Sonar scanner, AWS CLI): [`images/versions.env`](../images/versions.env) → PATCH o MINOR según impacto.
- Imágenes base con parches de seguridad: cualquier release reconstruye todas las imágenes; se
  recomienda al menos un PATCH mensual.
- Retirar un toolchain sin soporte (Node 18, .NET 6.0…): anunciar en CHANGELOG y eliminar en la siguiente MAJOR.
