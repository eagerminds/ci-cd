# ci-cd — Operaciones CI/CD corporativas de Eager Minds

Repositorio **genérico y reutilizable por todos los proyectos** con las operaciones CI/CD de la
compañía: compilación, tests, calidad (Sonar), construcción de artefactos, publicación, despliegue,
versionado de releases y rollback.

Los proyectos no copian scripts ni dependen de lo instalado en la máquina. Lo habitual es llamar a
un **workflow reutilizable**: la imagen sale del `.tool-versions` del proyecto y el destino de
publicación de las variables de la organización, así que el workflow del proyecto solo dice cuándo
se ejecuta:

```yaml
on:
  pull_request:
  push: { branches: [main], tags: ['v*'] }
permissions: { contents: read, packages: write, id-token: write }
jobs:
  pipeline:
    uses: eagerminds/ci-cd/.github/workflows/project.yml@v1
    secrets: inherit
```

`project.yml` hace `test` y `package` siempre y `publish` en `main` y en los tags; `projects.yml`
hace lo mismo con cada proyecto de un repositorio que produce varios (librerías generadas,
monorepos), y `release.yml` lanza las releases ([ADR-0008](docs/adr/0008-workflows-reutilizables.md)).

Quien necesite otra cosa compone sus jobs con la action `cicd`, que ejecuta una operación del
toolkit en su imagen Docker: decide **qué operaciones** ejecuta, **en qué orden** y **bajo qué
condiciones** (ramas, pull requests, tags, entornos, ejecuciones manuales). Los pipelines o pasos
propios de un proyecto viven en ese proyecto, nunca aquí.

```yaml
jobs:
  build:
    runs-on: ubuntu-latest
    permissions: { contents: read, id-token: write }
    steps:
      - uses: actions/checkout@v4
      - uses: eagerminds/ci-cd/actions/cicd@v1
        with: { image: 'java:25', run: build }
      - uses: eagerminds/ci-cd/actions/cicd@v1
        with: { image: 'java:25', run: test }
      - uses: eagerminds/ci-cd/actions/cicd@v1
        with: { image: 'java:25', run: package }
      - uses: eagerminds/ci-cd/actions/cicd@v1
        with: { run: package docker }
      - uses: eagerminds/ci-cd/actions/cicd@v1
        with:
          run: publish ecr
          aws-role-arn: ${{ vars.CICD_BUILD_ROLE_ARN }}
```

cicd y las imágenes runner son públicos ([ADR-0007](docs/adr/0007-visibilidad.md)): cualquier
repositorio, público o privado, los usa sin configurar accesos ni `packages: read`, y la
visibilidad de cada proyecto es independiente. Ver
[visibilidad del repositorio y de las imágenes](docs/actualizacion.md#visibilidad-del-repositorio-y-de-las-imágenes).

En local, sin `docker login`:

```bash
docker run --rm -v "$PWD:/workspace" -v /var/run/docker.sock:/var/run/docker.sock \
  ghcr.io/eagerminds/cicd-java:25-1 cicd build
```

## Qué incluye

| Pieza | Ruta | Descripción |
|---|---|---|
| Workflows reutilizables | [`.github/workflows`](.github/workflows) | `project.yml` (un proyecto), `projects.yml` (varios proyectos de un repositorio) y `release.yml` (releases), para llamar con `uses:` desde los proyectos. |
| Action `cicd` | [`actions/cicd`](actions/cicd/action.yml) | Lo que usan los workflows: ejecuta una operación en la imagen del toolkit con el contexto del workflow (OIDC, tokens, caché de dependencias, socket de Docker). Con `image: auto`, la imagen sale del `.tool-versions` del proyecto. |
| Toolkit `cicd` | [`toolkit/`](toolkit) | CLI con las operaciones. Núcleo común + adaptadores por tecnología + adaptadores por proveedor de CI + destinos. |
| Imágenes runner | [`images/`](images) | Un Dockerfile parametrizado; una imagen por tecnología/versión (Java, Node, PHP, Python, .NET, Swift) y una `base` para publicar/desplegar, en `ghcr.io/eagerminds/cicd-<tecnología>` (amd64 y arm64). |
| Chart Helm corporativo | [`charts/app`](charts/app) | Chart genérico para servicios HTTP en EKS (usado por `cicd deploy eks`). |
| Tests | [`tests/`](tests) | Suite automatizada (sin dependencias externas; AWS/Helm/Docker simulados). |
| Documentación | [`docs/`](docs) | Guías para los proyectos y para quien mantiene este repositorio. |
| Ejemplos | [`examples/`](examples) | Workflows completos de GitHub Actions por tipo de proyecto. |

## Operaciones

| Operación | Qué hace |
|---|---|
| `cicd build` | Compila con la herramienta de la tecnología detectada |
| `cicd test` | Ejecuta tests y deja informes JUnit |
| `cicd sonar` | Análisis SonarQube/SonarCloud con el scanner adecuado y quality gate obligatorio |
| `cicd pr comment\|approvals` | En una pull request: comentario del pipeline (se actualiza en cada ejecución) y aprobaciones obligatorias de usuarios o equipos |
| `cicd package [docker\|zip]` | Artefacto nativo (JAR/WAR, web estática, zip, NuGet, npm, wheel) o imagen Docker (también de un sitio estático sin Dockerfile: `--static`) |
| `cicd install` | Instala la librería en el repositorio local de su ecosistema (Maven local, npm, Composer, pip, NuGet, Swift) para usarla en la máquina antes de publicarla |
| `cicd publish [github\|npmjs\|codeartifact\|s3\|ghcr\|ecr]` | Publica la librería (GitHub Packages, npmjs, CodeArtifact, registro Swift, repositorio Composer en S3; todos los paquetes de un workspace npm), el artefacto (GitHub Releases, S3) o la imagen (GHCR, ECR). Sin destino, el de su ecosistema (`CICD_PUBLISH_<ECOSISTEMA>`) |
| `cicd deploy eks\|ecs\|ec2\|s3\|lambda\|github-pages` | Despliega en EKS (Helm), ECS (EC2 o Fargate), EC2 (CodeDeploy, también imágenes Docker), S3/CloudFront, Lambda o GitHub Pages |
| `cicd rollback eks\|ecs\|ec2\|s3\|lambda` | Restaura el despliegue anterior (o uno concreto) |
| `cicd release` | Versión final + tag + siguiente versión de desarrollo, según la convención de cada tecnología |
| `cicd version` / `cicd info` | Versión calculada / diagnóstico del entorno |

Tecnologías: **Maven, Gradle, Node (Angular, React, Vue, backends), PHP (Composer), Python (pip, uv,
Poetry), .NET, Swift** (apps de escritorio macOS con Xcode, en runners macOS con `image: native`, y
paquetes SwiftPM, también en Linux), proyectos **Make** (el `Makefile` define build, test y
package) y proyectos **genéricos** (webs estáticas, `VERSION` o tags git).

Proveedor de CI: **GitHub Actions**. El contexto de cada proveedor está aislado en un adaptador
([`toolkit/lib/providers/`](toolkit/lib/providers)), así que otros proveedores se añadirán sin tocar
las operaciones ([ADR-0004](docs/adr/0004-github-primero.md)).

## Documentación

- **Proyectos**
  - [Guía rápida](docs/guia-rapida.md) — integrar un proyecto en 15 minutos
  - [Referencia de operaciones](docs/operaciones.md) — parámetros, variables y requisitos
  - [Configuración y variables](docs/configuracion.md) — dónde se define cada parámetro
  - [Versionado y releases](docs/versionado.md)
  - [Ejemplos de workflows](examples/)
  - [Resolución de problemas](docs/troubleshooting.md)
- **Mantenimiento**
  - [Arquitectura y decisiones](docs/arquitectura.md)
  - [Seguridad: OIDC, IAM y secretos](docs/seguridad.md)
  - [Informar de una vulnerabilidad](SECURITY.md)
  - [Versionado del toolkit y procedimiento de actualización](docs/actualizacion.md)
  - [Contribuir / mantener](docs/contribuir.md)

## Desarrollo de este repositorio

Solo necesita Docker: `make` ejecuta cada target en el contenedor de desarrollo
([`compose.yaml`](compose.yaml)), que trae shellcheck, Helm, actionlint y la CLI de Docker.

```bash
make check                           # shellcheck, tests, chart y actionlint
make test FILTER=publish
make images FILTER=php JOBS=4        # imágenes runner en local, varias a la vez
make images FILTER=php:8.5,node:26   # solo esos toolchains
```

Probar el toolkit contra un proyecto local (versión calculada, tecnología detectada), con la
imagen publicada o con una construida en local, que se etiqueta igual
(`ghcr.io/eagerminds/cicd-<tecnología>:<toolchain>-dev`):

```bash
docker run --rm -v "$PWD:/workspace" ghcr.io/eagerminds/cicd-base:1 cicd version --format json
```

`--dry-run` no aplica ningún cambio externo (push, publish, deploy, tag), pero sí se autentica y
hace lecturas en AWS, así que necesita credenciales válidas.

## Licencia

[Apache License 2.0](LICENSE), con los avisos de [NOTICE](NOTICE). Quien redistribuya el código, con
o sin cambios, debe conservar la licencia, los avisos de copyright y los de `NOTICE`, e indicar en
los archivos modificados que los ha cambiado. La licencia no da derecho a usar el nombre ni las
marcas de Eager Minds. Las herramientas de terceros que incluyen las imágenes conservan sus propias
licencias.
